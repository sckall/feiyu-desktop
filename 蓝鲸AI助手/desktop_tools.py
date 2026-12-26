"""Local Mac desktop actions. Only the server decides paths and destinations."""
import ctypes
import os
import secrets
import sqlite3
import stat
import threading
import time
from contextlib import contextmanager, closing
from pathlib import Path

FOLDER = "蓝鲸整理"
TYPES = {
    "图片": "png jpg jpeg gif heic avif webp tif tiff bmp svg",
    "文档": "pdf doc docx xls xlsx ppt pptx pages numbers key txt rtf odt csv",
    "视频": "mp4 mov m4v avi mkv webm",
    "音频": "mp3 wav m4a aac flac ogg",
    "压缩包": "zip rar 7z tar gz bz2 xz",
}
EXT = {ext: group for group, extensions in TYPES.items() for ext in extensions.split()}


def category(name):
    if not name or name.startswith((".", "~", "._")) or "/" in name or any(ord(c) < 32 for c in name):
        return None
    return EXT.get(Path(name).suffix.lower().lstrip("."))


@contextmanager
def directory(path, parent=None, create=False):
    if create:
        try:
            os.mkdir(path, 0o700, dir_fd=parent)
        except FileExistsError:
            pass
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
    try:
        yield fd
    finally:
        os.close(fd)


def identity(fd, name):
    st = os.stat(name, dir_fd=fd, follow_symlinks=False)
    if not stat.S_ISREG(st.st_mode) or getattr(st, 'st_flags', 0) & stat.UF_HIDDEN:
        return None
    return f"{st.st_dev}:{st.st_ino}:{st.st_size}:{st.st_mtime_ns}"


def occupied(fd, name):
    try:
        os.stat(name, dir_fd=fd, follow_symlinks=False)
        return True
    except FileNotFoundError:
        return False


def move_exclusive(src, dst, name):
    # macOS renameatx_np + RENAME_EXCL refuses to overwrite even in a race.
    rename = ctypes.CDLL(None, use_errno=True).renameatx_np
    rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    raw = os.fsencode(name)
    if rename(src, raw, dst, raw, 0x00000004):
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))


class DesktopTools:
    def __init__(self, desktop, state_dir):
        self.desktop = Path(desktop)
        self.db = Path(state_dir) / "desktop-moves.sqlite"
        self.lock = threading.RLock()
        self.plans = {}

    @contextmanager
    def journal(self):
        self.db.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with closing(sqlite3.connect(self.db, isolation_level=None)) as db:
            os.chmod(self.db, 0o600)
            db.execute("CREATE TABLE IF NOT EXISTS moves (id INTEGER PRIMARY KEY, batch TEXT, name TEXT, stamp TEXT)")
            yield db

    @contextmanager
    def target(self, root, group, create=False):
        with directory(FOLDER, root, create) as folder, directory(group, folder, create) as dest:
            yield dest

    def preview(self, action, group=""):
        if action not in ("organize", "list", "undo") or (group and group not in TYPES):
            raise ValueError("不支持这项桌面操作")
        undo = action == "undo"
        with self.lock, directory(self.desktop) as root:
            items, skipped = [], 0
            if undo:
                if not self.db.exists():
                    return dict(items=[], skipped=0)
                with self.journal() as db:
                    rows = db.execute("SELECT id,name,stamp FROM moves WHERE batch=(SELECT batch FROM moves ORDER BY id DESC LIMIT 1)").fetchall()
            else:
                rows = [(None, n, None) for n in sorted(os.listdir(root))]
            for row, name, saved in rows:
                kind = category(name)
                if not kind or (group and group != kind):
                    continue
                try:
                    if undo:
                        with self.target(root, kind) as folder:
                            if occupied(root, name) or identity(folder, name) != saved:
                                skipped += 1
                                continue
                        stamp = saved
                    else:
                        stamp = identity(root, name)
                        if stamp is None:
                            continue
                        if action == "organize":
                            try:
                                with self.target(root, kind) as folder:
                                    if occupied(folder, name):
                                        skipped += 1
                                        continue
                            except FileNotFoundError:
                                pass
                    items.append(dict(name=name, group=kind, stamp=stamp, row=row))
                except OSError:
                    skipped += 1
            token = None
            if items and action != "list":
                now = time.monotonic()
                self.plans = {k:v for k,v in self.plans.items() if v[0] > now}
                if len(self.plans) >= 12:
                    self.plans.pop(next(iter(self.plans)))
                token = secrets.token_urlsafe(24)
                self.plans[token] = (now+300, undo, items)
            return dict(plan=token, items=[dict(name=x["name"], group=x["group"]) for x in items], skipped=skipped)

    def apply(self, token, selected):
        with self.lock:
            plan = self.plans.pop(token, None)
            if not plan or time.monotonic() > plan[0]:
                raise ValueError("预览已失效，请重新预览")
            _, undo, items = plan
            if not isinstance(selected, list) or not selected or not all(type(i) is int and 0 <= i < len(items) for i in selected):
                raise ValueError("请选择预览中的文件")
            batch = secrets.token_hex(16)
            moved, skipped = 0, []
            with directory(self.desktop) as root, self.journal() as db:
                for i in dict.fromkeys(selected):
                    item = items[i]
                    name, stamp = item["name"], item["stamp"]
                    try:
                        if not undo and identity(root, name) != stamp:
                            skipped.append(name)
                            continue
                        with self.target(root, item["group"], create=not undo) as dest:
                            src, dst = (dest, root) if undo else (root, dest)
                            if identity(src, name) != stamp or occupied(dst, name):
                                skipped.append(name)
                                continue
                            if undo:
                                move_exclusive(src, dst, name)
                                db.execute("DELETE FROM moves WHERE id=?", (item["row"],))
                            else:
                                # Commit recovery information before moving the file.
                                record = db.execute("INSERT INTO moves(batch,name,stamp) VALUES(?,?,?)", (batch,name,stamp))
                                try:
                                    move_exclusive(src, dst, name)
                                except OSError:
                                    db.execute("DELETE FROM moves WHERE id=?", (record.lastrowid,))
                                    raise
                            moved += 1
                    except OSError:
                        skipped.append(name)
            return dict(moved=moved, skipped=skipped, undo=undo)
