#!/usr/bin/env python3
"""把后端打成随应用携带的部署包。内容不变时输出逐字节相同，便于校验是否过期。

用法：python3 tools/pack_backend.py [--check]
"""
import gzip
import io
import sys
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "backend"
TARGET = ROOT / "entry/src/main/resources/rawfile/waleno-backend.tar.gz"


def files() -> list[Path]:
    chosen = [SOURCE / name for name in ("run.py", "requirements.txt", "README.md", "LICENSE")]
    for folder in ("app", "deploy"):
        chosen += [p for p in (SOURCE / folder).rglob("*") if p.is_file() and p.suffix in (".py", ".sh", ".service", ".md")]
    return sorted(p for p in chosen if p.is_file())


def build() -> bytes:
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for path in files():
            data = path.read_bytes()
            info = tarfile.TarInfo("waleno-backend/" + path.relative_to(SOURCE).as_posix())
            info.size = len(data)
            info.mode = 0o755 if path.suffix == ".sh" else 0o644
            tar.addfile(info, io.BytesIO(data))
    return gzip.compress(raw.getvalue(), 9, mtime=0)


def contents(data: bytes) -> dict[str, bytes]:
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tar:
        return {m.name: tar.extractfile(m).read() for m in tar.getmembers()}


if __name__ == "__main__":
    fresh = build()
    if "--check" in sys.argv:
        # 压缩结果随 zlib 版本变化，按解开后的内容比较。
        if not TARGET.exists() or contents(TARGET.read_bytes()) != contents(fresh):
            sys.exit("部署包已过期，请运行 python3 tools/pack_backend.py")
        print("backend package is current")
    else:
        TARGET.write_bytes(fresh)
        print(TARGET.relative_to(ROOT), len(fresh))
