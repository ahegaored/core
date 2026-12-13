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
| [![Text to image workflow](docs/text-to-image.webp)](docs/text-to-image.webp) | [![Image to image workflow](docs/image-to-image.webp)](docs/image-to-image.webp) | [![Image to video workflow](docs/image-to-video.webp)](docs/image-to-video.webp) |
| Describe the subject, pose, lighting, and framing to create a still. | Refine makeup, lighting, or styling while preserving the subject’s likeness. | Describe subject and camera movement to turn a still into a short video with matching audio. |

## Getting started

For all three workflows, we recommend an NVIDIA GPU with at least 32 GB of VRAM and 90 GB of free space in `/workspace`.

### Running locally

Install [Docker](https://www.docker.com/products/docker-desktop/) with NVIDIA GPU support. Save your [Hugging Face token](https://huggingface.co/settings/tokens) and [Civitai API key](https://civitai.com/user/account) in a file named `.env`.

```dotenv
HF_TOKEN=your_hugging_face_token
CA_TOKEN=your_civitai_key
```

Run this command from the folder containing `.env`.

```sh
docker run -d --gpus all --env-file .env -p 127.0.0.1:8188:8188 -v comfyui:/workspace ghcr.io/ahegaored/core:latest
```

The first start downloads all required models. Docker keeps your models and outputs in the `comfyui` volume.

Once done, open [http://localhost:8188](http://localhost:8188) in your browser.

### Running on RunPod

1. Create a [custom Pod template](https://docs.runpod.io/pods/templates/create-custom-template) with `ghcr.io/ahegaored/core:latest`.
2. Mount persistent storage at `/workspace` and set both environment variables using RunPod secrets.
3. Expose HTTP port `8188` and deploy the Pod. Once ComfyUI starts, open **Connect** and select port `8188`.

---

## Disclaimer

You are solely responsible for how you use the software and for everything you create, store, or distribute with it. Use it only in compliance with all applicable laws. Do not use it to create sexual content depicting minors, real or fictional, or intimate content of a real person without their consent. You must be of legal age in your jurisdiction to use the software.

## License

Distributed under the [Apache License 2.0](LICENSE).
