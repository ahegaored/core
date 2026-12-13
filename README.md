# Getting started

One ComfyUI image for text-to-image, image-to-image, and image-to-video workflows.

## Running ComfyUI

Use Docker with NVIDIA GPU support. Set `HF_TOKEN` to your Hugging Face token.

```sh
docker build -t core .
docker run --rm --gpus all -p 127.0.0.1:8188:8188 -e HF_TOKEN -v comfyui:/workspace core
```

Open [ComfyUI](http://localhost:8188) once the models finish downloading. Docker keeps models and outputs in the `comfyui` volume.
