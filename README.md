<img src="docs/logo.png" width="72" alt="ahegaored/core">

# ahegaored/core

[![Image build](https://img.shields.io/github/actions/workflow/status/ahegaored/core/publish.yaml?branch=main&label=publish&logo=githubactions&logoColor=white)](https://github.com/ahegaored/core/actions/workflows/publish.yaml)
[![Docker platform: linux/amd64](https://img.shields.io/badge/Docker-linux%2Famd64-2496ED?logo=docker&logoColor=white)](#run-ahegaoredcore-locally)
[![CUDA runtime: 13.0](https://img.shields.io/badge/CUDA-13.0-76B900?logo=nvidia&logoColor=white)](Dockerfile)
[![ComfyUI: 3 workflows](https://img.shields.io/badge/ComfyUI-3_workflows-AC4776)](#workflows)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

The ComfyUI-based backend for creating studio-grade adult content.

## Workflows

Core comes with three workflows.

| Text to image | Image to image | Image to video |
| --- | --- | --- |
| Describe the subject, pose, lighting, and framing to create a still. | Refine makeup, lighting, or styling while preserving the subject’s likeness. | Describe subject and camera movement to turn a still into a short video with matching audio. |

## Getting started

Hardware requirements depend on the workflows in use:

| Workflows | NVIDIA GPU memory | Free space in `/workspace` |
| --- | --- | --- |
| Text to image or image to image | 16 GB | 30 GB |
| Image to video | 32 GB | 60 GB |
| All three | 32 GB | 90 GB |

### Running locally

Install Docker with NVIDIA GPU support:

> [!NOTE]
> Only the steps for one operating system are needed: Linux or Windows, not both.

- **Linux:** install [Docker Engine](https://docs.docker.com/engine/install/) and the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html):

  ```sh
  curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | sudo gpg --batch --yes --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
  curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list | \
    sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' | \
    sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list > /dev/null
  sudo apt-get update
  sudo apt-get install -y nvidia-container-toolkit
  sudo nvidia-ctk runtime configure --runtime=docker
  sudo systemctl restart docker
  ```

- **Windows:** install the latest [NVIDIA driver](https://www.nvidia.com/Download/index.aspx) and [Docker Desktop](https://www.docker.com/products/docker-desktop/) with the WSL 2 backend. If Docker cannot see the GPU, run `wsl --update`, restart Windows, and start Docker Desktop again.

Verify GPU access:

```sh
docker run --rm --gpus all ubuntu nvidia-smi
```

Create a [Hugging Face read token](https://huggingface.co/settings/tokens) and a [Civitai API key](https://civitai.com/user/account), then run this command with both values filled in:

```sh
docker run -d --name comfyui --gpus all -e HF_TOKEN=your_hugging_face_token -e CA_TOKEN=your_civitai_key -p 127.0.0.1:8188:8188 -v comfyui:/workspace ghcr.io/ahegaored/core:latest
```

The first start downloads all models into the `comfyui` volume. Once ComfyUI is ready, open [http://localhost:8188](http://localhost:8188) in your browser.

Stop and start the container with `docker stop comfyui` and `docker start comfyui`. To update, pull the newest image and run the command again:

```sh
docker pull ghcr.io/ahegaored/core:latest
docker rm -f comfyui
```

### Running on RunPod

1. Create a [custom Pod template](https://docs.runpod.io/pods/templates/create-custom-template) with `ghcr.io/ahegaored/core:latest`.
2. Mount persistent storage at `/workspace`, sized per the table above, and set the `HF_TOKEN` and `CA_TOKEN` environment variables using RunPod secrets.
3. Expose HTTP port `8188` and deploy the Pod. Once ComfyUI starts, open **Connect** and select port `8188`.

RunPod warms the model cache in the background. When the container disk is separate from the workspace and has room for the weights plus 10 GiB of headroom, startup copies the models there and checks their hashes before use. Otherwise it reads the files to warm the operating system cache. The first pass reads about 65 GB. Logs report throughput per file. The workspace remains the persistent copy.

The Build Wheel workflow compiles SageAttention separately with PyTorch 2.11 and CUDA 13.0. The image build verifies the released wheel against the SHA-256 digest in `sageattention-requirements.txt` before installing it. Use a driver compatible with CUDA 13.0. ComfyUI retains automatic memory management so image workflows target 16 GB cards and video or mixed workloads target 32 GB cards. On a single larger GPU the launcher reserves excess VRAM above 32 GiB through ComfyUI when NVIDIA reports its capacity. ComfyUI uses the reservation for memory planning. Actual allocations can still exceed the target.

---

## Disclaimer

You are solely responsible for how you use the software and for everything you create, store, or distribute with it. Use it only in compliance with all applicable laws. Do not use it to create sexual content depicting minors, real or fictional, or intimate content of a real person without their consent. You must be of legal age in your jurisdiction to use the software.

## License

Distributed under the [Apache License 2.0](LICENSE).
