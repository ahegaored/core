# syntax=docker/dockerfile:1.7

ARG PYTORCH_IMAGE=pytorch/pytorch:2.11.0-cuda12.8-cudnn9-runtime
ARG TARGETPLATFORM=linux/amd64

FROM --platform=${TARGETPLATFORM} ${PYTORCH_IMAGE} AS comfy-base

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
    PYTORCH_CUDA_VERSION=12.8

# Deliberately does not purge git/build-essential here: per-artefact overlays
# need them to clone their extra node packs, and the last thin stage purges.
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

# Why CUDA 12.9 and not 12.8: CUDA 12.8's ptxas/cicc cannot build
# SageAttention's fp8 attention kernels for Blackwell (compute_120/sm_120) -
# ptxas dies on sm_120 SASS generation. 12.9 is the same major version as the
# runtime torch (12.8), so torch's cpp_extension version check passes with a
# warning, and 12.9 carries NVIDIA's Blackwell codegen fixes. The 12.9 cudart
# keeps the libcudart.so.12 soname, so the wheel links against the libcudart
# torch already ships - the runtime images need no extra packages.
#
# Keep this recipe in sync with the artefact Dockerfiles' PYTORCH_IMAGE pin:
# the wheel must be built against the same torch/python as the runtime.

FROM --platform=${TARGETPLATFORM} ${PYTORCH_IMAGE} AS sageattention-wheel
ARG SAGEATTN_REF=v2.2.0

# The base image's python is Debian-managed (PEP 668) with torch baked into
# system dist-packages; builder pip installs target that same interpreter.
# Torch's CUDA headers (ATen/cuda/CUDAContext.h) include cublas/cusparse/
# cusolver headers that live in the pip nvidia wheels rather than
# $CUDA_HOME/include, so point both compilers at them.
#
# Arch matrix: native SASS for Ampere (sm_86), Ada (sm_89), Hopper (sm_90a)
# and Blackwell (sm_120), plus compute_120 PTX - Blackwell pods report
# sm_120 or sm_121, and the PTX covers sm_121 via driver JIT. The KJNodes
# MiniMax H3 memory-efficient Sage patch only takes its compiled-kernel path
# on Blackwell, which is why this matters here and not on Ada/Hopper.
#
# NOTE: SageAttention's setup.py splits TORCH_CUDA_ARCH_LIST on ';' only
# (not on spaces like torch does) - with spaces the whole string parses as a
# single arch and only _qattn_sm80/_fused get built.
#
# Concurrency: MAX_JOBS controls BOTH the extension-thread count and ninja -j,
# and setup.py hardcodes --threads=8 inside each nvcc (8 ptxas/cicc per
# invocation). NVCC_APPEND_FLAGS appends --threads=1 and nvcc keeps the last
# occurrence of a repeated option, so every nvcc stays single-threaded -
# MAX_JOBS is therefore the exact nvcc process count, and 4 on the 4-core
# 16 GB hosted runner means one nvcc per core with no oversubscription.
# If a build ever dies under memory pressure, drop to MAX_JOBS=2; never raise
# it to 8, which revives the 32-thread storm. This stage only runs when the
# wheel needs rebuilding.
ENV TORCH_CUDA_ARCH_LIST="8.6;8.9;9.0;12.0+PTX" \
    MAX_JOBS=4 \
    NVCC_APPEND_FLAGS="--threads=1" \
    CUDA_HOME=/usr/local/cuda-12.9 \
    LIBRARY_PATH=/usr/local/cuda-12.9/lib64/stubs \
    PIP_BREAK_SYSTEM_PACKAGES=1 \
    CPATH=/usr/local/lib/python3.12/dist-packages/nvidia/cublas/include:/usr/local/lib/python3.12/dist-packages/nvidia/cusparse/include:/usr/local/lib/python3.12/dist-packages/nvidia/cusolver/include \
    NVCC_PREPEND_FLAGS="-I/usr/local/lib/python3.12/dist-packages/nvidia/cublas/include -I/usr/local/lib/python3.12/dist-packages/nvidia/cusparse/include -I/usr/local/lib/python3.12/dist-packages/nvidia/cusolver/include"

RUN . /etc/os-release \
    && case "${VERSION_ID%.*}" in \
        20) CUDA_REPO=ubuntu2004 ;; \
        22) CUDA_REPO=ubuntu2204 ;; \
        24) CUDA_REPO=ubuntu2404 ;; \
        *) echo "no CUDA apt repo mapping for Ubuntu ${VERSION_ID}" >&2; exit 1 ;; \
    esac \
    && apt-get update \
    && apt-get install --yes --no-install-recommends \
        build-essential \
        ca-certificates \
        curl \
        git \
    && curl -fsSL "https://developer.download.nvidia.com/compute/cuda/repos/${CUDA_REPO}/x86_64/cuda-keyring_1.1-1_all.deb" \
        -o /tmp/cuda-keyring.deb \
    && dpkg -i /tmp/cuda-keyring.deb \
    && rm /tmp/cuda-keyring.deb \
    && apt-get update \
    && apt-get install --yes --no-install-recommends \
        cuda-nvcc-12-9 \
        cuda-cccl-12-9 \
        cuda-cuobjdump-12-9 \
    && rm -rf /var/lib/apt/lists/* \
    && python -m pip install --no-cache-dir packaging ninja wheel \
    && git clone --depth 1 --branch "${SAGEATTN_REF}" https://github.com/thu-ml/SageAttention.git /tmp/SageAttention

# setup.py shares one gencode list across every extension, so the Hopper-only
# _qattn_sm90 sources (inline wgmma PTX, unguarded for older arches) get
# compiled for compute_86/89/120 too and ptxas rejects them. Give that
# extension its own compute_90a-only gencode list; the module only ever loads
# on Hopper.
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

# Strictly serial build (see MAX_JOBS above), then verify the wheel before
# shipping: all four compiled modules present, per-module arch SASS present,
# and every .so linked against the libcudart.so.12 that torch ships.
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
# Arch expectations per module: the Blackwell-serving modules must carry
# sm_120 SASS, the Hopper-only module must carry sm_90a.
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
    elf = subprocess.run(["/usr/local/cuda-12.9/bin/cuobjdump", "--list-elf", path],
                         capture_output=True, text=True)
    sass = set(l.strip().rsplit(".", 2)[-2]
               for l in elf.stdout.splitlines() if l.strip())
    for arch in required.get(module, []):
        assert arch in sass, f"{so}: missing {arch} SASS (found {sorted(sass)})"
    needed = subprocess.run(["objdump", "-p", path], capture_output=True, text=True)
    assert "libcudart.so.12" in needed.stdout, f"{so}: unexpected cudart dependency:\n{needed.stdout}"
print("wheel modules, per-arch SASS and libcudart.so.12 linkage verified")
CHECK

FROM comfy-base

ARG KJNODES_REPO=https://github.com/kijai/ComfyUI-KJNodes.git
ARG KJNODES_REF=35e5956193769d18a13136cdedb73a36a05c73e6

COPY --from=sageattention-wheel /wheels /opt/sageattention-wheels

RUN git init /opt/ComfyUI/custom_nodes/kjnodes \
    && git -C /opt/ComfyUI/custom_nodes/kjnodes remote add origin "${KJNODES_REPO}" \
    && git -C /opt/ComfyUI/custom_nodes/kjnodes fetch --depth=1 origin "${KJNODES_REF}" \
    && git -C /opt/ComfyUI/custom_nodes/kjnodes checkout --detach FETCH_HEAD \
    && python -m pip install \
        --constraint /opt/pytorch-constraints.txt \
        --requirement /opt/ComfyUI/custom_nodes/kjnodes/requirements.txt \
        --no-deps /opt/sageattention-wheels/sageattention-*.whl \
    && python -c 'import sageattention'

COPY model-manifest.txt /opt/model-manifest.txt
RUN --mount=type=bind,source=model-sources.txt,target=/tmp/model-sources.txt \
    base64 -w 0 /tmp/model-sources.txt > /opt/sources.b64
COPY download-models.sh /usr/local/bin/download-models
COPY start-comfyui.sh /usr/local/bin/start-comfyui
COPY startup-functions.sh /usr/local/bin/startup-functions.sh

COPY workflows/text-to-image.workflow.json /opt/workflows/Text_to_Image.json
COPY workflows/image-to-image.workflow.json /opt/workflows/Image_to_Image.json
COPY workflows/image-to-video.workflow.json /opt/workflows/Image_to_Video.json

RUN printf 'KJNodes %s\n' "$(git -C /opt/ComfyUI/custom_nodes/kjnodes rev-parse HEAD)" >> /opt/BUILD_COMMITS \
    && sha256sum /opt/model-manifest.txt \
        | cut -d ' ' -f 1 > /opt/MODEL_MANIFEST_ID \
    && chmod 0755 /usr/local/bin/download-models /usr/local/bin/start-comfyui \
    && rm -rf /opt/sageattention-wheels \
    && apt-get purge --yes \
        build-essential \
        git \
    && apt-get autoremove --yes \
    && rm -rf /var/lib/apt/lists/* \
    && python -c \
        'import os, torch; expected = os.environ["PYTORCH_CUDA_VERSION"]; actual = torch.version.cuda; assert actual == expected, f"expected CUDA {expected}, got {actual}"'

ENTRYPOINT ["/usr/bin/tini", "-s", "-g", "--", "/usr/local/bin/start-comfyui"]
