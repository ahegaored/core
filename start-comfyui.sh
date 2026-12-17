#!/usr/bin/env bash
set -Eeuo pipefail

readonly boot_started_at="${SECONDS}"
readonly startup_functions_file="$(dirname "${BASH_SOURCE[0]}")/startup-functions.sh"

readonly app_dir="/opt/ComfyUI"
readonly frontend_root="/opt/ComfyUI-frontend"
readonly model_manifest="/opt/model-manifest.txt"
readonly model_sources="/opt/sources.b64"
readonly model_manifest_id_file="/opt/MODEL_MANIFEST_ID"
readonly build_commits_file="/opt/BUILD_COMMITS"
readonly download_models_bin="/usr/local/bin/download-models"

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

export HF_HOME="${hf_cache}"
export TORCH_HOME="${torch_cache}"
export XDG_CACHE_HOME="${xdg_cache}"

export PYTORCH_CUDA_ALLOC_CONF="expandable_segments:True"

readonly comfyui_listen="0.0.0.0"
readonly comfyui_port="8188"
models_provisioned_this_boot=0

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
    --disable-pinned-memory
    --use-sage-attention
    --enable-manager
)

source "${startup_functions_file}"

prepare_workspace
ensure_models
prepare_model_cache
reserve_excess_vram
cd "${app_dir}"

log "Starting ComfyUI (Pod mode) - open the RunPod proxy URL to access the UI."
exec python main.py "${comfyui_launch_args[@]}" "$@"
