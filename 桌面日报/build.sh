#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in ""|--check|--dev) ;; *) echo "使用 build.sh [--check|--dev]"; exit 2;; esac
if [[ ! -x .venv/bin/python ]]; then
    echo "请先按 README 创建 .venv 并安装依赖。"
    exit 1
fi
.venv/bin/python -B -c 'import flask, requests'
app="$PWD/DesktopDaily/桌面日报.app"
mkdir -p "$app/Contents/MacOS" 桌面日报/build
swiftc -swift-version 5 -O 桌面日报/{main,Paper,Zones,Snap,Todos,DesktopWindow}.swift -o 桌面日报/build/桌面日报
cp 桌面日报/Info.plist "$app/Contents/Info.plist"
cp 桌面日报/build/桌面日报 "$app/Contents/MacOS/.next"
mv "$app/Contents/MacOS/.next" "$app/Contents/MacOS/桌面日报"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
.venv/bin/python -B - <<'PY'
from pathlib import Path
from datetime import date
for name in ('config.json','daily.md'):
    dest=Path('DesktopDaily')/name
    text=dest.with_name(dest.stem+'.example'+dest.suffix).read_text(encoding='utf8')
    try:
        with dest.open('x',encoding='utf8') as f:
            f.write(text.replace('{{DATE}}',date.today().isoformat()))
    except FileExistsError:
        pass
PY
if [[ "${1:-}" == --check ]]; then
    ./蓝鲸AI助手/启动蓝鲸AI助手.command --self-test
    .venv/bin/python -B -m unittest discover -s 桌面日报 -p test_news.py -v
    "$app/Contents/MacOS/桌面日报" --check-desktop --check-live
elif [[ "${1:-}" == --dev ]]; then
    open "$app" --args --dev
fi
