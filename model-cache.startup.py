"""Warm RunPod's model cache without delaying the ComfyUI listener."""

import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor


def copy_verified(source, target, digest, cache):
    # Only publish complete models. The workspace remains the fallback.
    checksum = hashlib.sha256()
    with tempfile.TemporaryDirectory(dir=cache) as staging:
        tmp = Path(staging) / source.name
        with source.open('rb') as reader, tmp.open('wb') as writer:
            for chunk in iter(lambda: reader.read(4 << 20), b''):
                checksum.update(chunk)
                writer.write(chunk)
        if checksum.hexdigest() != digest:
            raise OSError('model checksum mismatch')
        tmp.replace(target)


def warm(entry, root, cache):
    name, size, digest = entry
    source = root / name
    start = time.monotonic()
    try:
        if cache:
            target = cache / name
            if target.is_file() and target.stat().st_size == size:
                return
            copy_verified(source, target, digest, cache)
        else:
            with source.open('rb') as reader:
                while reader.read(4 << 20):
                    pass
        elapsed = max(time.monotonic() - start, 0.001)
        print(f'[models] Read {name} in {elapsed:.1f}s ({size / elapsed / 2**20:.1f} MiB/s)')
    except OSError as error:
        print(f'[models] Could not cache {name}: {error}')


def main(manifest, root, config):
    config.write_text('')
    entries = []
    for line in manifest.read_text().splitlines():
        if line and not line.startswith('#'):
            name, size, digest = line.split('|')
            entries.append((name, int(size), digest))

    cache = None
    local = config.parent
    if local.stat().st_dev != root.stat().st_dev:
        directory = local / ('comfy-weights-' + hashlib.sha256(manifest.read_bytes()).hexdigest()[:16])
        missing = sum(size for name, size, _ in entries if not (directory / name).is_file())
        if shutil.disk_usage(local).free >= missing + (10 << 30):
            cache = directory
            folders = {str(Path(name).parent) for name, _, _ in entries}
            for folder in folders:
                (cache / folder).mkdir(parents=True, exist_ok=True)
            paths = {folder: str(cache / folder) for folder in folders}
            config.write_text(json.dumps({'local': {'is_default': True, **paths}}))

    # Publish search paths before launch. ComfyUI falls back to /workspace
    # for each file until the verified local copy appears.
    if os.fork():
        return
    print('[models] Warming', cache or 'OS page cache')
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(lambda item: warm(item, root, cache),
                      sorted(entries, key=lambda e: -e[1])))
    print('[models] Background prefetch finished')


if __name__ == '__main__':
    main(*map(Path, sys.argv[1:]))
