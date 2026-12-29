"""Synchronize local release metadata. No network access or app installation."""
import hashlib
import plistlib
import re
import shutil
import sys
import tempfile
import zipfile
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[1]
# Keep standalone checkouts self-contained.
LOCAL = PROJECT.parent.name == "01_源码" and (PROJECT.parent.parent / "02_发布版本").is_dir()
ROOT = PROJECT.parent.parent if LOCAL else PROJECT / "dist"
CURRENT = ROOT / "02_发布版本/当前版本"
HISTORY = CURRENT.parent / "历史版本"
CHECKSUM = "SHA256校验值.txt"
INFO = "余刻.app/Contents/Info.plist"
BUNDLE = "com.bsstxbel.api-quota-dashboard.v3"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def version(data):
    info = plistlib.loads(data)
    require(info["CFBundleIdentifier"] == BUNDLE, "Unexpected app identifier")
    v, b = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    require(re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", v) and re.fullmatch("[0-9]+", b), "Invalid version")
    return v, b


def package(path):
    with zipfile.ZipFile(path) as z:
        # Older ditto archives store UTF-8 names without the encoding flag.
        names = (INFO, "API额度看板.app/Contents/Info.plist")
        accepted = set(names) | {n.encode().decode("cp437") for n in names}
        paths = [name for name in z.namelist() if name in accepted]
        require(z.testzip() is None and len(paths) == 1, "Invalid ZIP")
        return version(z.read(paths[0]))


def label(pair):
    return f"{pair[0]}（Build {pair[1]}）" if pair else "暂无"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def replace(text, pattern, value, expected=1):
    result, count = re.subn(pattern, lambda _: value, text, flags=re.M)
    require(count == expected, f"Unexpected metadata layout: {pattern}")
    return result


def metadata(source, shipped):
    v, b = source
    project = PROJECT / "APIQuotaDashboard.xcodeproj/project.pbxproj"
    content = replace(project.read_text(), r"CURRENT_PROJECT_VERSION = [0-9]+;", f"CURRENT_PROJECT_VERSION = {b};", 2)
    content = replace(content, r"MARKETING_VERSION = [0-9.]+;", f"MARKETING_VERSION = {v};", 2)
    files = {project: content}
    for name, tag in [("README.md", label(source)), ("README_EN.md", f"{v} (Build {b})")]:
        p = PROJECT / name
        files[p] = replace(p.read_text(),
                           r"(?<=源码版本 )\*\*[^*]+\*\*" if name == "README.md" else
                           r"(?<=Source version )\*\*[^*]+\*\*", f"**{tag}**")
    root = ROOT / "README.md"
    if root.exists():
        installed = Path("/Applications") / INFO
        local = version(installed.read_bytes()) if installed.exists() else None
        table = root.read_text()
        for name, pair in [("开发源码", source), ("已安装应用", local), ("本地分发包", shipped)]:
            table = replace(table, rf"^\| {name} \| [^|]+\|", f"| {name} | {label(pair)} |")
        files[root] = table
    return files


def write(path, data):
    if path.exists() and path.read_bytes() == data:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        tmp.write(data)
    pending = Path(tmp.name)
    try:
        pending.chmod(path.stat().st_mode & 0o777 if path.exists() else 0o644)
        pending.replace(path)
    finally:
        pending.unlink(missing_ok=True)


def notes(name, source):
    return f"""# 余刻 {label(source)}

适用于 macOS 13.0 及以上版本，支持 Apple 芯片和 Intel。安装包采用临时签名，未经 Apple 公证。

1. 在本目录运行 `shasum -a 256 -c {CHECKSUM}`，确认校验通过。
2. 退出正在运行的余刻或旧版 API额度看板，解压 `{name}`。
3. 将 `余刻.app` 拖入“应用程序”文件夹，启动后从菜单栏进入设置。
4. 更新时保留原配置。首次查询若出现钥匙串授权提示，请核对应用名称与请求的凭据。

应用标识为 `{BUNDLE}`。若需回退，请先退出应用，再恢复旧版备份。
"""


def run(mode, candidate=None):
    source = version((PROJECT / "Info.plist").read_bytes())
    archives = list(CURRENT.glob("*.zip"))
    require(len(archives) <= 1, "Multiple current ZIPs, check release directory")
    old = archives[0] if archives else None
    shipped = package(old) if old else None
    updates = metadata(source, source if candidate else shipped)
    checksum = ROOT / "04_文档" / CHECKSUM
    archive = candidate or old
    if mode != "--sync":
        require(archive and package(archive) == source, "Package version does not match Info.plist")
        name = f"APIQuotaDashboard-v{source[0]}-build{source[1]}.zip"
        require(archive.name == name, "Unexpected archive name")
        sha = f"{digest(archive)}  {name}\n"
        updates.update({CURRENT / CHECKSUM: sha, checksum: sha, CURRENT / "使用说明.md": notes(name, source)})
    if mode == "--check":
        for path, value in updates.items():
            require(path.read_text() == value, f"Out of sync: {path}")
        return
    before = {p: p.read_bytes() if p.exists() else None for p in updates}
    if candidate:
        CURRENT.mkdir(parents=True, exist_ok=True)
        if old:
            old_hash = digest(old)
            require((CURRENT / CHECKSUM).read_text().strip() == f"{old_hash}  {old.name}", "Previous checksum mismatch")
            HISTORY.mkdir(parents=True, exist_ok=True)
            folder = Path(tempfile.mkdtemp(prefix=f"v{shipped[0]}-build{shipped[1]}-", dir=HISTORY))
            for item in [old, CURRENT / CHECKSUM, CURRENT / "使用说明.md"]:
                shutil.copy2(item, folder / item.name)
                require(digest(item) == digest(folder / item.name), "Archive copy failed")
    try:
        if candidate:
            target = CURRENT / candidate.name
            write(target, candidate.read_bytes())
            require(digest(target) == digest(candidate) and package(target) == source, "ZIP copy failed")
        for path, value in updates.items():
            write(path, value.encode())
            require(path.read_text() == value, f"Write failed: {path}")
        if candidate and old and old != target:
            old.unlink()
    except BaseException:
        if candidate:
            if old:
                write(old, (folder / old.name).read_bytes())
            if target != old:
                target.unlink(missing_ok=True)
        for path, data in before.items():
            if data is None:
                path.unlink(missing_ok=True)
            else:
                write(path, data)
        raise
    if candidate:
        print(target, sha)


if __name__ == "__main__":
    if len(sys.argv) == 2 and sys.argv[1] in ("--sync", "--check"):
        run(sys.argv[1])
    elif len(sys.argv) == 3 and sys.argv[1] == "--publish":
        run("--publish", Path(sys.argv[2]))
    else:
        sys.exit("Expected --sync, --check or --publish <ZIP>")
