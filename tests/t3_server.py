"""The two WebSocket commands used by the editor, on a private loopback port."""
import base64, hashlib, http.server, json, os, threading
from pathlib import Path


class Settle(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass

    def do_GET(self):
        assert self.path == "/ws?orchestrationProtocol=2"
        assert self.headers["Authorization"] == "Bearer fixture"
        key = self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        self.protocol_version = "HTTP/1.1"
        self.send_response_only(101)
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", base64.b64encode(hashlib.sha1(key.encode()).digest()).decode())
        self.end_headers()
        # One short, masked text frame.
        opcode, size = self.rfile.read(2)
        assert opcode == 129 and size & 128
        size &= 127
        if size == 126: size = int.from_bytes(self.rfile.read(2), "big")
        mask = self.rfile.read(4)
        rpc = json.loads(bytes(c ^ mask[i % 4] for i, c in enumerate(self.rfile.read(size))))
        kinds = {"thread.settle": self.server.calls, "thread.stop": self.server.stops}
        assert rpc["tag"] == "orchestration.dispatchCommand" and rpc["payload"]["commandId"]
        kinds[rpc["payload"]["type"]].append(rpc["payload"]["threadId"])
        result = "Failure" if self.server.fail else "Success"
        reply = json.dumps(dict(requestId=rpc["id"], exit=dict(_tag=result))).encode()
        self.wfile.write(bytes([129, len(reply)]) + reply)
        self.close_connection = True


def start(editor):
    server = http.server.HTTPServer(("127.0.0.1", 0), Settle)
    server.calls, server.stops, server.fail = [], [], False
    home = Path(editor.dir) / "t3"
    (home / "userdata").mkdir(parents=True)
    (home / "userdata/server-runtime.json").write_text(json.dumps(dict(pid=os.getpid(), origin="http://127.0.0.1:%d" % server.server_port)))
    editor.env = dict(editor.env, T3CODE_HOME=str(home))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server
