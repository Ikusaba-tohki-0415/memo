"""The faults each case meets, worked out from the mode, the seed, the case and RELIABILITY_SCHEME alone, so the server
that plays them and the judge that checks them agree without telling each other anything.

A plan is the list of what the server does to the case's first, second, ... request. The last step repeats if more
requests come than were planned, which the judge then reports.
"""

import hashlib
import os
import random

# Every third question is asked on a host name of its own (cN.memo.localhost), so a fault in the TLS handshake, before
# any request is readable, still belongs to one case. The rest share api.memo.localhost and its kept-alive connections.
# driver.swift keeps to the same rule, and gives every question of a "stall" run its own.
OWN_HOST_EVERY = 3
# Over plain HTTP there are no handshakes and no host names, and the server closes every connection after its reply.
HTTP = os.environ.get("RELIABILITY_SCHEME") == "http"
TURNS = 4

HTTP_FAULTS = ["http-408", "http-500", "http-502", "http-503", "http-504", "quota-minute", "cut-body", "busy-header", "busy-info", "quota-header"]
# Only on a host of its own. Linux's URLSession hangs when a kept-alive connection drops with no reply: it tries to send
# the body again by itself and never finishes. A new connection has no such second try.
OWN_HOST_FAULTS = ["close", "reset", "tls-reset", "tls-close", "tls-alert", "tls-garbage"]
STALL = "stall"
# The seconds a reply tells MEMO to wait, in its body's RetryInfo or its Retry-After header.
NAMED_WAIT = {"quota-minute": 0.8, "busy-header": 2, "busy-info": 1.5, "quota-header": 2, "busy-long": 120, "quota-day-header": 5}

PERCENT_BY_FAULT_COUNT = {0: 40, 1: 30, 2: 15, 3: 10, 4: 5}
STALLS_PER_100K = 50

PERMANENT = [
    ["bad-key"], ["http-401"], ["http-402"], ["http-403"], ["http-404"], ["bad-request"], ["billing-400"], ["quota-day"],
    ["quota-day-short-delay"], ["quota-long-delay"], ["quota-bare"], ["quota-day-header"], ["busy-long"], ["blocked-answer"], ["blocked-prompt"], ["unreadable"],
    ["http-503", "bad-key"], ["cut-body", "quota-day"],
    ["http-503"] * 5, ["http-500"] * 5, ["quota-minute"] * 5, ["cut-body"] * 5,
]
PERMANENT_OWN_HOST = [
    ["cert-untrusted"], ["cert-expired"], ["cert-wrong-host"], ["tls-reset", "cert-untrusted"], ["reset", "bad-key"],
    ["tls-reset"] * 5, ["tls-alert"] * 5, ["tls-close"] * 5, ["close"] * 5, ["reset"] * 5,
]


# In "cancel" an even case is asked, then given up on for the odd one after it, asked in a new conversation. A stall has
# a host of its own: MEMO asks one question at a time, but here a few of them would hold up the shared connections.
CANCELLED = [["http-503"] * 5, ["late-answer"], ["quota-minute"] * 5, ["http-500"] * 5, ["cut-body"] * 5]
CANCELLED_OWN_HOST = [["tls-reset"] * 5, ["late-answer"], ["close"] * 5, ["stall"]]


def requests_before_cancel(case):
    """How many requests the even `case` may make before driver.swift gives up on it: after 0.5 s, after 1.5 s, or, for
    half of them, within 10 ms of the end of MEMO's first pause of 1 s. That pause begins with the first reply, so on a
    busy machine a second request may not have come."""
    if len(plan("cancel", "", case)) == 1:
        return {1}
    return {1} if case // 2 % 4 == 0 else {1, 2}


def own_host(case):
    return not HTTP and case % OWN_HOST_EVERY == 0


def plan(mode, seed, case):
    if mode.startswith("only-"):
        step = mode.removeprefix("only-")
        return [step] if step.startswith("cert-") else [step] * 5
    if mode == "permanent":
        if own_host(case):
            return PERMANENT_OWN_HOST[case // OWN_HOST_EVERY % len(PERMANENT_OWN_HOST)]
        kinds = PERMANENT + ([["close"] * 5, ["reset"] * 5] if HTTP else [])
        return kinds[case % len(kinds)]
    if mode in ("handoff", "interrupted", "entered"):
        return ["answer"] if case % 2 else ["http-503"] * 5
    if mode == "cancel":
        if case % 2:
            return ["answer"]
        kinds = CANCELLED_OWN_HOST if own_host(case) else CANCELLED
        return kinds[(case // 8 if own_host(case) else case // 2) % len(kinds)]
    if mode == "stall":
        return [STALL, "answer"] if case % 2 else [STALL, STALL]
    rng = random.Random(f"{seed}/{case}")
    if own_host(case) and rng.randrange(100_000) < STALLS_PER_100K * OWN_HOST_EVERY:
        return [STALL, "answer"]
    roll = rng.randrange(100)
    for count, share in PERCENT_BY_FAULT_COUNT.items():
        roll -= share
        if roll < 0:
            break
    kinds = HTTP_FAULTS + (OWN_HOST_FAULTS * 2 if own_host(case) else ["close", "reset"] if HTTP else [])
    return [rng.choice(kinds) for _ in range(count)] + ["answer"]


def answer(seed, case, attempt):
    """What the server says on the case's `attempt`th request, counted from 1."""
    return f"**{case}** の答え " + hashlib.sha256(f"{seed}/{case}/{attempt}".encode()).hexdigest()[:20]


def question(case):
    return f"case {case}: 逓減の意味は？"


def quote(first):
    """The selection the conversation that starts at case `first` is about, or None."""
    return f"選択 {first}: 限界効用は逓減する。" if first // 4 % 3 == 0 else None
