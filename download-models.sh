#!/usr/bin/env bash
set -Eeuo pipefail

readonly model_root="${MODEL_ROOT:-/workspace/models}"
readonly model_manifest="${MODEL_MANIFEST:-/opt/model-manifest.txt}"
readonly sources_b64="${MODEL_SOURCES:-/opt/sources.b64}"
readonly download_concurrency="3"
readonly download_connections="4"
readonly download_split_size="8M"
# Attempts per file within one boot. Each attempt resolves a fresh delivery
# URL, so provider-side throttling or an expired signature recovers without
# waiting for the next pod start.
readonly download_attempts="4"
readonly download_retry_base_delay="10"
readonly verify_sha256="true"

model_log() {
    printf '[models] %s\n' "$*"
}

if [[ ! -r "${model_manifest}" ]]; then
    model_log "ERROR: Model manifest is not readable."
    exit 1
fi
if [[ -z "${HF_TOKEN:-}" ]]; then
    model_log "ERROR: A required provider credential (HF_TOKEN) is missing."
    exit 1
fi

file_size() {
    stat --format='%s' "$1" 2>/dev/null \
        || stat -f '%z' "$1" 2>/dev/null \
        || printf '0'
}

manifest_field() {
    local relative_path="$1"
    local field="$2"

    awk -F '|' -v path="${relative_path}" -v field="${field}" \
        '$1 == path { print $field; found = 1; exit } END { if (!found) exit 1 }' \
        "${model_manifest}"
}

model_is_complete() {
    local relative_path="$1"
    local path="${model_root}/${relative_path}"
    local expected_bytes size

    [[ -f "${path}" ]] || return 1
    expected_bytes="$(manifest_field "${relative_path}" 2)"
    size="$(file_size "${path}")"
    [[ "${size}" =~ ^[0-9]+$ ]] && ((size == expected_bytes))
}

verify_download() {
    local relative_path="$1"
    local path="$2"
    local expected_bytes expected_sha256 size actual_sha256

    expected_bytes="$(manifest_field "${relative_path}" 2)"
    expected_sha256="$(manifest_field "${relative_path}" 3)"
    size="$(file_size "${path}")"
    if [[ ! "${size}" =~ ^[0-9]+$ ]] || ((size != expected_bytes)); then
        model_log "ERROR: ${relative_path} has ${size:-unknown}/${expected_bytes} bytes."
        return 1
    fi

    if [[ "${verify_sha256}" == "true" ]]; then
        actual_sha256="$(sha256sum "${path}" | cut -d ' ' -f 1)"
        if [[ "${actual_sha256}" != "${expected_sha256}" ]]; then
            model_log "ERROR: SHA-256 mismatch for ${relative_path}."
            return 1
        fi
    fi
}

# Upstream providers authenticate the first request with a Bearer token,
# then redirect to a pre-signed delivery URL whose signature covers
# only the Host header. Delivery hosts reject requests that combine query
# string credentials with an Authorization header, and aria2 replays custom
# headers across redirects. So the token is sent here, on the resolve hop
# only, and the returned signed URL is fetched without any headers.
resolve_authenticated_redirect() {
    local relative_path="$1"
    local source_url="$2"
    local token="$3"

    local response http_code location
    response="$(curl \
        --silent \
        --show-error \
        --output /dev/null \
        --write-out '%{http_code}|%{redirect_url}' \
        --max-redirs 0 \
        --connect-timeout 30 \
        --max-time 60 \
        --retry 3 \
        --retry-delay 3 \
        --header "Authorization: Bearer ${token}" \
        "${source_url}")" || {
        model_log "ERROR: Could not resolve download URL for ${relative_path}."
        return 1
    }
    http_code="${response%%|*}"
    location="${response#*|}"
    if [[ ! "${http_code}" =~ ^30[2378]$ || -z "${location}" ]]; then
        model_log "ERROR: Unexpected response resolving ${relative_path} (HTTP ${http_code:-none})."
        model_log "Check the configured credentials and try again."
        return 1
    fi
    printf '%s\n' "${location}"
}

# Shared transfer engine: multi-connection, resumable download of url into
# the partial file. Runs fully quiet so transfer endpoints never appear in
# pod logs. Caller owns verification and the final move.
aria2_transfer() {
    local relative_path="$1"
    local url="$2"
    local partial="$3"
    local connections="${4:-${download_connections}}"

    local aria_input
    aria_input="$(mktemp)"
    chmod 0600 "${aria_input}"
    trap 'rm -f -- "${aria_input}"' EXIT
    {
        printf '%s\n' "${url}"
        printf '  dir=%s\n' "$(dirname "${partial}")"
        printf '  out=%s\n' "$(basename "${partial}")"
    } > "${aria_input}"

    model_log "Downloading with ${connections} connection(s): ${relative_path}"
    local ok=0
    if ! aria2c \
        --input-file="${aria_input}" \
        --continue=true \
        --allow-overwrite=true \
        --auto-file-renaming=false \
        --file-allocation=none \
        --disk-cache=64M \
        --max-connection-per-server="${connections}" \
        --split="${connections}" \
        --min-split-size="${download_split_size}" \
        --connect-timeout=30 \
        --timeout=60 \
        --lowest-speed-limit=1K \
        --max-tries=8 \
        --retry-wait=3 \
        --quiet=true \
        --http-accept-gzip=false; then
        ok=1
    fi
    rm -f -- "${aria_input}"
    # Never leave control files behind: they embed the transfer endpoint.
    rm -f -- "${partial}.aria2"
    trap - EXIT
    if ((ok)); then
        model_log "ERROR: Download failed: ${relative_path}"
    fi
    return "${ok}"
}

fetch_remote_file() {
    local relative_path="$1"
    local source_url="$2"
    local token="$3"
    local target="${model_root}/${relative_path}"
    local partial="${target}.part"

    mkdir -p "$(dirname "${target}")"
    if [[ -z "${token}" ]]; then
        model_log "ERROR: A required provider credential is missing for ${relative_path}."
        model_log "Configure the RunPod secrets and restart; completed files will be reused."
        return 1
    fi

    # After a failed multi-connection attempt, retry with a single
    # connection. Parallel range requests can produce a reassembled file
    # that passes the byte-count check but fails SHA-256 when the CDN
    # serves inconsistent content across edges. A single sequential
    # request avoids this entirely.
    try_single_connection_fallback() {
        local src_url="$1"
        local tok="$2"
        rm -f -- "${partial}"
        local fresh_url
        fresh_url="$(resolve_authenticated_redirect "${relative_path}" "${src_url}" "${tok}")" || fresh_url=""
        if [[ -z "${fresh_url}" ]]; then
            model_log "ERROR: Could not resolve fallback URL for ${relative_path}."
            return 1
        fi
        model_log "Retrying ${relative_path} with a single connection."
        if aria2_transfer "${relative_path}" "${fresh_url}" "${partial}" 1; then
            verify_download "${relative_path}" "${partial}"
            return $?
        fi
        return 1
    }

    local attempt signed_url delay
    for ((attempt = 1; attempt <= download_attempts; attempt++)); do
        signed_url="$(resolve_authenticated_redirect "${relative_path}" "${source_url}" "${token}")" || signed_url=""

        if [[ -n "${signed_url}" ]]; then
            if aria2_transfer "${relative_path}" "${signed_url}" "${partial}" \
                && verify_download "${relative_path}" "${partial}"; then
                mv -f -- "${partial}" "${target}"
                model_log "Complete: ${relative_path}"
                return 0
            fi
            # Transfer failed or produced a corrupted file. Retry with a
            # fresh URL and a single connection before counting the attempt.
            try_single_connection_fallback "${source_url}" "${token}" && {
                mv -f -- "${partial}" "${target}"
                model_log "Complete: ${relative_path}"
                return 0
            }
        fi

        if ((attempt < download_attempts)); then
            delay=$((download_retry_base_delay * attempt))
            model_log "Attempt ${attempt}/${download_attempts} failed for ${relative_path}; retrying in ${delay}s."
            sleep "${delay}"
        fi
    done

    model_log "ERROR: Giving up on ${relative_path} after ${download_attempts} attempts."
    model_log "The partial file was retained and will resume on the next start."
    return 1
}

download_file() {
    local relative_path="$1"
    local source_url="$2"
    local source_type="$3"

    if model_is_complete "${relative_path}"; then
        model_log "Already present: ${relative_path}"
        return
    fi

    case "${source_type}" in
        provider_1)
            fetch_remote_file "${relative_path}" "${source_url}" "${HF_TOKEN:-}"
            ;;
        provider_2)
            fetch_remote_file "${relative_path}" "${source_url}" "${CA_TOKEN:-}"
            ;;
        *)
            model_log "ERROR: Unsupported model source type."
            return 1
            ;;
    esac
}

if [[ ! -r "${sources_b64}" ]]; then
    model_log "ERROR: Model source list is not readable."
    exit 1
fi

# The encoded source list exists only in memory during parsing.
sources_tmp="$(mktemp)"
chmod 0600 "${sources_tmp}"
base64 -d "${sources_b64}" > "${sources_tmp}" 2>/dev/null || {
    rm -f -- "${sources_tmp}"
    model_log "ERROR: Model source list could not be decoded."
    exit 1
}

model_log "Provisioning missing models with ${download_concurrency} parallel jobs."
df -h "${model_root}" 2>/dev/null || true

download_rels=()
download_urls=()
download_types=()
while IFS='|' read -r relative_path source_url source_type; do
    [[ -z "${relative_path}" || "${relative_path}" == \#* ]] && continue
    download_rels+=("${relative_path}")
    download_urls+=("${source_url}")
    download_types+=("${source_type}")
done < "${sources_tmp}"
rm -f -- "${sources_tmp}"

download_pids=()
download_paths=()
scheduler_dir="$(mktemp -d)"
scheduler_fifo="${scheduler_dir}/slots"
mkfifo "${scheduler_fifo}"
exec 9<>"${scheduler_fifo}"
rm -f -- "${scheduler_fifo}"

for ((slot = 0; slot < download_concurrency; slot++)); do
    printf '.' >&9
done

for index in "${!download_rels[@]}"; do
    relative_path="${download_rels[${index}]}"
    IFS= read -r -n 1 -u 9 _
    (
        status=0
        download_file "${relative_path}" "${download_urls[${index}]}" "${download_types[${index}]}" \
            || status=$?
        printf '.' >&9
        exit "${status}"
    ) &
    download_pids+=("$!")
    download_paths+=("${relative_path}")
done

exec 9>&-
rmdir "${scheduler_dir}"

download_failures=0
for index in "${!download_pids[@]}"; do
    if ! wait "${download_pids[${index}]}"; then
        model_log "ERROR: Required download failed: ${download_paths[${index}]}"
        download_failures=1
    fi
done

if ((download_failures)); then
    exit 1
fi

model_log "All model downloads completed and passed verification."
