<img src="docs/logo.png" width="72" alt="ahegaored/core">

# ahegaored/core

[![Image build](https://img.shields.io/github/actions/workflow/status/ahegaored/core/image.yml?branch=main&label=build&logo=githubactions&logoColor=white)](https://github.com/ahegaored/core/actions/workflows/image.yml)
[![Docker platform: linux/amd64](https://img.shields.io/badge/Docker-linux%2Famd64-2496ED?logo=docker&logoColor=white)](#run-ahegaoredcore-locally)
[![CUDA runtime: 12.8](https://img.shields.io/badge/CUDA-12.8-76B900?logo=nvidia&logoColor=white)](Dockerfile)
[![ComfyUI: 3 workflows](https://img.shields.io/badge/ComfyUI-3_workflows-AC4776)](#workflows)

**ahegaored/core** is the ComfyUI package for creating game art and animated scenes. Generate a character from a prompt, refine the design, then animate it with sound. All three workflows run in one Docker image on your own NVIDIA GPU or on RunPod.

## Workflows

Open **Workflows** in ComfyUI and choose a starting point. The editing and video workflows include [default.png](assets/default.png) so you can try them before uploading your own image.

| Text to image | Image to image | Image to video |
| --- | --- | --- |
| [![Text to image workflow](docs/text-to-image.webp)](docs/text-to-image.webp) | [![Image to image workflow](docs/image-to-image.webp)](docs/image-to-image.webp) | [![Image to video workflow](docs/image-to-video.webp)](docs/image-to-video.webp) |
| Describe a character or setting to generate a concept image. | Change details such as makeup or lighting while keeping the character recognizable. | Start with a still and describe the motion to generate a short clip with matching audio. |

## Getting started

For all three workflows, we recommend an NVIDIA GPU with at least 32 GB of VRAM and 90 GB of free space in `/workspace`.

Set `HF_TOKEN` to your Hugging Face access token and `CA_TOKEN` to your Civitai API key. The first start downloads about 65 GB of models. Keep `/workspace` on a persistent volume to reuse the models and save your outputs.

### Run ahegaored/core locally

Install Docker with NVIDIA GPU support. Export both tokens in your shell, then run from the repository root:

```sh
docker build -t ahegaored/core .
docker run --rm --gpus all -p 127.0.0.1:8188:8188 \
  -e HF_TOKEN -e CA_TOKEN -v comfyui:/workspace ahegaored/core
```

Open [ComfyUI](http://localhost:8188) once the models finish downloading.

### Run ahegaored/core on RunPod

1. Create a [custom Pod template](https://docs.runpod.io/pods/templates/create-custom-template) with `ghcr.io/ahegaored/core:latest`.
2. Mount persistent storage at `/workspace` and set both environment variables using RunPod secrets.
3. Expose HTTP port `8188` and deploy the Pod. Once ComfyUI starts, open **Connect** and select port `8188`.

The [HTTP proxy](https://docs.runpod.io/pods/configuration/expose-ports) URL is public. Protect access before uploading private files.
