"""Checks a reliability run: python3 -I judge.py MODE SEED FIRST COUNT DIR

Reads what the panel showed (DIR/shown-*.tsv, from the driver) and what reached the server (DIR/requests-*.tsv), and
works out from the plan alone what both must be: a passing failure is asked again after 1, 2, 4 and 8 s, at most five
requests, none of them later than 62 s after the first, and anything else is shown at once.
Prints a tally and exits 1 if any case differs.
"""

import collections
import glob
import hashlib
import json
import os
import re
import subprocess
import sys
import typing

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import plan as plans

MODE, SEED, FIRST, COUNT, DIR = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
# The modes that give up on every even case for the odd one after it.
PAIRS = ("cancel", "handoff", "interrupted", "entered")
PAUSES = [1.0, 2.0, 4.0, 8.0]
MEMO_TIMEOUT_MS = 30_000
LAST_REQUEST_MS = 62_000
# The clocks run in different processes, and MEMO starts its timeout a little before the server has the whole request.
# LATE_MS is what a busy machine may add to a case.
SLACK_MS, TIMEOUT_SLACK_MS, LATE_MS = 20, 1_000, 5_000
UNREADABLE = 'network("HTTP 200: unreadable reply")'

# What the panel must show when a plan ends in this step. "network", also the default, is the system's own error.
SHOWN = {
    "bad-key": "badKey", "http-401": "badKey", "http-403": "badKey",
    "http-402": 'network("HTTP 402: Prepay credits are depleted.")', "http-404": 'network("HTTP 404: models/x is not found")',
    "bad-request": 'network("HTTP 400: Invalid JSON payload")', "billing-400": 'network("HTTP 400: Please enable billing on project")',
    "quota-day": "rateLimited", "quota-day-short-delay": "rateLimited", "quota-long-delay": "rateLimited", "quota-bare": "rateLimited",
    "quota-day-header": "rateLimited", "busy-long": "busy",
    "quota-minute": "rateLimited", "http-503": "busy", "http-500": "busy",
    "blocked-answer": 'blocked("SAFETY")', "blocked-prompt": 'blocked("PROHIBITED_CONTENT")', "unreadable": UNREADABLE,
    "stall": "network",
}


class Request(typing.NamedTuple):
    attempt: str
    step: str
    valid: str
    turns: str
    came: int
    written: int


def turns_asked(case):
    """The digest of the turns the request for `case` must carry: the earlier questions and answers, then this one."""
    if MODE in PAIRS:
        return hashlib.sha256(json.dumps([("user", [plans.question(case)])]).encode()).hexdigest()[:16]
    first = case if MODE != "recover" else case - (case - FIRST) % plans.TURNS
    turns = []
    for number in range(first, case + 1):
        text = plans.question(number)
        selection = plans.quote(first)
        if number == first and selection:
            text = f"<selection>\n{selection}\n</selection>\n\n{text}"
        turns.append(("user", [text]))
        if number < case:
            turns.append(("model", [plans.answer(SEED, number, len(plans.plan(MODE, SEED, number)))]))
    return hashlib.sha256(json.dumps(turns).encode()).hexdigest()[:16]


def pauses(steps):
    """The seconds between each request and the next: MEMO's own pause, or the reply's wait when that is longer."""
    return [max(pause, plans.NAMED_WAIT.get(step, 0)) for pause, step in zip(PAUSES, steps[:-1])]


def out_of_turn(got):
    """What is wrong with when a case's requests came: each only once the one before is over and its pause has passed."""
    found = []
    waits = pauses([request.step for request in got])
    if len(got) > len(PAUSES) + 1:
        return [f"too many requests ({len(got)})"]
    for number, (before, after) in enumerate(zip(got, got[1:])):
        over = before.came + MEMO_TIMEOUT_MS - TIMEOUT_SLACK_MS if before.step == "stall" else before.written
        gap = after.came - over
        if gap < waits[number] * 1000 - SLACK_MS:
            found.append(f"request {number + 2} came {gap} ms after request {number + 1} was over, before its pause of {waits[number]} s")
    return found


def misasked(case, got):
    """What is wrong with what a case's requests carried."""
    digest = turns_asked(case)
    return [f"{request.step} got a request with the wrong key, path or turns" for request in got
            if not request.step.startswith(("tls-", "cert-")) and (request.valid, request.turns) != ("valid", digest)]


def tls_attempts(sockets, problems):
    """One URLSession call can make two handshakes. Count calls in the app and verify sockets against their end times."""
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "scripts", "memo-events.py")
    result = subprocess.run(
        [sys.executable, "-I", script, "sql", "SELECT ts, outcome, error_code FROM events WHERE event='memo.ask.request' ORDER BY seq",
         "--dir", os.path.join(DIR, "events")], capture_output=True)
    if result.returncode:
        problems.append("cannot read the app's request events")
        return []
    calls = json.loads(result.stdout)["rows"]
    matched, index = [], 0
    for call in calls:
        end = round(call["ts"] * 1000)
        if call["outcome"] != "failed" or call["error_code"] is None:
            problems.append("expected a transport failure")
        start = index
        while index < len(sockets) and sockets[index].came <= end + SLACK_MS:
            index += 1
        if index == start:
            problems.append("an app request made no handshake")
            continue
        group = sockets[start:index]
        if any(socket.step != MODE[5:] for socket in group):
            problems.append("a different TLS fault was played")
        matched.append(group[0]._replace(written=end))
    if index != len(sockets):
        problems.append("handshake after the last request")
    return matched


handshake_count = 0
requests = collections.defaultdict(list)
wrong = []
for path in sorted(glob.glob(os.path.join(DIR, "requests-*.tsv"))):
    for line in open(path):
        fields = line.rstrip("\n").split("\t")
        if fields[0] == "unplanned" or len(fields) != 7:
            wrong.append(f"a request no case made: {line.strip()}")
        else:
            case, *seen, came, written = fields
            requests[int(case)].append(Request(*seen, int(came), int(written)))

tally, faults, sent = collections.Counter(), collections.Counter(), collections.Counter()
after = collections.Counter()
slowest, latest, latest_over, judged, given_up = 0, 0, 0, set(), {}
for path in sorted(glob.glob(os.path.join(DIR, "shown-*.tsv"))):
    for line in open(path):
        case, ms, messages, outcome, detail = line.rstrip("\n").split("\t")
        case, ms, messages = int(case), int(ms), int(messages)
        if outcome.startswith("never "):
            wrong.append(f"case {case} was {outcome}")
            continue
        if outcome == "given up":
            if case in given_up:
                wrong.append(f"case {case} was given up on twice")
            given_up[case] = (messages, *detail.split(" "))
            continue
        steps = plans.plan(MODE, SEED, case)
        problems = []
        if MODE in PAIRS and case % 2 == 0:
            problems.append("showed something after it was given up on")
        if case in judged:
            problems.append("shown twice")
        judged.add(case)
        if steps[-1] == "answer":
            want, turn = ("answer", plans.answer(SEED, case, len(steps))), (case - FIRST) % plans.TURNS if MODE == "recover" else 0
            count = 2 * turn + 2
            if (outcome, detail) != want:
                problems.append(f"shows {outcome} {detail!r}, not {want[1]!r}")
        else:
            count = 1
            want = SHOWN.get(steps[-1], "network")
            if outcome != "failed" or not (detail.startswith("network(") and "HTTP" not in detail if want == "network" else detail == want):
                problems.append(f"shows {outcome} {detail!r}, not {want}")
        if messages != count:
            problems.append(f"{messages} messages in the conversation, not {count}")
        got = requests.pop(case, [])
        if MODE.startswith("only-"):
            handshake_count = len(got)
            got = tls_attempts(got, problems)
        if [request.step for request in got] != steps:
            problems.append(f"requests {[request.step for request in got]}, planned {steps}")
        problems += out_of_turn(got)
        if got:
            last = got[-1].came - got[0].came
            latest = max(latest, last)
            if last > LAST_REQUEST_MS + LATE_MS:
                problems.append("sent a request over a minute after the first")
        problems += misasked(case, got)
        if ms < sum(pauses(steps)) * 1000 - 5:
            problems.append(f"took {ms} ms, less than its pauses")
        allowed = sum(pauses(steps)) * 1000 + steps.count("stall") * MEMO_TIMEOUT_MS + LATE_MS
        latest_over = max(latest_over, ms - allowed + LATE_MS)
        if ms > allowed:
            problems.append(f"took {ms} ms, not {allowed:.0f} at most")
        slowest = max(slowest, ms)
        faults.update(steps[:-1] if steps[-1] == "answer" else steps)
        sent[len(got)] += 1
        after[len(steps) - 1 if steps[-1] == "answer" else "never"] += 1
        kind = "answered" if outcome == "answer" else "failed: " + re.sub(r"\bc\d+\.memo\.localhost(:\d+)?|(?<=with )\d+", "N", detail)
        tally[kind] += 1
        if problems:
            wrong.append(f"case {case} {steps}: " + "; ".join(problems))

def span(handoff):
    """When a handoff to URLSession began and ended, in ns after startOver returned. An end nobody saw is infinite."""
    return tuple(float(end or "inf") for end in handoff.rstrip("!").split("/"))


handoffs = collections.Counter()
if MODE in PAIRS:
    # Each request's handoff to URLSession against the startOver that gives its question up, by the driver's own clock.
    # None may come once startOver has begun: both belong to the main actor. When the server had the request is another
    # matter: one handed over in time may still arrive later.
    #
    # In "entered" every retry waits in GeminiClient until startOver has returned, so none may be handed over at all, and
    # in "interrupted" every retry is on its way when startOver is called. The driver fails a case it did not hold.
    lags = []
    for case in range(FIRST, FIRST + COUNT, 2):
        got, steps = requests.pop(case, []), plans.plan(MODE, SEED, case)
        judged.add(case)
        tally["given up on"] += 1
        sent[len(got)] += 1
        wrong.extend(f"case {case} {steps[0]}: {problem}" for problem in out_of_turn(got) + misasked(case, got))
        if [request.step for request in got] != steps[: len(got)]:
            wrong.append(f"case {case}: requests {[request.step for request in got]}, planned {steps}")
        if case not in given_up:
            wrong.append(f"case {case} was never given up on")
            continue
        messages, began, handed, wall = given_up[case]
        if messages != 2:
            wrong.append(f"case {case}: {messages} messages in the new conversation, not 2")
        began = int(began)
        first, *retries = handed.split(",")
        if not first or not got or span(first)[0] >= began:
            wrong.append(f"case {case}: its first request was not timed, came after startOver or did not reach the server")
            continue
        if len(got) > len(retries) + 1:
            wrong.append(f"case {case}: the server had {len(got)} requests, though {len(retries) + 1} were handed over")
        if MODE == "cancel" and len(retries) + 1 not in plans.requests_before_cancel(case):
            wrong.append(f"case {case} {steps[0]}: {len(retries) + 1} requests, not {plans.requests_before_cancel(case)}, before it was given up on")
        if MODE == "interrupted" and len(retries) != 1:
            wrong.append(f"case {case}: {len(retries)} retries were handed over, though one was held on its way")
        if MODE == "entered" and retries:
            wrong.append(f"case {case}: a retry held until startOver had returned was handed to URLSession")
        for retry in retries:
            start, end = span(retry)
            when = "after startOver returned" if start > 0 else "while startOver ran" if end >= began else "before startOver"
            handoffs[when] += 1
            if retry.endswith("!"):
                handoffs["of them with the task already cancelled"] += 1
            if end >= began:
                wrong.append(f"case {case}: a retry was handed to URLSession {when}, {start - began:.0f} to {end - began:.0f} ns after it began")
        if not retries:
            handoffs["never"] += 1
        lags += [request.came - int(wall) for request in got[1:]]
    handoffs["retries that reached the server"] = len(lags)
    handoffs["retries that reached it after startOver returned"] = sum(lag > 0 for lag in lags)
    handoffs["the latest of them, ms after"] = max(lags, default=0)
if judged - set(range(FIRST, FIRST + COUNT)):
    wrong.append("cases ran that were not asked for")
missing = COUNT - len(judged & set(range(FIRST, FIRST + COUNT)))
if missing:
    wrong.append(f"{missing} cases never finished")
if requests:
    wrong.append(f"{len(requests)} cases sent requests and showed nothing")
report = {
    "mode": MODE, "seed": SEED, "cases": len(judged), "as_expected": len(judged) - len({w.split()[1].rstrip(":") for w in wrong if w.startswith("case ")}),
    "problems": len(wrong), "shown": dict(tally.most_common()), "planned_faults_played": dict(faults.most_common()),
    "faults_before_the_answer": {str(k): v for k, v in sorted(after.items(), key=str)},
    "requests_per_case": {str(k): v for k, v in sorted(sent.items())}, "requests": sum(k * v for k, v in sent.items()),
    "slowest_ms": slowest, "latest_request_after_the_first_ms": latest,
    "slowest_beyond_its_waits_ms": round(latest_over),
    "retries_handed_to_urlsession": dict(handoffs),
}
if MODE.startswith("only-"):
    report["handshakes"] = handshake_count
print(json.dumps(report, ensure_ascii=False, indent=2))
for line in wrong[:20]:
    print("WRONG", line)
print("PASS" if not wrong else f"FAIL: {len(wrong)} problems")
sys.exit(1 if wrong else 0)
