from pathlib import Path

from comfy.system_memory import virtual_memory_available as available_ram

RAM_RESERVE = 8 << 30


def read_manifest(path):
    entries = []
    for line in path.read_text().splitlines():
        if line and not line.startswith('#'):
            name, size, digest = line.split('|')
            entries.append((Path(name), int(size), digest))
    return entries


MODELS = read_manifest(Path('/opt/model-manifest.txt'))


def requested_models(prompt):
    names = {value for node in prompt.values() for value in node.get('inputs', {}).values()
             if isinstance(value, str) and value.endswith('.safetensors')}
    return [entry for entry in MODELS if entry[0].name in names]


def constrained(models):
    # Budget the entire incoming set, even if some weights are already resident.
    return not models or available_ram() < RAM_RESERVE + sum(size for _, size, _ in models)
