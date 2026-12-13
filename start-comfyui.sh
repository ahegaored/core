#!/usr/bin/env bash
set -Eeuo pipefail

readonly boot_started_at="${SECONDS}"
readonly startup_functions_file="$(dirname "${BASH_SOURCE[0]}")/startup-functions.sh"

# Immutable application assets baked into the image.
readonly app_dir="/opt/ComfyUI"
readonly frontend_root="/opt/ComfyUI-frontend"
readonly model_manifest="/opt/model-manifest.txt"
readonly model_sources="/opt/sources.b64"
readonly model_manifest_id_file="/opt/MODEL_MANIFEST_ID"
readonly build_commits_file="/opt/BUILD_COMMITS"
readonly download_models_bin="/usr/local/bin/download-models"

# Persistent data. Application code and Python packages never live here.
# The workspace is always /workspace: on RunPod the network volume is mounted
# there, and local Docker runs bind their host folder to the same path.
readonly workspace_dir="/workspace"
readonly input_dir="${workspace_dir}/input"
readonly output_dir="${workspace_dir}/output"
readonly temp_dir="${workspace_dir}/temp"
readonly user_dir="${workspace_dir}/user"
readonly model_root="${workspace_dir}/models"
readonly model_ready_file="${model_root}/.comfyui-models-ready"
readonly hf_cache="${HF_HOME:-${workspace_dir}/.cache/providers}"
readonly torch_cache="${TORCH_HOME:-${workspace_dir}/.cache/torch}"
readonly xdg_cache="${XDG_CACHE_HOME:-${workspace_dir}/.cache}"

# Point every Python/ComfyUI cache under the persistent volume so nothing ever
# falls back to the ephemeral container disk.
export HF_HOME="${hf_cache}"
export TORCH_HOME="${torch_cache}"
export XDG_CACHE_HOME="${xdg_cache}"

# Reduce VRAM fragmentation from variable-resolution jobs so long-lived
# workers avoid reallocating blocks and offload churn.
export PYTORCH_CUDA_ALLOC_CONF="expandable_segments:True"

readonly comfyui_listen="0.0.0.0"
readonly comfyui_port="8188"
models_provisioned_this_boot=0

# --front-end-root is essential: ComfyUI's --front-end-version path performs a
# GitHub release lookup. This path points at the frontend package installed when
# the image was built, so startup is deterministic and offline.
# No --highvram: with the FP8 Qwen-Edit DiT (~20 GiB), its 7B text encoder, and
# the SAM3.1 head-detection checkpoint (~1.7 GiB) resident, a 24 GB card runs
# out of room for the LoRA-patch scratch. Dynamic VRAM evicts the text encoder
# to the (large) system RAM during sampling instead, which fits.
comfyui_launch_args=(
    --listen "${comfyui_listen}"
    --port "${comfyui_port}"
    --front-end-root "${frontend_root}"
    --input-directory "${input_dir}"
    --output-directory "${output_dir}"
    --temp-directory "${temp_dir}"
    --user-directory "${user_dir}"
    --database-url "sqlite:///${user_dir}/comfyui.db"
    --disable-auto-launch
    --enable-manager
)

source "${startup_functions_file}"

prepare_workspace
ensure_models
cd "${app_dir}"

# Run ComfyUI in the foreground - Pod users access it via the RunPod proxy URL.
log "Starting ComfyUI (Pod mode) - open the RunPod proxy URL to access the UI."
exec python main.py "${comfyui_launch_args[@]}" "$@"
