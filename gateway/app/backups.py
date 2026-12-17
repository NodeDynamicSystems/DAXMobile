"""Nightly backups of the gateway's own data (people, lists, inbox, activity, errands, settings).

Each backup is one .tar.gz in BACKUP_DIR. SQLite files are copied with SQLite's online
backup, so a backup taken while the gateway is busy is still consistent. Point BACKUP_DIR
at a different disk or a NAS share so a dead boot disk doesn't take the backups with it.
"""
from __future__ import annotations

import io
import logging
import os
import sqlite3
import tarfile
import tempfile
import time
from datetime import datetime

log = logging.getLogger("dax.backups")


class Backups:
    def __init__(self, data_dir: str, backup_dir: str, keep: int):
        self.data_dir = data_dir
        self.backup_dir = backup_dir
        self.keep = max(1, keep)
        self.last_error: str | None = None

    @property
    def enabled(self) -> bool:
        return bool(self.backup_dir)

    def list(self) -> list[dict]:
        if not self.enabled or not os.path.isdir(self.backup_dir):
            return []
        items = []
        for name in sorted(os.listdir(self.backup_dir), reverse=True):
            if name.startswith("dax-gateway-") and name.endswith(".tar.gz"):
                path = os.path.join(self.backup_dir, name)
                st = os.stat(path)
                items.append({"name": name, "size": st.st_size, "created_at": st.st_mtime})
        return items

    def run(self) -> dict:
        """Take a backup now. Returns the new backup's entry."""
        os.makedirs(self.backup_dir, exist_ok=True)
        name = f"dax-gateway-{datetime.now().strftime('%Y%m%d-%H%M%S')}.tar.gz"
        final = os.path.join(self.backup_dir, name)
        partial = final + ".partial"
        try:
            with tempfile.TemporaryDirectory() as scratch, tarfile.open(partial, "w:gz") as tar:
                for entry in sorted(os.listdir(self.data_dir)):
                    src = os.path.join(self.data_dir, entry)
                    if not os.path.isfile(src) or entry.endswith(("-wal", "-shm", "-journal")):
                        continue
                    if entry.endswith(".db"):
                        copy = os.path.join(scratch, entry)
                        with sqlite3.connect(src) as source, sqlite3.connect(copy) as dest:
                            source.backup(dest)
                        tar.add(copy, arcname=entry)
                    else:
                        tar.add(src, arcname=entry)
                info = tarfile.TarInfo("BACKUP.txt")
                note = f"DAX gateway backup taken {datetime.now().isoformat(timespec='seconds')}\n".encode()
                info.size, info.mtime = len(note), time.time()
                tar.addfile(info, io.BytesIO(note))
            os.replace(partial, final)
        except Exception as exc:
            self.last_error = f"{exc.__class__.__name__}: {exc}"
            log.exception("backup failed")
            if os.path.exists(partial):
                os.remove(partial)
            raise
        self.last_error = None
        for old in self.list()[self.keep:]:
            os.remove(os.path.join(self.backup_dir, old["name"]))
        log.info("backup written: %s", name)
        return next(b for b in self.list() if b["name"] == name)

    def status(self) -> dict:
        items = self.list()
        return {"enabled": self.enabled, "keep": self.keep, "count": len(items),
                "last": items[0] if items else None, "last_error": self.last_error, "backups": items[:30]}
