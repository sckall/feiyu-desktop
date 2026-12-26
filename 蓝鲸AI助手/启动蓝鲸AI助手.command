#!/bin/zsh
set -eu
cd "$(dirname "$0")"
PORT="${BLUEWHALE_PORT:-18766}"
PY="${BLUEWHALE_PYTHON:-$PWD/../.venv/bin/python}"
[[ -x "$PY" ]] || PY="$(command -v python3)"
if [[ "${1:-}" == "--self-test" ]]; then
  BLUEWHALE_OFFLINE_TEST=1 "$PY" -B -m unittest -v test_assistant.py
  exit
fi
case "${1:-}" in ""|--no-browser) ;; *) echo "用法：$0 [--no-browser|--self-test]"; exit 2;; esac
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
if ! "$PY" -B -c 'import flask,requests' >/dev/null 2>&1; then
  echo "缺少 Python 依赖。请手动运行：$PY -m pip install -r requirements.txt"
  exit 1
fi
URL="http://127.0.0.1:$PORT"
health() {
  curl --silent --max-time 1 "$URL/api/state" | "$PY" -B -c 'import json,sys;sys.exit(0 if json.load(sys.stdin).get("service")=="bluewhale-desktop-assistant" else 1)' 2>/dev/null
}
open_ui() { [[ "${1:-}" == "--no-browser" ]] || open "$URL"; }
if health; then
  open_ui "${1:-}"; exit 0
fi
export PYTHONUNBUFFERED=1
echo "蓝鲸AI助手 · 仅监听本机 $URL"
echo "关闭终端或 Ctrl+C 停止服务；启动不会启用麦克风。"
"$PY" -B server.py --port "$PORT" &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
trap 'exit 130' INT TERM
for i in {1..30}; do
  if health; then
    open_ui "${1:-}"
    wait "$pid"
    exit
  fi
  kill -0 "$pid" 2>/dev/null || { echo "服务启动失败，端口可能被占用。"; exit 1; }
  sleep .3
done
echo "蓝鲸服务没有就绪，请查看上面的错误。"
exit 1
