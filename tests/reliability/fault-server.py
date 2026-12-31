"""A stand-in for Gemini that breaks on purpose: python3 -I fault-server.py MODE SEED DIR PORTFILE LOG

Plays each case's plan (plan.py) on 127.0.0.1 and ::1 over TLS with the certificates in DIR, or over plain HTTP with
RELIABILITY_SCHEME=http. Handshake faults act on the raw socket after the ClientHello, whose server name says whose handshake it is.
LOG gets a line per request or broken handshake: case, attempt, step, whether the key and path are right, a digest of the
turns asked, and the milliseconds at which it came and at which the line was written, just before the fault or reply.
"""

import asyncio
import hashlib
import json
import os
import re
import signal
import socket
import ssl
import struct
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import plan as plans

MODE, SEED, CERTS, PORT_FILE, LOG = sys.argv[1:6]
PLAIN = plans.HTTP
FIXTURES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "fixtures", "gemini")


def fixture(name):
    with open(os.path.join(FIXTURES, name), "rb") as file:
        return file.read()


def quota(quota_id, delay, headers=""):
    body = json.loads(fixture("rate-limited-429.json"))
    for detail in body["error"]["details"]:
        for violation in detail.get("violations", []):
            violation["quotaId"] = quota_id
        if "retryDelay" in detail:
            detail["retryDelay"] = delay
    return 429, json.dumps(body).encode(), headers


def error(code, status, message, details=(), headers=""):
    return code, json.dumps({"error": {"code": code, "message": message, "status": status, "details": details}}).encode(), headers


def retry_after(step):
    return f"Retry-After: {plans.NAMED_WAIT[step]}\r\n"


REPLIES = {
    "http-401": error(401, "UNAUTHENTICATED", "Request had invalid authentication credentials."),
    "http-402": error(402, "FAILED_PRECONDITION", "Prepay credits are depleted."),
    "http-403": error(403, "PERMISSION_DENIED", "Your API key was reported as leaked."),
    "http-404": error(404, "NOT_FOUND", "models/x is not found"),
    "bad-request": error(400, "INVALID_ARGUMENT", "Invalid JSON payload"),
    "billing-400": error(400, "FAILED_PRECONDITION", "Please enable billing on project"),
    "http-408": error(408, "UNAVAILABLE", "Request timeout"),
    "http-500": error(500, "INTERNAL", "An internal error has occurred."),
    "http-502": (502, b"<html><title>Error 502 (Server Error)</title></html>", ""),
    "http-503": (503, fixture("busy-503.json"), ""),
    "busy-header": (503, fixture("busy-503.json"), retry_after("busy-header")),
    "busy-long": (503, fixture("busy-503.json"), retry_after("busy-long")),
    "busy-info": error(503, "UNAVAILABLE", "The model is overloaded.", [
        {"@type": "type.googleapis.com/google.rpc.RetryInfo", "retryDelay": f"{plans.NAMED_WAIT['busy-info']}s"}]),
    "http-504": error(504, "DEADLINE_EXCEEDED", "Deadline expired before operation could complete."),
    "bad-key": (400, fixture("bad-key-400.json"), ""),
    "quota-minute": quota("GenerateRequestsPerMinutePerProjectPerModel-FreeTier", f"{plans.NAMED_WAIT['quota-minute']}s"),
    "quota-day": (429, fixture("rate-limited-429.json"), ""),
    "quota-day-header": quota("GenerateRequestsPerDayPerProjectPerModel-FreeTier", "34s", retry_after("quota-day-header")),
    "quota-day-short-delay": quota("GenerateRequestsPerDayPerProjectPerModel-FreeTier", "34s"),
    "quota-long-delay": quota("GenerateRequestsPerMinutePerProjectPerModel-FreeTier", "600s"),
    "quota-bare": error(429, "RESOURCE_EXHAUSTED", "Resource has been exhausted (e.g. check quota)."),
    "quota-header": error(429, "RESOURCE_EXHAUSTED", "Resource has been exhausted.", headers=retry_after("quota-header")),
    "blocked-answer": (200, fixture("blocked-safety-constructed.json"), ""),
    "blocked-prompt": (200, fixture("prompt-blocked-constructed.json"), ""),
    "unreadable": (200, b"<html>not json</html>", ""),
}
CASE = re.compile(r"case (\d+):")
OWN_HOST = re.compile(rb"c(\d+)\.memo\.localhost")

seen = {}
log = open(LOG, "w", buffering=1 << 16)


def take(case):
    """The case's next step and how many requests it has now made."""
    attempt = seen[case] = seen.get(case, 0) + 1
    steps = plans.plan(MODE, SEED, case)
    return steps[min(attempt, len(steps)) - 1], attempt


def now():
    return int(time.time() * 1000)


def note(case, attempt, step, came, valid="-", digest="-"):
    log.write(f"{case}\t{attempt}\t{step}\t{valid}\t{digest}\t{came}\t{now()}\n")


def context(name):
    made = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    made.load_cert_chain(os.path.join(CERTS, name + ".pem"), os.path.join(CERTS, name + ".key"))
    return made


CONTEXTS = {} if PLAIN else {name: context(name) for name in ["good", "cert-untrusted", "cert-expired", "cert-wrong-host"]}


def reset(sock):
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))


async def serve(reader, writer):
    raw = writer.get_extra_info("socket")
    try:
        while True:
            head = await reader.readuntil(b"\r\n\r\n")
            lines = head.decode("latin-1").split("\r\n")
            headers = {k.lower(): v.strip() for k, _, v in (line.partition(":") for line in lines[1:] if line)}
            if headers.get("expect", "").lower() == "100-continue":
                writer.write(b"HTTP/1.1 100 Continue\r\n\r\n")
            body = await reader.readexactly(int(headers.get("content-length", 0)))
            turns = [(turn["role"], [part["text"] for part in turn["parts"]]) for turn in json.loads(body)["contents"]]
            named = CASE.findall(turns[-1][1][0])
            if len(named) != 1:
                log.write(f"unplanned\t{turns[-1][1][0]!r}\n")
                return
            case = int(named[0])
            step, attempt = take(case)
            came = now()
            valid = headers.get("x-goog-api-key") == "reliability-key" and lines[0].startswith("POST /v1beta/models/") and ":generateContent " in lines[0]
            asked = "valid" if valid else "invalid", hashlib.sha256(json.dumps(turns).encode()).hexdigest()[:16]
            if step != "late-answer":
                note(case, attempt, step, came, *asked)
            if step == "stall":
                await asyncio.sleep(100)
                return
            if step == "late-answer":
                await asyncio.sleep(2)
                note(case, attempt, step, came, *asked)
            if step in ("reset", "close"):
                # Not close(), which would send a TLS goodbye and wait for the other side's. A dropped network does neither.
                if step == "reset":
                    reset(raw)
                writer.transport.abort()
                return
            if step in ("answer", "cut-body", "late-answer"):
                text = plans.answer(SEED, case, attempt)
                status, headers = 200, ""
                payload = json.dumps({"candidates": [{"content": {"role": "model", "parts": [
                    {"text": text}]}, "finishReason": "STOP"}]}).encode()
            else:
                status, payload, headers = REPLIES[step]
            keep = "close" if PLAIN or plans.own_host(case) else "keep-alive"
            writer.write(f"HTTP/1.1 {status} X\r\nContent-Type: application/json\r\nConnection: {keep}\r\n{headers}Content-Length: {len(payload)}\r\n\r\n".encode()
                         + (payload[: len(payload) // 2] if step == "cut-body" else payload))
            await writer.drain()
            if step == "cut-body":
                writer.transport.abort()
            if step == "cut-body" or keep == "close":
                return
    except (asyncio.IncompleteReadError, ConnectionError, ssl.SSLError, OSError):
        pass
    finally:
        writer.close()


def readable(loop, sock):
    ready = loop.create_future()
    loop.add_reader(sock, lambda: ready.done() or ready.set_result(None))
    ready.add_done_callback(lambda _: loop.remove_reader(sock))
    return ready


async def accepted(loop, sock):
    sock.setblocking(False)
    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    name = "good"
    try:
        if not PLAIN:
            await asyncio.wait_for(readable(loop, sock), 20)
            hello = sock.recv(8192, socket.MSG_PEEK)
            if not hello:
                return sock.close()
            own = OWN_HOST.search(hello)
            if own or MODE.startswith("only-"):
                case = int(own[1]) if own else 0
                steps = plans.plan(MODE, SEED, case)
                step = steps[min(seen.get(case, 0), len(steps) - 1)]
                if step.startswith("cert-"):
                    name = step
                    note(case, take(case)[1], step, now())
                elif step.startswith("tls-"):
                    note(case, take(case)[1], step, now())
                    sock.recv(8192)
                    if step == "tls-reset":
                        reset(sock)
                    elif step == "tls-alert":
                        sock.send(b"\x15\x03\x03\x00\x02\x02\x50")  # fatal internal_error
                    elif step == "tls-garbage":
                        sock.send(b"HTTP/1.1 400 Bad Request\r\n\r\n")
                    return sock.close()
        reader = asyncio.StreamReader(limit=1 << 20)
        protocol = asyncio.StreamReaderProtocol(reader, serve)
        await loop.connect_accepted_socket(lambda: protocol, sock, ssl=None if PLAIN else CONTEXTS[name])
    except (asyncio.TimeoutError, ConnectionError, ssl.SSLError, OSError):
        sock.close()


async def listen(loop, sock, tasks):
    while True:
        client, _ = await loop.sock_accept(sock)
        task = loop.create_task(accepted(loop, client))
        tasks.add(task)
        task.add_done_callback(tasks.discard)


async def main():
    loop = asyncio.get_running_loop()
    loop.set_exception_handler(lambda *_: None)
    v4 = socket.create_server(("127.0.0.1", 0), backlog=4096)
    port = v4.getsockname()[1]
    v6 = socket.create_server(("::1", port), family=socket.AF_INET6, backlog=4096)
    for sock in (v4, v6):
        sock.setblocking(False)
    with open(PORT_FILE + ".tmp", "w") as out:
        out.write(str(port))
    os.replace(PORT_FILE + ".tmp", PORT_FILE)
    stop = asyncio.Event()
    loop.add_signal_handler(signal.SIGTERM, stop.set)
    tasks = set()
    listeners = [loop.create_task(listen(loop, sock, tasks)) for sock in (v4, v6)]
    await stop.wait()
    for listener in listeners:
        listener.cancel()
    log.close()


asyncio.run(main())
