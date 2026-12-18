from pathlib import Path

from comfy.system_memory import virtual_memory_available as available_ram, virtual_memory_total as total_ram

MODEL_BYTES = sum(int(line.split('|')[1]) for line in Path('/opt/model-manifest.txt').read_text().splitlines()
                  if line and not line.startswith('#'))


def constrained():
    return total_ram() <= MODEL_BYTES + (8 << 30) or available_ram() < (8 << 30)
