"""Linux installer file transaction. Call under an exclusive lock on the config directory."""
import fcntl
import json
import os
from pathlib import Path
import shutil
import uuid
import sys
import tempfile


TX = '.soliton-config-tx'
MARK = 'soliton-config-v1'


def snapshot(src, dst):
    shutil.copy2(src, dst)
    a, b = src.stat(), dst.stat()
    if (a.st_uid, a.st_gid) != (b.st_uid, b.st_gid):
        os.chown(dst, a.st_uid, a.st_gid)
        shutil.copystat(src, dst)
    sync(dst)


def sync(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def lock(fd):
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise SystemExit('configuration directory already locked by another install')


def allowed(name):
    # Managed set: top-level files, client/*, and exactly lib/gen_clients.py
    # (the single share renderer deployed by install.sh). Any other nested
    # path is refused so a staged tree can never publish outside the set.
    parts = Path(name).parts
    if not all(p not in ('.', '..', '/') and not p.startswith('.') for p in parts):
        return False
    return (len(parts) == 1
            or (len(parts) == 2 and parts[0] == 'client')
            or parts == ('lib', 'gen_clients.py'))


def verify(tx):
    if tx.is_symlink() or not tx.is_dir() or (tx / 'owner').read_text() != MARK:
        raise RuntimeError('unrecognized transaction directory; manual inspection required')


def retire(root):
    # Remove the active name atomically before deleting any recovery material.
    tmp = root / ('.soliton-done-' + uuid.uuid4().hex)
    os.replace(root / TX, tmp)
    sync(root)
    shutil.rmtree(tmp)


def recover(root):
    tx = root / TX
    if not os.path.lexists(tx):
        return
    verify(tx)
    intent = tx / 'intent.json'
    if intent.exists():
        plan = json.loads(intent.read_text())
        for name, existed in reversed(plan['changes']):
            if (not allowed(name) or (root / 'client').is_symlink()
                    or (root / 'lib').is_symlink()):
                raise RuntimeError('unsafe recovery target')
            dst = root / name
            if existed:
                # Keep the snapshot intact even if rollback itself is interrupted.
                orig = tx / 'old' / name
                scratch = tx / 'restore'
                if scratch.exists():
                    scratch.unlink()
                snapshot(orig, scratch)
                os.replace(scratch, dst)
            elif dst.exists():
                dst.unlink()
        for sub, key in (('client', 'new_client'), ('lib', 'new_lib')):
            d = root / sub
            if d.exists() and not d.is_symlink():
                if plan.get(key) and not any(d.iterdir()):
                    d.rmdir()
                else:
                    sync(d)
        sync(root)
        print('Restored previous configuration files; verify service state.', file=sys.stderr)
    retire(root)


def begin(root):
    recover(root)
    tmp = Path(tempfile.mkdtemp(dir=root, prefix='.soliton-prep-'))
    (tmp / 'owner').write_text(MARK)
    (tmp / 'new' / 'client').mkdir(parents=True)
    (tmp / 'old' / 'client').mkdir(parents=True)
    (tmp / 'new' / 'lib').mkdir(parents=True)
    (tmp / 'old' / 'lib').mkdir(parents=True)
    sync(tmp / 'owner')
    sync(tmp)
    os.rename(tmp, root / TX)
    sync(root)


def rebase_tls(new, root):
    # Only generated TLS files move. Never rewrite arbitrary string values.
    path = new / 'sing-box.json'
    cfg = json.loads(path.read_text(encoding='utf-8'))
    changed = False
    for inbound in cfg.get('inbounds', []):
        tls = inbound.get('tls') or {}
        for key, name in [('certificate_path', 'hy2-cert.pem'), ('key_path', 'hy2-key.pem')]:
            if tls.get(key) == str(new / name) and (new / name).is_file():
                tls[key] = str(root / name)
                changed = True
    if changed:
        path.write_text(json.dumps(cfg, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')


def publish(root):
    tx = root / TX
    verify(tx)
    if (tx / 'intent.json').exists():
        raise RuntimeError('transaction already published')
    new = tx / 'new'
    client = root / 'client'
    lib = root / 'lib'
    for d in (client, lib):
        if d.is_symlink() or (d.exists() and not d.is_dir()):
            raise RuntimeError(f'{d.name} must be a real directory')
    rebase_tls(new, root)
    changes = []
    # The server config is the final publication point, after dependencies.
    for src in sorted(new.rglob('*'), key=lambda f: (f.name == 'sing-box.json', str(f))):
        if src in (new / 'client', new / 'lib') and not src.is_symlink():
            continue
        name = str(src.relative_to(new))
        dst = root / name
        if not allowed(name) or src.is_symlink() or not src.is_file() or dst.is_symlink():
            raise RuntimeError('unsafe configuration entry')
        exists = dst.exists()
        if exists:
            if not dst.is_file():
                raise RuntimeError('target is not a regular file')
            a, b = src.stat(), dst.stat()
            if ((a.st_mode, a.st_uid, a.st_gid, a.st_size) ==
                    (b.st_mode, b.st_uid, b.st_gid, b.st_size)
                    and src.read_bytes() == dst.read_bytes()):
                continue
            snapshot(dst, tx / 'old' / name)
        sync(src)
        changes.append((name, exists))
    for d in (tx / 'old' / 'client', tx / 'old' / 'lib', tx / 'old'):
        sync(d)
    temp = tx / 'intent.tmp'
    temp.write_text(json.dumps(dict(changes=changes, new_client=not client.exists(),
                                    new_lib=not lib.exists())))
    sync(temp)
    os.replace(temp, tx / 'intent.json')
    sync(tx)
    client.mkdir(mode=0o700, exist_ok=True)
    lib.mkdir(mode=0o700, exist_ok=True)
    for name, _ in changes:
        os.replace(new / name, root / name)
    sync(client)
    sync(lib)
    sync(root)
    print('configuration files changed:', len(changes))


def commit(root):
    verify(root / TX)
    if not (root / TX / 'intent.json').is_file():
        raise RuntimeError('missing publication record')
    retire(root)


if __name__ == '__main__':
    op, directory = sys.argv[1:]
    root = Path(directory).absolute()
    if op == 'lock':
        if not os.path.samestat(os.fstat(9), root.stat()):
            raise SystemExit('incorrect install lock directory')
        lock(9)  # shared open file description held by the installer shell
    else:
        {'begin': begin, 'publish': publish, 'recover': recover, 'commit': commit}[op](root)
