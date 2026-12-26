#!/bin/zsh
set -eu
cd "$(dirname "$0")"
if [[ ! -x DesktopDaily/桌面日报.app/Contents/MacOS/桌面日报 ]]; then
    ./桌面日报/build.sh
fi
exec /usr/bin/open "$PWD/DesktopDaily/桌面日报.app" --args --dev
