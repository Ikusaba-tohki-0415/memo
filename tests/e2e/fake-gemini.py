"""A stand-in for Gemini's generateContent, for the Ask e2e: python3 -I tests/e2e/fake-gemini.py DIR

Listens on 127.0.0.1 at a free port and writes the port to DIR/port. Every request is appended to DIR/requests.jsonl
as {"path", "key", "body"}. It answers with a Markdown list, or with a fault from FAULTS that a file in DIR names:
busy-once fails one request, and the server then removes the file; busy-on fails every request until the file is
removed. Runs until killed.
"""

import http.server
import json
import os
import socketserver
import sys

ANSWER = "Three points:\n\n- first point\n- second point\n- third point"

# Each fault is the status and body a real failure of that kind gets from Gemini. None closes the connection with no
# reply, as a dropped network does.
FAULTS = {
    "busy": (503, {"error": {"code": 503, "message": "The model is overloaded.", "status": "UNAVAILABLE"}}),
    "quota": (429, {"error": {"code": 429, "message": "Resource has been exhausted.", "status": "RESOURCE_EXHAUSTED"}}),
    "badkey": (400, {"error": {"code": 400, "message": "API key not valid.", "status": "INVALID_ARGUMENT",
                                    "details": [{"@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": "API_KEY_INVALID"}]}}),
    "blocked": (200, {"candidates": [{"content": {"role": "model", "parts": []}, "finishReason": "SAFETY"}]}),
    "drop": None,
}

directory = sys.argv[1]


class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length)
        try:
            body = json.loads(raw)
        except ValueError:
            body = raw.decode("utf-8", "replace")
        with open(os.path.join(directory, "requests.jsonl"), "a", encoding="utf-8") as log:
            log.write(json.dumps({"path": self.path, "key": self.headers.get("x-goog-api-key"), "body": body}) + "\n")
        for name, fault in FAULTS.items():
            once = os.path.join(directory, name + "-once")
            if os.path.exists(once):
                os.remove(once)
            elif not os.path.exists(os.path.join(directory, name + "-on")):
                continue
            if fault is None:
                self.close_connection = True
            else:
                self.reply(*fault)
            return
        if not self.path.endswith(":generateContent"):
            self.reply(404, {"error": {"code": 404, "message": "not found", "status": "NOT_FOUND"}})
        else:
            self.reply(200, {"candidates": [{"content": {"role": "model", "parts": [{"text": ANSWER}]}, "finishReason": "STOP"}]})

    def reply(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, format, *args):
        pass


# Not HTTPServer: as it starts, it looks up this machine's name, and macOS can answer that with a dialog about finding
# devices on the local network. The server waits for the lookup, and the dialog covers the panel under test.
server = socketserver.TCPServer(("127.0.0.1", 0), Handler)
port_file = os.path.join(directory, "port")
with open(port_file + ".tmp", "w") as out:
    out.write(str(server.server_address[1]))
os.replace(port_file + ".tmp", port_file)
server.serve_forever()
