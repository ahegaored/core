# syntax=docker/dockerfile:1.12

ARG PYTORCH_IMAGE=pytorch/pytorch:2.13.0-cuda13.0-cudnn9-runtime
ARG GPU_PLATFORM=linux/amd64

FROM --platform=${GPU_PLATFORM} ${PYTORCH_IMAGE} AS comfy-base

ARG COMFYUI_REPO=https://github.com/Comfy-Org/ComfyUI.git
ARG COMFYUI_REF=2c75dc1b379a59e0880619d029607af5169a62ef
ARG COMFYROLL_REPO=https://github.com/Suzie1/ComfyUI_Comfyroll_CustomNodes.git
ARG COMFYROLL_REF=d78b780ae43fcf8c6b7c6505e6ffb4584281ceca
ARG H3_UPSCALER_REPO=https://github.com/LBH-123-AI/Comfyui_Minimax_h3_latent_Upscaler.git
ARG H3_UPSCALER_REF=f34cadb19f10fee7e36091b690cac39b4eb40573
ARG KREA2EDIT_REPO=https://github.com/lbouaraba/comfyui-krea2edit.git
ARG KREA2EDIT_REF=86f886dac23013d88996e3a2e99093ba44d322fb

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONUNBUFFERED=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1 \
    VIRTUAL_ENV=/opt/venv \
    PATH=/opt/venv/bin:${PATH} \
    PYTORCH_CUDA_VERSION=13.0

RUN apt-get update \
    && apt-get upgrade --yes --no-install-recommends \
    && apt-get install --yes --no-install-recommends \
        aria2 \
        build-essential \
        ca-certificates \
        curl \
        ffmpeg \
        git \
        libgl1 \
        libglib2.0-0 \
        libsm6 \
        libxext6 \
        libxrender1 \
        python3-venv \
        tini \
    && rm -rf /var/lib/apt/lists/*

COPY pytorch-constraints.txt /opt/pytorch-constraints.txt
COPY security-requirements.txt /opt/security-requirements.txt
# Upgrade the inherited packages too, so system Python cannot load stale copies.
RUN python -m pip install --break-system-packages --upgrade pip wheel --requirement /opt/security-requirements.txt \
    && python -m venv --system-site-packages "${VIRTUAL_ENV}" \
    && python -m pip install --upgrade pip

RUN git init /opt/ComfyUI \
    && git -C /opt/ComfyUI remote add origin "${COMFYUI_REPO}" \
    && git -C /opt/ComfyUI fetch --depth=1 origin "${COMFYUI_REF}" \
    && git -C /opt/ComfyUI checkout --detach FETCH_HEAD \
    && git init /opt/ComfyUI/custom_nodes/comfyroll \
    && git -C /opt/ComfyUI/custom_nodes/comfyroll remote add origin "${COMFYROLL_REPO}" \
    && git -C /opt/ComfyUI/custom_nodes/comfyroll fetch --depth=1 origin "${COMFYROLL_REF}" \
    && git -C /opt/ComfyUI/custom_nodes/comfyroll checkout --detach FETCH_HEAD \
    && git init /opt/ComfyUI/custom_nodes/h3_upscaler \
    && git -C /opt/ComfyUI/custom_nodes/h3_upscaler remote add origin "${H3_UPSCALER_REPO}" \
    && git -C /opt/ComfyUI/custom_nodes/h3_upscaler fetch --depth=1 origin "${H3_UPSCALER_REF}" \
    && git -C /opt/ComfyUI/custom_nodes/h3_upscaler checkout --detach FETCH_HEAD \
    && git init /opt/ComfyUI/custom_nodes/krea2edit \
    && git -C /opt/ComfyUI/custom_nodes/krea2edit remote add origin "${KREA2EDIT_REPO}" \
    && git -C /opt/ComfyUI/custom_nodes/krea2edit fetch --depth=1 origin "${KREA2EDIT_REF}" \
    && git -C /opt/ComfyUI/custom_nodes/krea2edit checkout --detach FETCH_HEAD \
    && python -m pip install \
        --constraint /opt/pytorch-constraints.txt \
        --requirement /opt/ComfyUI/requirements.txt \
        --requirement /opt/ComfyUI/manager_requirements.txt \
        "pygit2>=1.18" \
        matplotlib \
    && python -c 'import matplotlib'

RUN { \
        printf 'ComfyUI %s\n' "$(git -C /opt/ComfyUI rev-parse HEAD)"; \
        printf 'Comfyroll %s\n' "$(git -C /opt/ComfyUI/custom_nodes/comfyroll rev-parse HEAD)"; \
        printf 'H3Upscaler %s\n' "$(git -C /opt/ComfyUI/custom_nodes/h3_upscaler rev-parse HEAD)"; \
        printf 'Krea2Edit %s\n' "$(git -C /opt/ComfyUI/custom_nodes/krea2edit rev-parse HEAD)"; \
    } > /opt/BUILD_COMMITS \
    && find /opt/ComfyUI -type d -name .git -prune -exec rm -rf '{}' + \
    && ln -s "$(python -c \
        'import pathlib, comfyui_frontend_package; print(pathlib.Path(comfyui_frontend_package.__file__).parent / "static")')" /opt/ComfyUI-frontend \
    && rm -rf /opt/ComfyUI/models

EXPOSE 8188

WORKDIR /opt/ComfyUI

FROM comfy-base AS comfy-runtime

ARG KJNODES_REPO=https://github.com/kijai/ComfyUI-KJNodes.git
ARG KJNODES_REF=35e5956193769d18a13136cdedb73a36a05c73e6

RUN git init /opt/ComfyUI/custom_nodes/kjnodes \
    && git -C /opt/ComfyUI/custom_nodes/kjnodes remote add origin "${KJNODES_REPO}" \
    && git -C /opt/ComfyUI/custom_nodes/kjnodes fetch --depth=1 origin "${KJNODES_REF}" \
    && git -C /opt/ComfyUI/custom_nodes/kjnodes checkout --detach FETCH_HEAD \
    && python -m pip install \
        --constraint /opt/pytorch-constraints.txt \
        --requirement /opt/ComfyUI/custom_nodes/kjnodes/requirements.txt \
        "spin>=0.19" \
    && python -m pip check

COPY container-memory.runtime.py /opt/ComfyUI/comfy/container_memory.py
RUN --mount=type=bind,source=comfyui.patch,target=/tmp/comfyui.patch git apply /tmp/comfyui.patch

COPY model-manifest.txt /opt/model-manifest.txt
RUN --mount=type=bind,source=model-sources.txt,target=/tmp/model-sources.txt \
    base64 -w 0 /tmp/model-sources.txt > /opt/sources.b64
COPY download-models.sh /usr/local/bin/download-models
COPY start-comfyui.sh /usr/local/bin/start-comfyui
COPY model-cache.runtime.py /opt/ComfyUI/comfy/model_cache.py
COPY startup-functions.sh /usr/local/bin/startup-functions.sh

COPY workflows/text-to-image.workflow.json /opt/workflows/Text_to_Image.json
COPY workflows/image-to-image.workflow.json /opt/workflows/Image_to_Image.json
COPY workflows/image-to-video.workflow.json /opt/workflows/Image_to_Video.json

RUN printf 'KJNodes %s\n' "$(git -C /opt/ComfyUI/custom_nodes/kjnodes rev-parse HEAD)" >> /opt/BUILD_COMMITS \
    && sha256sum /opt/model-manifest.txt \
        | cut -d ' ' -f 1 > /opt/MODEL_MANIFEST_ID \
    && chmod 0755 /usr/local/bin/download-models /usr/local/bin/start-comfyui \
    && apt-get purge --yes \
        build-essential \
        git \
    && apt-get autoremove --yes \
    && rm -rf /var/lib/apt/lists/* \
    && python -c \
        'import os, torch; expected = os.environ["PYTORCH_CUDA_VERSION"]; actual = torch.version.cuda; assert actual == expected, f"expected CUDA {expected}, got {actual}"'

FROM comfy-runtime
COPY sageattention-requirements.txt /opt/sageattention-requirements.txt
RUN --mount=type=secret,id=github_token \
    url="$(grep -oE 'https://[^[:space:]\\]+' /opt/sageattention-requirements.txt | head -n1)" \
    && hash="$(grep -oE 'sha256:[0-9a-f]{64}' /opt/sageattention-requirements.txt | head -n1 | cut -d: -f2)" \
    && test "${#hash}" -eq 64 \
    && repo="$(printf '%s' "${url}" | sed -E 's#^https://github\.com/([^/]+/[^/]+)/releases/.*$#\1#')" \
    && tag="$(printf '%s' "${url}" | sed -E 's#^.*/releases/download/([^/]+)/.*$#\1#')" \
    && asset="$(basename "${url}")" \
    && token="$(cat /run/secrets/github_token)" \
    && id="$(curl --fail --silent --show-error \
        --header "Authorization: Bearer ${token}" \
        "https://api.github.com/repos/${repo}/releases/tags/${tag}" \
        | python -c 'import json, sys; print(next(a["id"] for a in json.load(sys.stdin)["assets"] if a["name"] == sys.argv[1]))' "${asset}")" \
    && redirect="$(curl --fail --silent --show-error \
        --header "Authorization: Bearer ${token}" \
        --header 'Accept: application/octet-stream' \
        --output /dev/null --write-out '%{redirect_url}' \
        "https://api.github.com/repos/${repo}/releases/assets/${id}")" \
    && curl --fail --silent --show-error --location \
        --output "/tmp/${asset}" "${redirect}" \
    && echo "${hash}  /tmp/${asset}" | sha256sum --check --strict \
    && python -m pip install \
        --no-deps \
        "/tmp/${asset}" \
    && rm "/tmp/${asset}" \
    && python -m pip check \
    && python -c 'import sageattention'

ENTRYPOINT ["/usr/bin/tini", "-s", "-g", "--", "/usr/local/bin/start-comfyui"]
