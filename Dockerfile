# syntax=docker/dockerfile:1.12

ARG PYTORCH_IMAGE=pytorch/pytorch:2.11.0-cuda13.0-cudnn9-runtime

ARG GPU_PLATFORM=linux/amd64

FROM --platform=${GPU_PLATFORM} pytorch/pytorch:2.11.0-cuda13.0-cudnn9-devel AS wheel-builder
ARG SAGEATTN_REF=v2.2.0
ARG SAGEATTN_COMMIT=eb615cf6cf4d221338033340ee2de1c37fbdba4a

ENV TORCH_CUDA_ARCH_LIST="8.6;8.9;9.0;12.0+PTX" \
    MAX_JOBS=2 \
    NVCC_APPEND_FLAGS="--threads=1" \
    CUDA_HOME=/usr/local/cuda \
    PIP_BREAK_SYSTEM_PACKAGES=1

RUN apt-get update \
    && apt-get install --yes --no-install-recommends build-essential git ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && python -m pip install --no-cache-dir packaging ninja wheel "setuptools<82" \
    && git clone --depth 1 --branch "${SAGEATTN_REF}" https://github.com/thu-ml/SageAttention.git /tmp/SageAttention \
    && test "$(git -C /tmp/SageAttention rev-parse HEAD)" = "${SAGEATTN_COMMIT}"

RUN python - <<'PATCH'
import pathlib
p = pathlib.Path("/tmp/SageAttention/setup.py")
s = p.read_text()
old = '''    if HAS_SM90:
        ext_modules.append(
            CUDAExtension(
                name="sageattention._qattn_sm90",
                sources=[
                    "csrc/qattn/pybind_sm90.cpp",
                    "csrc/qattn/qk_int_sv_f8_cuda_sm90.cu",
                ],
                extra_compile_args={"cxx": CXX_FLAGS, "nvcc": NVCC_FLAGS},'''
new = '''    NVCC_FLAGS_SM90 = [f for f in NVCC_FLAGS if f != "-gencode" and not f.startswith("arch=")]
    NVCC_FLAGS_SM90 += ["-gencode", "arch=compute_90a,code=sm_90a"]
    if HAS_SM90:
        ext_modules.append(
            CUDAExtension(
                name="sageattention._qattn_sm90",
                sources=[
                    "csrc/qattn/pybind_sm90.cpp",
                    "csrc/qattn/qk_int_sv_f8_cuda_sm90.cu",
                ],
                extra_compile_args={"cxx": CXX_FLAGS, "nvcc": NVCC_FLAGS_SM90},'''
assert old in s, "setup.py sm90 block not found - update this patch"
p.write_text(s.replace(old, new, 1))
print("patched setup.py: _qattn_sm90 builds for compute_90a only")
PATCH

RUN python -m pip wheel --no-deps --no-build-isolation --wheel-dir /wheels /tmp/SageAttention \
    && python - <<'CHECK'
import glob, subprocess, sys, zipfile
wheels = glob.glob("/wheels/*.whl")
assert len(wheels) == 1, wheels
z = zipfile.ZipFile(wheels[0])
names = z.namelist()
missing = [m for m in ("_qattn_sm80", "_qattn_sm89", "_qattn_sm90", "_fused")
           if not any(n.startswith(f"sageattention/{m}.") for n in names)]
if missing:
    sys.exit(f"wheel is missing compiled modules: {missing}")
required = {
    "_qattn_sm80": ["sm_86", "sm_89", "sm_120"],
    "_qattn_sm89": ["sm_89", "sm_120"],
    "_qattn_sm90": ["sm_90a"],
    "_fused": ["sm_86", "sm_89", "sm_120"],
}
for so in [n for n in names if n.endswith(".so")]:
    module = so.rsplit(".", 3)[0]
    z.extract(so, "/tmp/elfcheck")
    path = f"/tmp/elfcheck/{so}"
    elf = subprocess.run(["/usr/local/cuda/bin/cuobjdump", "--list-elf", path],
                         capture_output=True, text=True)
    sass = set(l.strip().rsplit(".", 2)[-2]
               for l in elf.stdout.splitlines() if l.strip())
    for arch in required.get(module, []):
        assert arch in sass, f"{so}: missing {arch} SASS (found {sorted(sass)})"
    needed = subprocess.run(["objdump", "-p", path], capture_output=True, text=True)
    assert "libcudart.so.13" in needed.stdout, f"{so}: unexpected cudart dependency:\n{needed.stdout}"
print("wheel modules, per-arch SASS and libcudart.so.13 linkage verified")
CHECK

FROM --platform=${GPU_PLATFORM} ${PYTORCH_IMAGE} AS comfy-base

ARG COMFYUI_REPO=https://github.com/Comfy-Org/ComfyUI.git
ARG COMFYUI_REF=28864ca8fed67cc05a957710f88ce23aff75fd2f
ARG COMFYROLL_REPO=https://github.com/Suzie1/ComfyUI_Comfyroll_CustomNodes.git
ARG COMFYROLL_REF=d78b780ae43fcf8c6b7c6505e6ffb4584281ceca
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
RUN python -m venv --system-site-packages "${VIRTUAL_ENV}" \
    && python -m pip install --upgrade pip "setuptools<82" wheel

RUN git init /opt/ComfyUI \
    && git -C /opt/ComfyUI remote add origin "${COMFYUI_REPO}" \
    && git -C /opt/ComfyUI fetch --depth=1 origin "${COMFYUI_REF}" \
    && git -C /opt/ComfyUI checkout --detach FETCH_HEAD \
    && git init /opt/ComfyUI/custom_nodes/comfyroll \
    && git -C /opt/ComfyUI/custom_nodes/comfyroll remote add origin "${COMFYROLL_REPO}" \
    && git -C /opt/ComfyUI/custom_nodes/comfyroll fetch --depth=1 origin "${COMFYROLL_REF}" \
    && git -C /opt/ComfyUI/custom_nodes/comfyroll checkout --detach FETCH_HEAD \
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
        printf 'Krea2Edit %s\n' "$(git -C /opt/ComfyUI/custom_nodes/krea2edit rev-parse HEAD)"; \
    } > /opt/BUILD_COMMITS \
    && find /opt/ComfyUI -type d -name .git -prune -exec rm -rf '{}' + \
    && ln -s "$(python -c \
        'import pathlib, comfyui_frontend_package; print(pathlib.Path(comfyui_frontend_package.__file__).parent / "static")')" /opt/ComfyUI-frontend \
    && rm -rf /opt/ComfyUI/models

EXPOSE 8188

WORKDIR /opt/ComfyUI

FROM comfy-base

ARG KJNODES_REPO=https://github.com/kijai/ComfyUI-KJNodes.git
ARG KJNODES_REF=35e5956193769d18a13136cdedb73a36a05c73e6

RUN --mount=type=bind,from=wheel-builder,source=/wheels,target=/wheels \
    python -m pip install --no-deps /wheels/*.whl \
    && git init /opt/ComfyUI/custom_nodes/kjnodes \
    && git -C /opt/ComfyUI/custom_nodes/kjnodes remote add origin "${KJNODES_REPO}" \
    && git -C /opt/ComfyUI/custom_nodes/kjnodes fetch --depth=1 origin "${KJNODES_REF}" \
    && git -C /opt/ComfyUI/custom_nodes/kjnodes checkout --detach FETCH_HEAD \
    && python -m pip install \
        --constraint /opt/pytorch-constraints.txt \
        --requirement /opt/ComfyUI/custom_nodes/kjnodes/requirements.txt \
        --no-deps \
    && python -c 'import sageattention'

COPY model-manifest.txt /opt/model-manifest.txt
RUN --mount=type=bind,source=model-sources.txt,target=/tmp/model-sources.txt \
    base64 -w 0 /tmp/model-sources.txt > /opt/sources.b64
COPY download-models.sh /usr/local/bin/download-models
COPY start-comfyui.sh /usr/local/bin/start-comfyui
COPY model-cache.startup.py /opt/model-cache.startup.py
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

ENTRYPOINT ["/usr/bin/tini", "-s", "-g", "--", "/usr/local/bin/start-comfyui"]
