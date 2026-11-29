#!/usr/bin/env python3
"""Mac-side LocalSend peer for end-to-end checks against a reader.

  python3 localsend/lstest.py discover [IP]       # announce; print the device (at IP) that registers back
  python3 localsend/lstest.py send IP FILE [--chunked]  # send FILE to the reader at IP, like the LocalSend app
  python3 localsend/lstest.py receive [SECONDS]   # act as a LocalSend receiver; save what arrives to /tmp/lstest-in
Plain HTTP, stdlib only. Returns as soon as the expected message arrives.
"""
import http.server, json, os, socket, struct, sys, threading, urllib.request, uuid

PORT, GROUP = 53317, "224.0.0.167"
INFO = {"alias": "lstest", "version": "2.1", "deviceModel": "Mac", "deviceType": "desktop",
        "fingerprint": uuid.uuid4().hex, "port": PORT, "protocol": "http", "download": False}
got = {"register": threading.Event(), "upload": threading.Event()}
seen = {}


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, obj=None):
        body = json.dumps(obj).encode() if obj is not None else b""
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        path = self.path.split("?")[0]
        if path.endswith("/register"):
            peer = json.loads(self.rfile.read(n))
            peer["ip"] = self.client_address[0]
            self.reply(200, INFO)
            if peer["ip"] == seen.get("want", peer["ip"]):
                seen["peer"] = peer
                got["register"].set()
        elif path.endswith("/prepare-upload"):
            seen["offer"] = json.loads(self.rfile.read(n))
            self.reply(200, {"sessionId": "s1", "files": {k: "tok" for k in seen["offer"]["files"]}})
        elif path.endswith("/upload"):
            os.makedirs("/tmp/lstest-in", exist_ok=True)
            name = next(iter(seen["offer"]["files"].values()))["fileName"]
            with open("/tmp/lstest-in/" + name, "wb") as f:
                f.write(self.rfile.read(n))
            seen["file"] = name
            self.reply(200)
            got["upload"].set()
        else:
            self.reply(404)


def serve():
    srv = http.server.ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


def announce():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, struct.pack("b", 1))
    s.sendto(json.dumps(dict(INFO, announce=True)).encode(), (GROUP, PORT))
    s.close()


def post(url, body, ctype="application/json"):
    req = urllib.request.Request(url, data=body, method="POST", headers={"Content-Type": ctype})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, b""


def main():
    cmd = sys.argv[1]
    if cmd == "discover":
        if len(sys.argv) > 2:
            seen["want"] = sys.argv[2]
        serve()
        announce()
        ok = got["register"].wait(5)
        print(json.dumps(seen["peer"]) if ok else "no reader registered")
        sys.exit(0 if ok else 1)
    if cmd == "send":
        ip, path = sys.argv[2], sys.argv[3]
        data = open(path, "rb").read()
        base = f"http://{ip}:{PORT}/api/localsend/v2"
        offer = {"info": INFO, "files": {"f1": {"id": "f1", "fileName": os.path.basename(path), "size": len(data),
                                                 "fileType": "application/epub+zip"}}}
        code, body = post(base + "/prepare-upload", json.dumps(offer).encode())
        print("prepare", code)
        if code != 200:
            sys.exit(1)
        r = json.loads(body)
        # --chunked streams the body without Content-Length, as the LocalSend app does.
        body = (data[i:i + 65536] for i in range(0, len(data), 65536)) if "--chunked" in sys.argv else data
        code, _ = post(f"{base}/upload?sessionId={r['sessionId']}&fileId=f1&token={r['files']['f1']}", body,
                       "application/octet-stream")
        print("upload", code)
        sys.exit(0 if code == 200 else 1)
    if cmd == "receive":
        serve()
        announce()
        ok = got["upload"].wait(float(sys.argv[2]) if len(sys.argv) > 2 else 60)
        print("received", seen.get("file") if ok else "nothing")
        sys.exit(0 if ok else 1)


main()
