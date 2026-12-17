from pathlib import Path

import psutil


def memory_files(root=Path('/sys/fs/cgroup'), membership=Path('/proc/self/cgroup')):
    groups = []
    try:
        for line in membership.read_text().splitlines():
            _, controllers, path = line.split(':', 2)
            if '..' in Path(path).parts:
                continue
            if not controllers:
                groups.append((root, path, 'memory.max', 'memory.current'))
            elif 'memory' in controllers.split(','):
                groups.append((root / 'memory', path, 'memory.limit_in_bytes', 'memory.usage_in_bytes'))
    except OSError:
        pass
    groups.extend([(root, '/', 'memory.max', 'memory.current'),
                   (root / 'memory', '/', 'memory.limit_in_bytes', 'memory.usage_in_bytes')])
    limits = {}
    for base, path, limit, usage in groups:
        directory = base / path.lstrip('/')
        while True:
            try:
                size = int((directory / limit).read_text())
                if size > 0:
                    limits[directory / usage] = size
            except (OSError, ValueError):
                pass
            if directory == base:
                break
            directory = directory.parent
    return limits


LIMITS = memory_files()
MODEL_BYTES = sum(int(line.split('|')[1]) for line in Path('/opt/model-manifest.txt').read_text().splitlines()
                  if line and not line.startswith('#'))


def total_ram():
    return min([psutil.virtual_memory().total, *LIMITS.values()])


def available_ram():
    available = psutil.virtual_memory().available
    for usage, limit in LIMITS.items():
        try:
            used = int(usage.read_text())
        except (OSError, ValueError):
            continue
        available = min(available, max(0, limit - used))
    return available


def constrained():
    return total_ram() <= MODEL_BYTES + (8 << 30) or available_ram() < (8 << 30)
