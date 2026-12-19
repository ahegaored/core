import hashlib
import logging
import os
from pathlib import Path
import shutil
import tempfile
import threading
import time
from concurrent.futures import Future, ThreadPoolExecutor, wait

from comfy.container_memory import MODELS, RAM_RESERVE, available_ram


WORKSPACE = Path('/workspace/models')
LOCAL = Path('/opt')
DISK_RESERVE = 10 << 30
_pending = {}
_idle = ThreadPoolExecutor(max_workers=1, thread_name_prefix='model-prefetch')
_urgent = {}
_prefetching = set()
_pool = ThreadPoolExecutor(max_workers=2, thread_name_prefix='model-cache')


def copy_verified(source, target, size, digest, background=False):
    start = time.monotonic()
    try:
        # Resources can change while a background transfer waits behind other files.
        if background and (available_ram() < RAM_RESERVE or
                           shutil.disk_usage(LOCAL).free < size + DISK_RESERVE):
            logging.info('[models] Deferring %s until requested', source.name)
            return source
        target.parent.mkdir(parents=True, exist_ok=True)
        checksum = hashlib.sha256()
        with tempfile.TemporaryDirectory(dir=target.parent) as staging:
            tmp = Path(staging) / source.name
            with source.open('rb') as reader, tmp.open('wb') as writer:
                for chunk in iter(lambda: reader.read(4 << 20), b''):
                    # Yield the background reader to active model loads.
                    if background:
                        urgent = _urgent
                        if source not in urgent and any(not task.done() for task in urgent.values()):
                            wait(urgent.values())
                    checksum.update(chunk)
                    writer.write(chunk)
            if tmp.stat().st_size != size or checksum.hexdigest() != digest:
                raise ValueError(f'Model verification failed for {source.name}')
            tmp.replace(target)
        elapsed = max(time.monotonic() - start, 0.001)
        logging.info('[models] Cached %s in %.1fs (%.1f MiB/s)', source.name, elapsed, size / elapsed / 2**20)
        return target
    except OSError as error:
        logging.warning('[models] Using workspace for %s: %s', source.name, error)
        return source


def prefetch():
    prepare(MODELS, background=True)


def prepare(models, background=False):
    global _urgent
    if not os.environ.get('RUNPOD_POD_ID'):
        return
    try:
        if LOCAL.stat().st_dev == WORKSPACE.stat().st_dev:
            return
        entries = [(WORKSPACE / name, size, digest) for name, size, digest in models]
        # A cancelled prompt may leave copies draining in the two reader threads.
        reserved = sum(size for future, size in _pending.values() if not future.done())
        free = shutil.disk_usage(LOCAL).free - DISK_RESERVE - reserved
        # On smaller disks leave space for whichever workflow is actually requested.
        if background:
            missing = sum(size for source, size, digest in entries
                          if not (LOCAL / 'comfy-weights' / digest / source.name).is_file())
            if missing > free:
                logging.info('[models] Limited container disk, caching on demand')
                return
        selected = []
        for source, size, digest in sorted(entries, key=lambda e: -e[1]):
            target = LOCAL / 'comfy-weights' / digest / source.name
            if source in _pending and not _pending[source][0].done():
                future = _pending[source][0]
                if background or source not in _prefetching or not future.cancel():
                    continue
                # Promote queued prefetches without reserving the same bytes twice.
                _prefetching.discard(source)
                _pending[source] = (_pool.submit(copy_verified, source, target, size, digest), size)
                continue
            if target.is_file() and target.stat().st_size == size:
                ready = Future()
                ready.set_result(target)
                _pending[source] = (ready, size)
            elif size <= free and available_ram() >= RAM_RESERVE:
                free -= size
                selected.append((source, target, size, digest))
            else:
                _pending.pop(source, None)
                logging.info('[models] Insufficient local space or RAM, using workspace for %s', source.name)

        # Start the encoder and VAEs early so encoding can overlap the diffusion model copy.
        order = {'text_encoders': 0, 'vae': 1, 'diffusion_models': 2}
        pool = _idle if background else _pool
        for entry in sorted(selected, key=lambda e: order.get(e[0].parent.name, 3)):
            source, _, size, _ = entry
            if background:
                _prefetching.add(source)
            else:
                _prefetching.discard(source)
            _pending[source] = (pool.submit(copy_verified, *entry, background), size)
        if not background:
            _urgent = {source: _pending[source][0] for source, _, _ in entries if source in _pending}
            hits = sum(task.done() and not task.exception() and task.result() != source
                       for source, task in _urgent.items())
            logging.info('[models] %d/%d requested weights ready locally, %d pending',
                         hits, len(entries), sum(not task.done() for task in _urgent.values()))
    except OSError as error:
        logging.warning('[models] Local caching unavailable: %s', error)


def resolve(path):
    if not _pending or threading.current_thread() is threading.main_thread():
        return path
    source = Path(os.path.realpath(path))
    entry = _pending.get(source)
    if entry is None:
        return path
    start = time.monotonic()
    target = entry[0].result()
    elapsed = time.monotonic() - start
    if elapsed >= 0.1:
        logging.info('[models] Waited %.1fs for %s', elapsed, source.name)
    return str(target) if target.is_file() else path
