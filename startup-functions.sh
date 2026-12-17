#!/usr/bin/env bash

log() {
    printf '[comfyui] %s\n' "$*"
}

model_log() {
    printf '[models] %s\n' "$*"
}

prepare_workspace() {
    pin_dns_resolvers
    mkdir -p \
        "${input_dir}" \
        "${output_dir}" \
        "${temp_dir}" \
        "${user_dir}" \
        "${model_root}" \
        "${hf_cache}" \
        "${torch_cache}" \
        "${xdg_cache}"

    seed_default_settings
    seed_workflows
    setup_model_tree
}

pin_dns_resolvers() {
    if printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf 2>/dev/null; then
        log "DNS: pinned /etc/resolv.conf to 1.1.1.1, 8.8.8.8"
    else
        log "WARNING: could not write /etc/resolv.conf (not root?); using platform DNS"
    fi
}

seed_default_settings() {
    local settings_dir="${user_dir}/default"
    local settings_file="${settings_dir}/comfy.settings.json"
    mkdir -p "${settings_dir}"
    local py="python"
    command -v "${py}" >/dev/null 2>&1 || py="python3"
    "${py}" - "${settings_file}" <<'PY'
import json, os, sys

path = sys.argv[1]
try:
    with open(path) as fh:
        settings = json.load(fh)
except (FileNotFoundError, json.JSONDecodeError):
    settings = {}

defaults = {
    "Comfy.VueNodes.Enabled": True,
    "Comfy.LinkRenderMode": 0,
}
if any(key not in settings for key in defaults):
    for key, value in defaults.items():
        settings.setdefault(key, value)
    tmp = f"{path}.tmp"
    with open(tmp, "w") as fh:
        json.dump(settings, fh, indent=2)
    os.replace(tmp, path)
PY
}

seed_workflows() {
    local workflows_dir="${user_dir}/default/workflows"
    mkdir -p "${workflows_dir}"
    local src
    for src in /opt/workflows/*.json; do
        [[ -e "${src}" ]] || return 0
        cp -f -- "${src}" "${workflows_dir}/"
        log "Seeded workflow $(basename "${src}")"
    done
}

setup_model_tree() {
    local comfyui_models_dir="${app_dir}/models"
    if [[ ! -e "${comfyui_models_dir}" ]] && [[ ! -L "${comfyui_models_dir}" ]]; then
        ln -s "${model_root}" "${comfyui_models_dir}"
    fi
}

verify_models() {
    local expected_manifest_id ready_manifest_id=""
    local relative_path expected_bytes expected_sha256 path size
    local checked=0
    local failures=0
    local ready_tmp

    expected_manifest_id="$(tr -d '\n' < "${model_manifest_id_file}")"
    if [[ -f "${model_ready_file}" ]]; then
        IFS= read -r ready_manifest_id < "${model_ready_file}" || true
    fi

    if [[ -n "${expected_manifest_id}" ]] \
        && [[ "${ready_manifest_id}" == "${expected_manifest_id}" ]]; then
        model_log "Checking model volume (${expected_manifest_id:0:12})."
    else
        model_log "Validating model volume for this image."
    fi
    while IFS='|' read -r relative_path expected_bytes expected_sha256; do
        [[ -z "${relative_path}" || "${relative_path}" == \#* ]] && continue

        path="${model_root}/${relative_path}"
        checked=$((checked + 1))
        if [[ ! -f "${path}" ]]; then
            model_log "MISSING: ${relative_path}"
            failures=$((failures + 1))
            continue
        fi

        size="$(
            stat --format='%s' "${path}" 2>/dev/null \
                || stat -f '%z' "${path}" 2>/dev/null \
                || printf '0'
        )"
        if [[ ! "${size}" =~ ^[0-9]+$ ]] || ((size != expected_bytes)); then
            model_log "INCOMPLETE: ${relative_path} (${size:-unknown}/${expected_bytes} bytes)"
            failures=$((failures + 1))
        fi
    done < "${model_manifest}"

    if ((failures)); then
        model_log "ERROR: ${failures} of ${checked} required model files are missing or incomplete."
        return 1
    fi

    if [[ -n "${expected_manifest_id}" ]] \
        && [[ "${ready_manifest_id}" == "${expected_manifest_id}" ]]; then
        model_log "Model volume is ready."
        return
    fi

    ready_tmp="${model_ready_file}.$$"
    if printf '%s\n' "${expected_manifest_id}" > "${ready_tmp}" \
        && mv -- "${ready_tmp}" "${model_ready_file}"; then
        model_log "Validated ${checked} model files; wrote the warm-start sentinel."
    else
        rm -f -- "${ready_tmp}"
        model_log "WARNING: Could not write ${model_ready_file}; files will be revalidated next start."
    fi
}

ensure_models() {
    if verify_models; then
        models_provisioned_this_boot=0
        return
    fi

    rm -f -- "${model_ready_file}"
    model_log "Starting automatic model provisioning; ComfyUI will launch when it finishes."
    MODEL_ROOT="${model_root}" \
        MODEL_MANIFEST="${model_manifest}" \
        MODEL_SOURCES="${model_sources}" \
        "${download_models_bin}"
    verify_models
    models_provisioned_this_boot=1
}

launch_comfyui() {
    local comfyui_pid
    local readiness_started_at

    readiness_started_at="${boot_started_at}"
    if ((models_provisioned_this_boot)); then
        readiness_started_at="${SECONDS}"
    fi

    log "Starting immutable ComfyUI build $(head -n 1 "${build_commits_file}")"
    python main.py "${comfyui_launch_args[@]}" "$@" &
    comfyui_pid="$!"
    printf '%s\n' "${comfyui_pid}" > /tmp/comfyui.pid

    while kill -0 "${comfyui_pid}" 2>/dev/null; do
        if curl \
            --fail \
            --silent \
            --show-error \
            --connect-timeout 0.25 \
            --max-time 0.5 \
            "http://127.0.0.1:${comfyui_port}/system_stats" >/dev/null 2>&1; then
            if ((models_provisioned_this_boot)); then
                log "READY in $((SECONDS - boot_started_at))s total; ComfyUI launch took $((SECONDS - readiness_started_at))s on port ${comfyui_port}"
            else
                log "READY in $((SECONDS - boot_started_at))s on port ${comfyui_port}"
            fi
            return
        fi

        sleep 0.25
    done

    log "ERROR: ComfyUI exited before its readiness endpoint became available."
    wait "${comfyui_pid}"
}

prepare_model_cache() {
    [[ -n "${RUNPOD_POD_ID:-}" ]] || return 0
    local config
    config=/opt/comfy-models.yaml
    if python /opt/model-cache.startup.py "${model_manifest}" "${model_root}" "${config}"; then
        if [[ -s "${config}" ]]; then
            comfyui_launch_args+=(--extra-model-paths-config "${config}")
        fi
    else
        model_log "Local caching unavailable; using the workspace."
    fi
}

reserve_excess_vram() {
    # This process hosts all three workflows. Keep the mixed workload budget
    # on larger devices and leave the normal system allowance on smaller cards.
    local total_mib
    total_mib="$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null)" || return 0
    [[ "${total_mib}" =~ ^[0-9]+$ ]] || return 0
    if (( total_mib > 32768 )); then
        local reserve_gib
        reserve_gib="$(awk -v mib="${total_mib}" 'BEGIN {printf "%.3f", (mib - 32768 + 400) / 1024}')"
        comfyui_launch_args+=(--reserve-vram "${reserve_gib}")
        log "Mixed workload budget 32 GiB; reserving ${reserve_gib} GiB including system allowance."
    fi
}
