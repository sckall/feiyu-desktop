"""Private loopback listener owned by the menu app. EOF means the parent exited."""
import sys
from werkzeug.serving import make_server
from threading import Thread
from server import APP, AGENT_MANAGER

if __name__ == "__main__":
    with make_server("127.0.0.1", 0, APP, threaded=True) as http:
        Thread(target=http.serve_forever, daemon=True).start()
        print(http.server_port, flush=True)
        sys.stdin.buffer.read()
        http.shutdown()
        for job in AGENT_MANAGER.list():
            if job["status"] in {"queued", "running", "cancelling", "pending"}:
                AGENT_MANAGER.cancel(job["id"])
