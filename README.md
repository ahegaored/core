<img src="docs/logo.png" width="72" alt="ahegaored/core">

# ahegaored/core

[![Image build](https://img.shields.io/github/actions/workflow/status/ahegaored/core/publish.yaml?branch=main&label=publish&logo=githubactions&logoColor=white)](https://github.com/ahegaored/core/actions/workflows/publish.yaml)
[![Docker platform: linux/amd64](https://img.shields.io/badge/Docker-linux%2Famd64-2496ED?logo=docker&logoColor=white)](#run-ahegaoredcore-locally)
[![CUDA runtime: 12.8](https://img.shields.io/badge/CUDA-12.8-76B900?logo=nvidia&logoColor=white)](Dockerfile)
[![ComfyUI: 3 workflows](https://img.shields.io/badge/ComfyUI-3_workflows-AC4776)](#workflows)
[![License: Apache-2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

The ComfyUI-based backend for creating studio-grade adult content.

## Workflows

Core comes with three workflows.

| Text to image | Image to image | Image to video |
| --- | --- | --- |
| Describe the subject, pose, lighting, and framing to create a still. | Refine makeup, lighting, or styling while preserving the subject’s likeness. | Describe subject and camera movement to turn a still into a short video with matching audio. |

## Getting started

For all three workflows, it's recommended to use an NVIDIA GPU with at least 32 GB of VRAM and 90 GB of free space in `/workspace`.

### Running locally

Save your [Hugging Face token](https://huggingface.co/settings/tokens) and [Civitai API key](https://civitai.com/user/account) in a file named `.env`.

```dotenv
HF_TOKEN=your_hugging_face_token
CA_TOKEN=your_civitai_key
```

Install Docker with NVIDIA GPU support:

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

- **Windows:** install the latest [NVIDIA driver](https://www.nvidia.com/Download/index.aspx) and [Docker Desktop](https://www.docker.com/products/docker-desktop/) with the WSL 2 backend, then wait until Docker Desktop shows **Engine running**. The driver shares the GPU into WSL 2. If `wsl --list --verbose` reports `WSL1` for a distribution, convert it with `wsl --set-version <name> 2` first.

Verify GPU access from Docker:

```sh
docker run --rm --gpus all ubuntu nvidia-smi
```

Run this command from the folder containing `.env`.

```sh
docker run -d --name comfyui --gpus all --env-file .env -p 127.0.0.1:8188:8188 -v comfyui:/workspace ghcr.io/ahegaored/core:latest
```

The first start downloads all required models; interrupted downloads resume on the next start. Docker keeps models and outputs in the `comfyui` volume, so they survive restarts and updates.

Once ComfyUI reports `To see the GUI go to: http://0.0.0.0:8188`, open [http://localhost:8188](http://localhost:8188) in your browser.

Stop and start the container with `docker stop comfyui` and `docker start comfyui`. To update, pull the newest image, remove the container, and run the `docker run` command again:

```sh
docker pull ghcr.io/ahegaored/core:latest
docker rm -f comfyui
```

### Troubleshooting

| Symptom | Resolution |
| --- | --- |
| `nvidia-smi` is missing | Install the latest NVIDIA driver, restart the computer, and run it again. |
| Docker cannot use the GPU on Windows | Run `wsl --update` in PowerShell, restart Windows, start Docker Desktop, and enable WSL integration under **Settings → Resources → WSL Integration**. |
| Docker cannot use the GPU on Linux | Run `sudo nvidia-ctk runtime configure --runtime=docker`, restart Docker, and test again. |
| `localhost:8188` does not open | Wait until the logs report `To see the GUI go to: http://0.0.0.0:8188` and keep Docker running. |
| Not enough disk space | Free at least 90 GB before the first start; the download resumes where it stopped. |
| Generation quality looks distorted | Keep the sampler, CFG, and LoRA settings from the shipped workflows; they are pre-calibrated. |

### Running on RunPod

1. Create a [custom Pod template](https://docs.runpod.io/pods/templates/create-custom-template) with `ghcr.io/ahegaored/core:latest`.
2. Mount persistent storage at `/workspace` and set both environment variables using RunPod secrets.
3. Expose HTTP port `8188` and deploy the Pod. Once ComfyUI starts, open **Connect** and select port `8188`. If the page does not load through the proxy, add a trailing slash to the URL and reload.
4. Stop the Pod when not generating to avoid GPU charges; persistent storage keeps models and outputs.

---

## Disclaimer

You are solely responsible for how you use the software and for everything you create, store, or distribute with it. Use it only in compliance with all applicable laws. Do not use it to create sexual content depicting minors, real or fictional, or intimate content of a real person without their consent. You must be of legal age in your jurisdiction to use the software.

## License

Distributed under the [Apache License 2.0](LICENSE).
