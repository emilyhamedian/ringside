#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Emily Hamedian <me@emily.dev>
# SPDX-License-Identifier: GPL-3.0-or-later

"""Report the usage windows of Claude Code, Codex, Kimi Code, OpenCode Go and
Antigravity as one JSON object: Claude's, Codex's and Antigravity's weeks, and
Kimi's and OpenCode Go's months.

Ringside runs this on a timer while a Claude, Codex, Kimi, OpenCode Go or
Antigravity item is switched on. Each provider is queried on its own, so a
failure on one side never hides the others. Output shape:

    {"fetchedAt": <epoch seconds>,
     "providers": {
         "claude":      {"status": "ok", "fetchedAt": ..., "weekly": {...}, "scoped": [...]},
         "codex":       {"status": "ok", "fetchedAt": ..., "weekly": {...}, "scoped": [...]},
         "kimi":        {"status": "ok", "fetchedAt": ..., "weekly": {...}, "scoped": []},
         "opencode":    {"status": "ok", "fetchedAt": ..., "weekly": {...}, "scoped": []},
         "antigravity": {"status": "ok", "fetchedAt": ..., "weekly": {...}, "scoped": [...]}}}

--credits-providers names providers whose prepaid credits may be collected
and reported alongside weekly usage, at most once per five minutes including
failures. The widget supplies every enabled provider regardless of whether
credits are shown. OpenCode Go is left out, because its balance can't be
read with its sign-in. Codex's and Kimi's credits come from their usage
responses. Credits have
their own status and cached balance, independent of weekly readings. No
credit-only check renews a login. A credit record's "spent" says a successful
observation found a lower positive balance in the same currency and scale;
it does not say when the balance was spent.

--providers claude,codex,kimi,opencode names the providers to poll and
report; all by default. --initial-providers names those awaiting their first report: safe
connection failures retry at five-second intervals within one 30-second
window, before a final result is cached. Existing readings and holds still
apply. --retry-providers names those whose failed connection the user asked
to try again once the internet was seen to answer: their five-minute hold
after an "offline" or "timeout" failure is skipped for this run. A reading
still stands for five minutes, and a wait a provider asked for still holds.

--proxy-url and --proxy-key-file configure a loopback CLIProxyAPI hub for
Claude, Codex and Kimi. --proxy-auto also discovers the default address
when its key file is absent. --direct-providers selects direct usage for
individual providers. Hub entries carry source="cliproxyapi", anonymous
accounts and comparable pooled windows, with separate cache and backoff.
Banked resets and opted-in prepaid credits belong to individual accounts.
An opted-in starter pauses while its provider uses the hub and resumes
after a fresh direct usage read.

A window is {"percent": 0-100, "resetsAt": <epoch seconds>,
"windowSeconds": <its length>, "history": [[<epoch seconds>, <percent>], ...]}.
"weekly" is the all-models window, a week for Claude and Codex (five hours
for a Codex plan with only that) and a month for Kimi and OpenCode Go;
"scoped" lists the model-specific weekly windows, each a window with an "id" that stays stable
across polls and a display "label". An ok entry's "fetchedAt" is when it was
polled, which a cached reading keeps. Status is one of "ok", "signed_out",
"rate_limited" (with "retryAfter", the seconds until the provider is polled
again) or "error", and the last two carry a "message" to show, a "reason"
the widget can put in its own words ("offline", "timeout", "server",
"rate-limited", "not-installed" when the Codex CLI isn't, "program" when the
codex program chosen with --program can't be run, "expired" when Kimi's
only credential is a Kimi Code sign-in Kimi Code hasn't renewed, or OpenCode's
Console sign-in has run out, "not-subscribed" when the OpenCode account has no
Go subscription, "busy" when
another run held the lock too long, or "other"), the "host" that failed, or
"" when none did, and "retryAt", when the provider may be polled again
(epoch seconds). Tokens never reach stdout or stderr.

The report also carries "events", the lines this run has for Plasma's
journal (see event()), which the widget writes there and the cache never
holds.

When Plasma's digital clock shows a zone other than system time, every window
also carries "clockZone": {"offset": <seconds east of UTC>, "abbreviation":
"EDT"}, the zone's offset and abbreviation at that window's reset. Each
session does too, and so does each starter with a time, at its next time
or, without one, at its last; a starter with a last time also carries
"atClockZone", the zone at that time.

Every completed check's result, a failure or a sign-out as much as a reading, is kept
in $XDG_CACHE_HOME/ringside for five minutes and served from there, so no
widget, reload or restart spends another call on Anthropic's tightly
rate-limited usage endpoint, or any provider's, before then. A rate-limit
reply is kept for as long as it asked, if that is longer. A lock held for
the whole run makes a second widget that starts at the same time wait and
then read this run's result instead of polling again.

The APIs only report the current percentage, so each real poll also adds it to
the window's history in the same folder. A window's "history" holds the
points of its current span, oldest first. The history keeps each window's
reset time too, so a window that starts over before that time comes is
noticed even when it happened while Plasma wasn't running; for a day after
such an early reset the window carries "earlyReset": {"at": <when it
happened, or was noticed>, "from": <the percent used before it>, "until":
<when the popup stops telling of it>}, and for as long as the window lasts
"startedAt", the same time, since a window cleared in place keeps its
reset and so no longer started a window's length before it.

Each entry whose plan has a five-hour limit also carries "session", that
window, or null when no session is running; a plan without one, as Claude
Ultra, leaves it out. "sessionUnknown": true stands in for it when the plan
has the limit but the reply can't be read. OpenCode Go's entry also carries
"week", its weekly limit, beside the monthly limit in "weekly". Kimi's
entry carries "week" too on plans that have a weekly limit.

Claude's and Codex's entries also carry "bankedResets" while the account
has banked resets left to use: {"count": <how many>, "expires": [<epoch
seconds>, ...]}. "expires" lists when each reset expires, soonest first,
for the resets the reply gives details of. It can be shorter than the count
or empty, and a reset that never expires has no entry in it.

--program <provider>=<path> names the program to run for Claude, Codex or
OpenCode, as the user chose it in Ringside's settings; ~ stands for the home
folder.
Without one, the program is found by itself (see find_cli()). Their entries
carry "program": {"path": <where it is, or "" when it isn't found>,
"chosen": bool, "problem": "" or what keeps a chosen path from running:
"missing", "not-executable" or "folder"}, looked up afresh on every run.

Claude's, Codex's and OpenCode Go's entries carry "starter", the session
starter's state:
{"enabled": bool, "on": [...], "windows": [...] or null, "state": ...,
"at": <epoch seconds> or null, "next": <epoch seconds> or null, "reason":
... or null, "window": "session" or "week"}. "on" lists the windows the
user switched the starter on for, and "windows" those the plan lets it start
(see startable()), or null when the reading can't say; both in the order
"session", "week".
"enabled" says some window is in both, "window" names the one the starter
works toward, and while it isn't enabled the state is "off". The other states
are "waiting" (next is
when the next window starts); "confirming" (at is the send, next the read
that confirms it); "started" (at is when the window started, next when the
next one starts); "weekly" (the weekly limit, or OpenCode Go's week or
month, is reached; next is its reset); "failed" (reason says why:
"not-installed", "program" for a chosen program that can't be run,
"signed-out", "not-subscription" for a CLI logged in other than with a
claude.ai subscription, "no-model" when OpenCode lists none of the Go
models the starter sends with, "not-responding" for a CLI whose
check before sending failed, "unchecked" for a failed read or a reading
that doesn't say when a reached limit or a running week ends, or
"not-sent" for a send that never left; the last three back off, with next
the retry);
"retrying" (one send went unconfirmed; at is the send, next the retry) and
"paused" (two in a row; next is when the hold ends). The widget runs
--start once Date.now() reaches next, and --starter-set <provider>=<windows>
when a switch is toggled, with every window that is on, comma-separated, or
off; on stands for every window the provider has. A poll that finds what a
starter waits for came early, as when a provider resets the limits ahead of
time, makes it due at once (see replan_starters()).
"""

import argparse
import base64
import calendar
import concurrent.futures
import contextlib
import contextvars
import errno
import fcntl
import gzip
import hashlib
import importlib.util
import io
import json
import math
import os
import re
import selectors
import shutil
import signal
import socket
import stat

try:
    import sqlite3
except ImportError:  # A Python built without it reads OpenCode 1's keys alone.
    sqlite3 = None
import subprocess
import sys
import tempfile
import threading
import time
import tomllib
import urllib.error
import urllib.request
import uuid
from datetime import datetime, timedelta, timezone
from email.utils import parsedate_to_datetime
from pathlib import Path
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

VERSION = "0.5.2"

PROVIDERS = ("claude", "codex", "kimi", "opencode", "antigravity")
# The providers with prepaid credits, and those whose CLI Ringside can be
# told where to find (--program) and runs for the session starter.
CREDITED = ("claude", "codex", "kimi", "antigravity")
CLIS = ("claude", "codex", "opencode", "antigravity")
# The executable name looked up on PATH / ~/.local/bin for each CLI provider.
CLI_COMMANDS = {"claude": "claude", "codex": "codex", "opencode": "opencode", "antigravity": "agy"}

WEEK_MINUTES = 7 * 24 * 60
WEEK_SECONDS = WEEK_MINUTES * 60

# The CLIs' own config homes, which move with CLAUDE_CONFIG_DIR and CODEX_HOME.
CLAUDE_CREDENTIALS = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude") / ".credentials.json"
CLAUDE_OAUTH_URL = "https://api.anthropic.com/api/oauth"
CLAUDE_USAGE_URL = CLAUDE_OAUTH_URL + "/usage"
CLAUDE_TOKEN_URL = "https://platform.claude.com/v1/oauth/token"
# Public client id of the Claude Code CLI; the refresh grant needs it.
CLAUDE_CLIENT_ID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
CLAUDE_BETA_HEADER = "oauth-2025-04-20"
# With cedar_ember=1 in the URL, Claude's usage reply also includes the
# account's banked resets, in a "cedar_ember" block. Anthropic fills that
# block only for Claude Code 2.1.280 or later, so the usage request
# identifies itself as a Claude Code release. If Anthropic raises that
# minimum past this version, the block comes back ineligible and only the
# banked resets stop showing; the limits are unaffected.
CLAUDE_USAGE_QUERY = "?cedar_ember=1"
CLAUDE_CODE_AGENT = "claude-cli/2.1.321 (external, cli)"
CLAUDE_READ_HEADERS = {"anthropic-beta": CLAUDE_BETA_HEADER, "Content-Type": "application/json",
                       "User-Agent": CLAUDE_CODE_AGENT}
# Cloudflare in front of platform.claude.com rejects the stock urllib agent outright.
USER_AGENT = f"ringside/{VERSION}"
# Seconds before expiry to refresh the access token.
CLAUDE_EXPIRY_MARGIN = 60

CODEX_AUTH = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex") / "auth.json"

# How long a provider has to answer, Anthropic's servers or the Codex CLI
# alike: long enough for a lossy connection's retries to get through.
ANSWER_TIMEOUT = 20
# Seconds to wait after a 429 whose Retry-After is missing or unreadable.
RETRY_AFTER_DEFAULT = 60

CACHE_DIR = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "ringside"
CACHE_FILE = CACHE_DIR / "usage.json"
HISTORY_FILE = CACHE_DIR / "usage-history.json"
LOCK_FILE = CACHE_DIR / "usage.lock"
CACHE_TTL = 5 * 60
PROXY_PROVIDERS = ("claude", "codex", "kimi", "antigravity")
PROXY_URL = "http://127.0.0.1:8317"
PROXY_TIMEOUT = 15
PROXY_WORKERS = 4
PROXY_AUTH_HOLD = 3600
PROXY_MANAGEMENT_STOP = ("management-auth", "management-rate-limited")
CREDITS_INTERVAL = CACHE_TTL
CREDITS_TIMEOUT = 5
CODEX_RESET_DETAILS_HOLD = 3600
# A single grant can supply several tickets, without requiring one cached date for each.
BANKED_EXPIRIES_MAX = 100
# A collection shares the raw replies with credits without changing the weekly parsers.
CREDITS_CONTEXT = contextvars.ContextVar("credits", default=None)
INITIAL_GRACE = 30
INITIAL_RETRY_DELAY = 5
# How long a run waits for another to finish before giving up. A poll takes
# at most about 100 s including first-load retries; a starter
# send, which holds the lock throughout, about 130 s (a poll, a renewal,
# the preflight and the send).
LOCK_WAIT = 150
# The longest a refusal holds a provider back, whatever Retry-After says.
HOLD_MAX = 24 * 3600
# A week of polls five minutes apart is 2016 points; flat stretches collapse,
# so this is only reached by a series that changes on nearly every poll. A
# longer window, as a month, keeps as many for each week of it.
HISTORY_POINTS = 2100
# A fall of this many points means the provider cleared the window early.
HISTORY_CLEARED = 20
# A reset time that moves out by more than this starts a new window, as in
# code/reset.js; one that jitters by a second or so between replies doesn't.
RESET_MOVED = 3600
# How long a window carries its early reset, for the popup's notice.
EARLY_SHOWN = 24 * 3600
# A reset this close to when it was due is on schedule: the provider's clock
# and this one may differ by a minute or two, and an hour early is no gift.
EARLY_MARGIN = 3600

# The programs chosen with --program, by provider. A chosen program is the
# only one run for its provider: one that can't run is reported, never
# swapped for another the user didn't pick.
PROGRAMS = {}

CONFIG_HOME = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
APPLETSRC = CONFIG_HOME / "plasma-org.kde.plasma.desktop-appletsrc"
CLOCK_PLUGIN = "org.kde.plasma.digitalclock"

# The session starter's per-user switch, its runtime state, and the empty
# folder the CLIs run in, so no project's instructions or settings load.
STARTER_FILE = CONFIG_HOME / "ringside" / "starter.json"
STATE_DIR = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / "ringside"
STARTER_STATE = STATE_DIR / "starter.json"
SWITCH_LOCK = STATE_DIR / "starter.lock"
WORK_DIR = STATE_DIR / "work"
SESSION_SECONDS = 5 * 3600
# A send is confirmed by a reading taken this long after it. One taken
# sooner than CONFIRM_SLACK after it can't confirm it: a session Codex started
# during a send of up to SEND_TIMEOUT must sit clear of ROLLING_SLACK.
CONFIRM_DELAY = 5 * 60
CONFIRM_SLACK = 4 * 60
# Failed reads and sends that never left wait 5, 15, then 60 minutes.
RETRY_DELAYS = (5 * 60, 15 * 60, 3600)
# Two unconfirmed sends in a row hold the starter this long.
PAUSE = 5 * 3600
# An idle account's rolling window resets one full window from the moment it
# is asked; a reset within this many seconds of that is no window at all.
ROLLING_SLACK = 120
# Renew Claude's login before a send if it expires within this many
# seconds, so the CLI has no reason to spend the refresh token itself.
CLI_TOKEN_MARGIN = 15 * 60
CLAUDE_MODEL = "haiku"
# Codex sends with the newest Luna model the CLI's own model list offers,
# at the lightest reasoning effort it lists; these when the list can't say.
CODEX_MODEL = "gpt-6-luna"
CODEX_EFFORT = "low"
# Reasoning efforts, lightest first.
EFFORTS = ("minimal", "low", "medium", "high", "xhigh", "max")
CODEX_MODEL_CACHE = CODEX_AUTH.parent / "models_cache.json"
PROMPT = "Hi"
PREFLIGHT_TIMEOUT = 20
SEND_TIMEOUT = 60


class SignedOut(Exception):
    pass


class Busy(RuntimeError):
    def __init__(self):
        super().__init__("another usage check is still running")


def rate_limited_message(seconds):
    return f"rate limited, retrying in {seconds} s"


class RateLimited(Exception):
    def __init__(self, retry_after, host=""):
        super().__init__(rate_limited_message(retry_after))
        self.retry_after = retry_after
        self.host = host


class CheckFailed(RuntimeError):
    """A failed check whose cause is known: reason is "offline", "timeout",
    "server", "not-installed", "program", "expired" (a sign-in Ringside
    doesn't renew) or "not-subscribed" (an OpenCode account without Go),
    host the server that failed, or "" for none, and status the HTTP status a
    server answered with."""

    def __init__(self, message, reason, host="", status=None, *, retryable=False):
        super().__init__(message)
        self.reason = reason
        self.host = host
        self.status = status
        self.retryable = retryable


class AppServerError(RuntimeError):
    """An error reply from codex app-server: its message, and code its
    JSON-RPC error code, or None when the reply gives none."""

    def __init__(self, message, code=None):
        super().__init__(message)
        self.code = code


# How codex app-server words a missing login in its error reply.
CODEX_SIGNED_OUT = re.compile(r"not logged in|logged out|unauthori[sz]ed|login required", re.IGNORECASE)
# app-server wraps reqwest's transport errors this way. HTTP refusals and
# unreadable replies have different forms and must keep their normal hold.
CODEX_TRANSPORT = re.compile(
    r"^failed to fetch codex rate limits: (?:error sending request(?: for url \([^\r\n]+\))?"
    r"|route-aware request timed out)$"
)


# --- journal ---------------------------------------------------------------

# The lines this run asks the widget to write to Plasma's journal, sent as
# the report's "events": [{"level": "debug", "info" or "warning",
# "provider", "kind", "message", "ms" where a check took time}]. Failures
# and changes are info or warning; each check, cached reading and step is
# debug. Messages are put together here from Ringside's own words and from
# fields whose values it knows: a reason, one of its own hosts, an HTTP
# status, a number. Never from an exception's text, a reply, a file or a
# token, so none of those can reach the journal.
EVENTS = []

NAMES = {"claude": "Claude", "codex": "Codex", "kimi": "Kimi", "opencode": "OpenCode Go", "antigravity": "Antigravity"}
# What signs a provider in, as the journal names it.
PRODUCTS = {"claude": "Claude Code", "codex": "the Codex CLI", "kimi": "Kimi Code", "opencode": "OpenCode",
            "antigravity": "Antigravity"}
# Who asks Ringside to wait, when the refusal names no host.
COMPANIES = {"claude": "Anthropic", "codex": "OpenAI", "kimi": "Moonshot AI", "opencode": "OpenCode",
             "antigravity": "Google"}
# The windows a provider's starter can ever start, in order: Claude's week
# resets on a set schedule, while Codex's and Antigravity's, like a session,
# wait for a message. OpenCode Go's week and month run on set schedules too.
# Kimi has no starter: its five-hour windows follow one another on a fixed
# clock, so no message starts one sooner.
OFFERED = {"claude": ("session",), "codex": ("session", "week"), "kimi": (), "opencode": ("session",),
           "antigravity": ("session", "week")}
STARTERS = tuple(name for name in PROVIDERS if OFFERED[name])
# The window each names before a reading has told it the plan.
WINDOWS = {"claude": "session", "codex": "week", "opencode": "session", "antigravity": "week"}

MESSAGES = {
    "check": "{name}: checked in {ms} ms",
    "cached": "{name}: the reading taken {age} s ago still stands",
    "held": "{name}: next check in {wait} s, after {why}",
    "initial-retry": "{name}: connection not ready; retrying during first load",
    "retry": "{name}: checking again {wait} s early, as asked once the internet answered",
    "failed": "{name}: check failed after {ms} ms: {why}",
    "failed-again": "{name}: check failed again after {ms} ms: {why}",
    "recovered": "{name}: checked in {ms} ms, working again after: {why}",
    "proxy-source": "{name}: CLIProxyAPI is {status}",
    "proxy-pool": "{name}: CLIProxyAPI usage is {status}",
    "wait-over": "{name}: the wait {who} asked for is over",
    "busy": "{name}: no check: another usage check held the lock for over {wait} s",
    "cli": "{name}: asking {cli} app-server",
    "cli-error": "{name}: app-server answered with an error, code {code}",
    "credential": "{name}: asking with {source}",
    "renewed": "{name}: renewed the {product} login",
    "early-reset": "{name}: {which} reset early",
    "starter-on": "{name} session starter switched on for: {windows}",
    "starter-off": "{name} session starter switched off",
    "starter-switch-failed": "{name} session starter switch not saved: {why}",
    "starter-sent": "{name} session starter sent its message; a reading in {wait} s confirms it",
    "starter-confirmed": "{name} session starter: the new {window} started",
    "starter-unconfirmed": "{name} session starter: no new {window} after its message; trying once more in {wait} s",
    "starter-paused": "{name} session starter paused for {hours} h: two messages in a row started no {window}",
    "starter-failed": "{name} session starter can't send: {why}; trying again in {wait} s",
    "starter-failed-again": "{name} session starter still can't send: {why}; trying again in {wait} s",
    "starter-switched-off": "{name} session starter was switched off before its message went out",
    "starter-next": "{name} session starter is {state}; next step at {at}",
    "starter-overtaken": "{name} session starter: what it was waiting for came early, so it plans again",
    "starter-stopped": "{name} session starter didn't run: {why}",
}

# Why a session starter can't send, by its reason.
STARTER_WHY = {
    "not-installed": "the CLI isn't installed",
    "program": "the program set in Settings can't be run",
    "signed-out": "the CLI is signed out",
    "not-subscription": "the CLI isn't signed in with a subscription",
    "not-responding": "the CLI didn't answer its check before sending",
    "unchecked": "the limits couldn't be read",
    "not-sent": "the message couldn't be sent",
    "no-model": "the CLI lists none of the models it sends with",
}


def event(level, provider, kind, ms=None, **fields):
    entry = {"level": level, "provider": provider, "kind": kind,
             "message": MESSAGES[kind].format(name=NAMES[provider], ms=ms, **fields)}
    if ms is not None:
        entry["ms"] = ms
    EVENTS.append(entry)


def own_host(host):
    """host if it is one Ringside asks, else "": a cache that was tampered
    with can't put anything else in the journal."""
    return host if host in (CLAUDE_USAGE_URL.split("/")[2], CLAUDE_TOKEN_URL.split("/")[2], *KIMI_HOSTS.values(),
                            OPENCODE_GO_URL.split("/")[2], ANTIGRAVITY_BASE_URL.split("/")[2]) else ""


def failure_why(name, failure, asked=None, hold=None):
    """A failure, as the popup gives it, from its status, reason, host and
    HTTP status alone: a report from poll() or a cached hold."""
    host = own_host(failure.get("host"))
    reason = failure.get("reason")
    if failure.get("status") == "signed_out":
        return f"{PRODUCTS[name]} is signed out"
    if failure.get("status") == "rate_limited":
        why = f"{host or COMPANIES[name]} asked Ringside to wait"
        if type(asked) is int:
            why += f" {asked} s"
        return why + (f"; next check in {hold} s" if type(hold) is int else "")
    if reason == "offline":
        return f"can't reach {host or 'the server'}"
    if reason == "timeout":
        return f"{host} didn't answer in time" if host else f"the Codex CLI didn't answer in {ANSWER_TIMEOUT} s"
    if reason == "server":
        status = failure.get("httpStatus")
        return f"{host or 'the server'} answered with " + (f"HTTP {status}" if type(status) is int else "an error")
    if reason == "not-installed":
        return "the codex CLI isn't installed"
    if reason == "expired":
        return f"the {PRODUCTS[name]} sign-in has expired"
    if reason == "not-subscribed":
        return "the OpenCode account has no Go subscription"
    if reason == "program":
        # A hold keeps the program it was for, which a recovery may have
        # moved on from.
        chosen = failure.get("program")
        return program_why(name, chosen if isinstance(chosen, str) else PROGRAMS.get(name, ""))
    return "an unexpected error, which the popup shows"


# What keeps a chosen program from running, by find_cli()'s problem.
PROGRAM_PROBLEMS = {"missing": "there is no file there", "not-executable": "it isn't marked executable",
                    "folder": "it is a folder"}


def program_why(name, chosen):
    """Why the program chosen for name can't run, naming it as the settings
    show it, with the home folder as ~. The path is the user's own setting."""
    path, problem = find_cli(name, chosen)
    command = CLI_COMMANDS.get(name, name)
    why = f"the {command} program set in Settings, {shown_path(path)}, can't be run"
    return why + (f": {PROGRAM_PROBLEMS[problem]}" if problem in PROGRAM_PROBLEMS else "")


def os_why(err):
    """An OSError or Busy in the system's words, without the file name."""
    if isinstance(err, Busy):
        return str(err)
    return os.strerror(err.errno) if err.errno else "an unknown error"


def shown_path(path):
    """A path with the home folder as ~, so the journal doesn't name the user."""
    home = str(Path.home())
    return "~" + path[len(home):] if path.startswith(home + "/") else path


def note_check(name, report, previous, ms, entry):
    """The journal's line for a provider's poll: a failure when it starts or
    its reason changes, the first success after one, and anything else,
    each repeat of a failure among it, as debug. previous is the cache's
    entry from the poll before, entry the one this poll left there."""
    failed_before = isinstance(previous, dict) and previous.get("status") in ("error", "signed_out", "rate_limited")
    if failed_before and previous["status"] == "rate_limited" and report["status"] != "rate_limited":
        event("info", name, "wait-over", who=own_host(previous.get("host")) or COMPANIES[name])
    if report["status"] == "ok":
        if failed_before:
            event("info", name, "recovered", ms, why=failure_why(name, previous))
        else:
            event("debug", name, "check", ms)
        return
    why = failure_why(name, report, report.get("retryAfter"), entry.get("holdSeconds"))
    again = failed_before and (previous["status"], previous.get("reason"), own_host(previous.get("host"))) \
        == (report["status"], report.get("reason"), own_host(report.get("host")))
    level = "debug" if again else "info" if report["status"] == "signed_out" else "warning"
    event(level, name, "failed-again" if again else "failed", ms, why=why)


# --- Codex -----------------------------------------------------------------


def find_cli(name, chosen=""):
    """Where the name program is and what keeps it from running, as (path,
    problem).

    A chosen path, with ~ expanded, is the only place looked: it is a file
    that can be run, or problem says why not, "missing", "not-executable" or
    "folder". A relative path is missing, as it names no place. Without
    one, ~/.local/bin/<name> if executable, else name on PATH, which in a
    Plasma session may lack ~/.local/bin; path is "" when neither has it.
    """
    if chosen:
        path = os.path.expanduser(chosen)
        try:
            mode = os.stat(path).st_mode if os.path.isabs(path) else None
        except (OSError, ValueError):
            mode = None
        if mode is None:
            return path, "missing"
        if stat.S_ISDIR(mode):
            return path, "folder"
        if not stat.S_ISREG(mode) or not os.access(path, os.X_OK):
            return path, "not-executable"
        return path, ""
    command = CLI_COMMANDS.get(name, name)
    wrapper = Path.home() / ".local" / "bin" / command
    if os.access(wrapper, os.X_OK):
        return str(wrapper), ""
    return shutil.which(command) or "", ""


def program(name):
    """The report's "program" for a provider."""
    chosen = PROGRAMS.get(name, "")
    path, problem = find_cli(name, chosen)
    return {"path": path, "chosen": chosen != "", "problem": problem}


def codex_rate_limits(binary):
    """Ask a fresh app-server for the account's rate limits.

    The server keeps running until told otherwise, so the response is read
    line by line and the server is stopped once the answer with id 2 arrives
    or the deadline passes. It runs in its own session so that stopping it
    also ends whatever it started there. A process started outside that
    session, such as one a wrapper hands to a container runtime, can keep
    stdout open after the kill, so reading stops at the deadline regardless.
    """
    # A program that can't start, or quits before reading its input, is a
    # fault of the program, as for http_json's host.
    reason = "program" if PROGRAMS.get("codex") else "not-installed"
    try:
        proc = subprocess.Popen(
            [binary, "app-server", "--stdio"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError as err:
        raise CheckFailed(f"can't run the codex CLI: {err.strerror or 'unknown error'}", reason) from err
    deadline = time.monotonic() + ANSWER_TIMEOUT
    try:
        try:
            for message in (
                {"id": 1, "method": "initialize",
                 "params": {"clientInfo": {"name": "ringside", "title": "Ringside",
                                           "version": VERSION}}},
                {"method": "initialized"},
                {"id": 2, "method": "account/rateLimits/read"},
            ):
                proc.stdin.write((json.dumps(message) + "\n").encode())
            proc.stdin.flush()
        except OSError as err:
            raise CheckFailed(f"the codex CLI quit before answering: {err.strerror or 'unknown error'}",
                              reason) from err
        for line in lines_until(proc.stdout, deadline):
            try:
                reply = json.loads(line)
            except ValueError:
                continue
            if isinstance(reply, dict) and reply.get("id") == 2:
                if "error" in reply:
                    error = reply["error"] if isinstance(reply["error"], dict) else {}
                    raise AppServerError(str(error.get("message") or "app-server error"),
                                         error["code"] if type(error.get("code")) is int else None)
                return reply["result"]
        if time.monotonic() >= deadline:
            raise CheckFailed(f"no answer from codex app-server in {ANSWER_TIMEOUT} s", "timeout", retryable=True)
        raise RuntimeError("app-server closed without answering")
    finally:
        stop_session(proc)
        proc.stdout.close()
        with contextlib.suppress(subprocess.TimeoutExpired):
            proc.wait(timeout=5)


def lines_until(stream, deadline):
    """The lines of a pipe as they arrive, until it closes or the deadline
    (on time.monotonic()) passes."""
    fd = stream.fileno()
    pending = b""
    with selectors.DefaultSelector() as selector:
        selector.register(fd, selectors.EVENT_READ)
        while True:
            left = deadline - time.monotonic()
            if left <= 0 or not selector.select(left):
                return
            chunk = os.read(fd, 65536)
            if not chunk:
                return
            *lines, pending = (pending + chunk).split(b"\n")
            for line in lines:
                yield line.decode("utf-8", "replace")


def stop_session(proc):
    with contextlib.suppress(OSError):
        proc.stdin.close()
    with contextlib.suppress(ProcessLookupError):
        os.killpg(proc.pid, signal.SIGKILL)


def seven_day_window(limit):
    """The limit's window that spans exactly seven days; Codex may put it in either slot."""
    for window in (limit.get("primary"), limit.get("secondary")):
        if isinstance(window, dict) and window.get("windowDurationMins") == WEEK_MINUTES:
            return window
    return None


def weekly_window(limit):
    """Pick the seven-day window, falling back to the longest window present."""
    windows = [w for w in (limit.get("primary"), limit.get("secondary")) if isinstance(w, dict) and w]
    if not windows:
        return None
    return seven_day_window(limit) or max(windows, key=lambda w: w.get("windowDurationMins", 0))


def codex_window(window):
    """A Codex window, as long as it says it is; one that doesn't say counts as a week."""
    parsed = window_from(window.get("usedPercent"), window.get("resetsAt"),
                         int(window.get("windowDurationMins") or WEEK_MINUTES) * 60)
    if window.get("resetsAt") is not None and parsed["resetsAt"] is None:
        raise ValueError("unreadable reset time")
    return parsed


def parse_codex(result):
    """Reduce an account/rateLimits/read result to its weekly windows.

    The account-wide "codex" limit gives the all-models window. Every other
    limit is model-specific and joins "scoped" when it has a seven-day window,
    keyed by its limit id. They are sorted by id: each poll starts a fresh
    app-server, so the order it lists them in is not guaranteed.
    """
    by_id = result.get("rateLimitsByLimitId") or {}
    limit = by_id.get("codex") or result.get("rateLimits")
    if not limit:
        raise RuntimeError("no rate limits in app-server reply")
    window = weekly_window(limit)
    if not window:
        raise RuntimeError("no usage window in app-server reply")
    # As for Claude: a missing share read as 0% could pass for an idle week.
    if not finite_share(window.get("usedPercent")):
        raise RuntimeError("no usage share in app-server reply")
    scoped = []
    for limit_id, other in sorted(by_id.items()):
        weekly = seven_day_window(other) if limit_id != "codex" and other else None
        if weekly:
            scoped.append({"id": limit_id, "label": other.get("limitName") or limit_id,
                           **codex_window(weekly)})
    reading = {"weekly": codex_window(window), "scoped": scoped}
    session_unknown = False
    for candidate in (limit.get("primary"), limit.get("secondary")):
        if candidate is None:
            continue
        if not isinstance(candidate, dict):
            session_unknown = True
            continue
        try:
            minutes = candidate.get("windowDurationMins")
            if type(minutes) is not int or minutes <= 0:
                raise ValueError("no usable window length")
            if minutes * 60 < reading["weekly"]["windowSeconds"]:
                if not finite_share(candidate.get("usedPercent")):
                    raise ValueError("no usage share")
                reading["session"] = codex_window(candidate)
        except (ValueError, TypeError, OverflowError):
            session_unknown = True
    # Display can keep a valid week when an extra window is garbled, but the
    # starter must not mistake that for a plan with no five-hour limit.
    if session_unknown and "session" not in reading:
        reading["sessionUnknown"] = True
    banked = codex_banked_resets(result.get("rateLimitResetCredits"))
    if banked:
        reading["bankedResets"] = banked
    return reading


def codex_banked_resets(summary):
    """Return the banked resets in the "rateLimitResetCredits" of a Codex
    account/rateLimits/read result or the backend's rate_limit_reset_credits
    summary, as {"count", "expires"}. Unreadable expiry dates are omitted."""
    if not isinstance(summary, dict):
        return None
    count = summary.get("available_count", summary.get("availableCount"))
    if type(count) is not int or count <= 0:
        return None
    credits = summary.get("credits")
    expires = sorted(expiry for credit in (credits if isinstance(credits, list) else [])
                     if isinstance(credit, dict) and credit.get("status") == "available"
                     and (expiry := banked_timestamp(credit.get("expires_at", credit.get("expiresAt")))) is not None)
    return {"count": count, "expires": expires[:count]}


def cli_or_reason(name):
    """The provider's program as (binary, reason): the program to run and
    "", or "" and why there is none, "program" for a chosen one that can't
    run or "not-installed"."""
    binary, problem = find_cli(name, PROGRAMS.get(name, ""))
    if problem:
        return "", "program"
    return binary, "" if binary else "not-installed"


def codex_usage():
    if not CODEX_AUTH.exists():
        raise SignedOut()
    binary, reason = cli_or_reason("codex")
    if reason == "program":
        raise CheckFailed("the codex program set in Settings can't be run", reason)
    if reason:
        raise CheckFailed("codex CLI not found", reason)
    event("debug", "codex", "cli", cli=shown_path(binary))
    context = CREDITS_CONTEXT.get()
    identity = credential_digest(CODEX_AUTH) if context and "codex" in context["eligible"] else None
    try:
        result = codex_rate_limits(binary)
    except AppServerError as err:
        # The code, never the message: the journal takes nothing a reply says.
        event("debug", "codex", "cli-error", code="none" if err.code is None else err.code)
        if CODEX_SIGNED_OUT.search(str(err)):
            raise SignedOut() from err
        if CODEX_TRANSPORT.fullmatch(str(err)):
            reason = "timeout" if str(err).endswith("route-aware request timed out") else "offline"
            raise CheckFailed(str(err), reason, retryable=True) from err
        raise
    context = CREDITS_CONTEXT.get()
    if context is not None:
        context["observed"]["codex"] = {"raw": result, "identity": identity}
    return parse_codex(result)


# --- Claude ----------------------------------------------------------------


def read_json(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def retry_seconds(value):
    """Seconds to wait from a Retry-After header, which holds either a delay
    or an HTTP date; at least one second."""
    if not value:
        return RETRY_AFTER_DEFAULT
    try:
        return max(1, int(value))
    except ValueError:
        pass
    try:
        at = parsedate_to_datetime(value)
    except ValueError:
        return RETRY_AFTER_DEFAULT
    if at.tzinfo is None:
        at = at.replace(tzinfo=timezone.utc)
    return max(1, math.ceil(at.timestamp() - time.time()))


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def read_response_json(response, max_bytes):
    headers = getattr(response, "headers", None)
    encoding = (headers.get("Content-Encoding") or "").lower() if headers else ""
    if encoding != "gzip":
        if max_bytes is None:
            return json.load(response)
        raw = response.read(max_bytes + 1)
        if len(raw) > max_bytes:
            raise ValueError("reply too large")
        return json.loads(raw)
    raw = response.read() if max_bytes is None else response.read(max_bytes + 1)
    if max_bytes is not None and len(raw) > max_bytes:
        raise ValueError("reply too large")
    with gzip.GzipFile(fileobj=io.BytesIO(raw)) as stream:
        decoded = stream.read() if max_bytes is None else stream.read(max_bytes + 1)
    if max_bytes is not None and len(decoded) > max_bytes:
        raise ValueError("reply too large")
    return json.loads(decoded)


def http_json(url, headers, body=None, *, timeout=ANSWER_TIMEOUT, redirects=True, max_bytes=None):
    host = url.split("/")[2]
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(url, data=data, headers={"User-Agent": USER_AGENT, **headers},
                                     method="POST" if data else "GET")
    try:
        open_request = urllib.request.urlopen if redirects else urllib.request.build_opener(NoRedirect()).open
        with open_request(request, timeout=timeout) as response:
            return read_response_json(response, max_bytes)
    except urllib.error.HTTPError as err:
        if err.code == 401:
            raise SignedOut() from err
        if err.code == 429:
            raise RateLimited(retry_seconds(err.headers.get("retry-after")), host) from err
        raise CheckFailed(f"HTTP {err.code} from {host}", "server", host, err.code) from err
    except urllib.error.URLError as err:
        # A socket error's str() leads with its errno, as in "[Errno -2] Name or
        # service not known"; strerror is the readable part.
        reason = getattr(err.reason, "strerror", None) or err.reason
        # Only these failures prove a token refresh POST never left. A
        # timeout or reset may come after its single-use token was spent.
        unsent = isinstance(err.reason, (socket.gaierror, ConnectionRefusedError)) or (
            isinstance(err.reason, OSError) and err.reason.errno in (errno.ENETUNREACH, errno.EHOSTUNREACH)
        )
        raise CheckFailed(f"can't reach {host}: {reason}",
                          "timeout" if isinstance(err.reason, TimeoutError) else "offline", host,
                          retryable=data is None or unsent) from err
    except OSError as err:
        raise CheckFailed(f"can't reach {host}: {err.strerror or 'timed out'}",
                          "timeout" if isinstance(err, TimeoutError) else "offline", host,
                          retryable=data is None) from err
    except ValueError as err:
        raise CheckFailed(f"unreadable reply from {host}", "server", host) from err


def usable(token):
    """A token that can go into a header as it is. One with whitespace or
    control characters would make http.client fail with the token in the
    error message, so it counts as no token at all."""
    return (isinstance(token, str) and token != "" and token.isascii() and token.isprintable()
            and not any(c.isspace() for c in token))


def read_oauth(path):
    """The file's claudeAiOauth record. A record without a usable access
    token means signed out."""
    try:
        data = json.loads(path.read_bytes())
    except FileNotFoundError:
        raise SignedOut() from None
    except (OSError, ValueError):
        raise RuntimeError("Claude Code's credentials can't be read") from None
    oauth = data.get("claudeAiOauth") if isinstance(data, dict) else None
    if not isinstance(oauth, dict) or not usable(oauth.get("accessToken")):
        raise SignedOut()
    return oauth


def generation(oauth):
    return oauth.get("accessToken"), oauth.get("refreshToken"), oauth.get("expiresAt")


def expired(oauth, margin=CLAUDE_EXPIRY_MARGIN):
    try:
        return float(oauth.get("expiresAt") or 0) / 1000 - time.time() <= margin
    except (TypeError, ValueError, OverflowError):
        return True


def ends_at(now_ms, lifetime):
    """When a lifetime from a reply field, in seconds, ends: epoch
    milliseconds, or None when the field isn't a non-negative number the
    clock can hold. 1e308 seconds is finite; in milliseconds it isn't, and
    int() of that would raise after the refresh token was spent."""
    try:
        left_ms = float(lifetime) * 1000
    except (TypeError, ValueError, OverflowError):
        return None
    if not math.isfinite(left_ms) or left_ms < 0:
        return None
    return now_ms + int(left_ms)


def write_all(fd, data):
    """Write every byte of data or raise. write(2) takes only part of it when
    the disk is nearly full, and says so only in the count it returns."""
    view = memoryview(data)
    while view:
        written = os.write(fd, view)
        if not written:
            raise OSError(errno.ENOSPC, os.strerror(errno.ENOSPC))
        view = view[written:]


def check_writable(path):
    """Fail before a refresh token is spent if the renewed pair couldn't be
    saved: the folder and file must be writable, and the folder must take a
    file of about the same size. Random bytes, since zeros take no room on a
    compressing file system."""
    folder = path.parent
    reason = None
    if not os.access(folder, os.W_OK | os.X_OK) or not os.access(path, os.W_OK):
        reason = "the credentials file or its folder is not writable"
    else:
        try:
            fd, probe = tempfile.mkstemp(dir=folder, prefix=".credentials.", suffix=".probe")
            try:
                write_all(fd, os.urandom(os.stat(path).st_size + 4096))
                os.fsync(fd)
            finally:
                os.close(fd)
                os.unlink(probe)
        except OSError as err:
            reason = f"the credentials folder can't take a new file ({err.strerror})"
    if reason:
        raise RuntimeError(f"{reason}; leaving the expired login for Claude Code to renew")


def refresh_claude(oauth):
    """Exchange the refresh token the way the CLI does and return the fields
    that change.

    The old refresh token is spent once the POST succeeds, so after it
    nothing may fail but the write itself: every field of the reply is read
    leniently, and a lifetime that can't be read counts as missing. Without
    expires_in the new access token counts as expired at once, so the next
    poll renews it again.
    """
    reply = http_json(
        CLAUDE_TOKEN_URL,
        {"Content-Type": "application/json"},
        {"grant_type": "refresh_token",
         "refresh_token": oauth["refreshToken"],
         "client_id": oauth.get("clientId") or CLAUDE_CLIENT_ID,
         "scope": " ".join(s for s in (oauth.get("scopes") or []) if isinstance(s, str))},
    )
    if not isinstance(reply, dict):
        reply = {}
    refresh = reply["refresh_token"] if usable(reply.get("refresh_token")) else oauth["refreshToken"]
    if not usable(reply.get("access_token")):
        # The old refresh token may be spent, so keep the new one; the stale
        # access token stays, expired, and the next poll renews again.
        return {"refreshToken": refresh, "expiresAt": 0}
    now_ms = int(time.time() * 1000)
    expires = ends_at(now_ms, reply.get("expires_in"))
    fresh = {"accessToken": reply["access_token"],
             "refreshToken": refresh,
             "expiresAt": now_ms if expires is None else expires}
    refresh_ends = ends_at(now_ms, reply.get("refresh_token_expires_in"))
    if refresh_ends is not None and refresh_ends > now_ms:
        fresh["refreshTokenExpiresAt"] = refresh_ends
    if isinstance(reply.get("scope"), str) and reply["scope"].strip():
        fresh["scopes"] = reply["scope"].split()
    return fresh


def store_claude(path, spent, fresh):
    """Write a renewed pair back unless something else renewed first.

    Refresh tokens are single use, so whoever renewed last owns the valid
    pair. The file is re-read and only replaced while it still holds the
    token this run spent, and the bytes are compared again just before the
    write; other keys in the file and in the record are kept. A reader that
    catches another writer mid-way waits and tries again. The new file
    replaces the old in one step, and the folder is synced after, so a crash
    can't bring the spent token back. A file that can't be replaced (bind
    mounted, or in a sticky folder) is rewritten in place instead, and if
    that fails too the new file is left beside it rather than lost.
    """
    for attempt in range(5):
        if attempt:
            time.sleep(0.2)
        try:
            raw = path.read_bytes()
            current = json.loads(raw)
        except (OSError, ValueError):
            continue
        stored = current.get("claudeAiOauth") if isinstance(current, dict) else None
        if not isinstance(stored, dict) or stored.get("refreshToken") != spent:
            return
        current["claudeAiOauth"] = {**stored, **fresh}
        data = json.dumps(current).encode()
        fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".credentials.", suffix=".tmp")
        kept = False
        try:
            try:
                os.fchmod(fd, 0o600)
                write_all(fd, data)
                os.fsync(fd)
            finally:
                os.close(fd)
            if path.read_bytes() != raw:
                continue
            try:
                os.replace(tmp, path)
            except OSError:
                pass
            else:
                # The file is in place; a folder that can't be synced only
                # costs the crash guarantee, not the login.
                with contextlib.suppress(OSError):
                    folder = os.open(path.parent, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
                    try:
                        os.fsync(folder)
                    finally:
                        os.close(folder)
                return
            try:
                with open(path, "r+b") as fh:
                    if fh.read() != raw:
                        continue
                    fh.seek(0)
                    fh.write(data)
                    fh.truncate()
                    fh.flush()
                    os.fsync(fh.fileno())
                return
            except OSError as err:
                kept = True
                raise RuntimeError(f"the renewed login couldn't be saved ({err.strerror}); "
                                   f"it is in {os.path.basename(tmp)} beside the credentials file") from None
        except OSError as err:
            raise RuntimeError(f"the renewed login couldn't be saved ({err.strerror})") from None
        finally:
            if not kept and os.path.exists(tmp):
                os.unlink(tmp)
    raise RuntimeError("Claude Code's credentials kept changing; the renewed login wasn't saved")


def claude_access_token(margin=CLAUDE_EXPIRY_MARGIN):
    """A usable access token, renewed first if it expires within margin
    seconds."""
    path = CLAUDE_CREDENTIALS
    if not path.exists():
        raise SignedOut()
    path = path.resolve()
    oauth = read_oauth(path)
    if not expired(oauth, margin):
        return oauth["accessToken"]
    if not usable(oauth.get("refreshToken")):
        raise SignedOut()
    # Spending the CLI's single-use refresh token without saving the new pair
    # would sign Claude Code out, so check the write can happen first, then
    # read the file once more in case the CLI renewed it meanwhile.
    check_writable(path)
    current = read_oauth(path)
    if generation(current) != generation(oauth):
        if not expired(current, margin):
            return current["accessToken"]
        if not usable(current.get("refreshToken")):
            raise SignedOut()
    try:
        fresh = refresh_claude(current)
    except Exception:
        latest = read_oauth(path)
        if generation(latest) != generation(current) and not expired(latest, margin):
            return latest["accessToken"]
        raise
    store_claude(path, current["refreshToken"], fresh)
    event("debug", "claude", "renewed", product=PRODUCTS["claude"])
    if "accessToken" not in fresh:
        raise RuntimeError("the token refresh returned no usable access token")
    return fresh["accessToken"]


def parse_claude(usage, now=None):
    """Reduce an /api/oauth/usage body to its weekly windows, and its
    banked resets as of now (epoch seconds, by default the clock's).

    The all-models window is the top-level seven_day entry. Model-specific
    weekly windows arrive in the limits list as weekly_scoped entries and join
    "scoped" in the order listed. Each is keyed by the model's display name:
    the endpoint leaves the model id empty today, and staying on the name keeps
    a pinned choice valid if ids appear later. Entries scoped to something
    other than a model are skipped. "session" is the five-hour window, null
    while no session is running, and left out when the plan has no such
    limit; "sessionUnknown" stands in for it when the reply garbles it.
    """
    weekly = usage.get("seven_day")
    if not weekly:
        raise RuntimeError("no weekly window in usage reply")
    # Read as 0%, a missing share would let the starter send past a reached
    # weekly limit.
    if not finite_share(weekly.get("utilization")):
        raise RuntimeError("no weekly utilization in usage reply")
    scoped = []
    for limit in usage.get("limits") or []:
        name = ((limit.get("scope") or {}).get("model") or {}).get("display_name") or ""
        if limit.get("kind") == "weekly_scoped" and name and all(s["id"] != name for s in scoped):
            scoped.append({"id": name, "label": name,
                           **window_from(limit.get("percent"), limit.get("resets_at"), WEEK_SECONDS)})
    reading = {"weekly": window_from(weekly.get("utilization"), weekly.get("resets_at"), WEEK_SECONDS),
               "scoped": scoped}
    if session_limited(usage):
        try:
            reading["session"] = parse_session(usage)
        except ValueError:
            reading["sessionUnknown"] = True
    banked = claude_banked_resets(usage.get("cedar_ember"), time.time() if now is None else now)
    if banked:
        reading["bankedResets"] = banked
    return reading


def claude_banked_resets(block, now):
    """Return the banked resets in a Claude usage reply's "cedar_ember"
    block, as {"count", "expires"}, or None if it shows none.

    A block that isn't eligible describes the request (for example, a
    client Anthropic doesn't recognise), not the account, so it shows none.
    A grant counts while it has started, isn't paused and hasn't expired.
    Each reset it has left expires when the grant ends; a grant whose end
    can't be read gives resets with no expiry. Ringside only displays these,
    so anything else unexpected counts as no resets."""
    if not isinstance(block, dict) or block.get("eligible") is not True:
        return None
    grants = block.get("grants")
    count, dated = 0, []
    for grant in grants if isinstance(grants, list) else []:
        if not isinstance(grant, dict) or grant.get("paused") is True:
            continue
        left = grant.get("resets_left")
        if type(left) is not int or left <= 0:
            continue
        starts, ends = banked_timestamp(grant.get("starts_at")), banked_timestamp(grant.get("ends_at"))
        if starts is not None and starts > now or ends is not None and ends <= now:
            continue
        count += left
        if ends is not None:
            dated.append((ends, left))
    expires = []
    for ends, left in sorted(dated):
        expires.extend([ends] * min(left, BANKED_EXPIRIES_MAX - len(expires)))
        if len(expires) == BANKED_EXPIRIES_MAX:
            break
    return {"count": count, "expires": expires} if count else None


def banked_timestamp(value):
    if type(value) in (int, float, str):
        try:
            stamp = epoch_seconds(value)
        except (ValueError, OverflowError, OSError):
            return None
        if stamp is not None and 0 < stamp <= 253402300799:
            return stamp
    return None


def session_limited(usage):
    """Whether the plan has a five-hour limit. The limits list names each
    limit the plan has, a session among them even while none runs, and Ultra
    lists none. A reply with no list to go by, or with a session running,
    has one."""
    limits = usage.get("limits")
    if not isinstance(limits, list) or not limits or usage.get("five_hour") is not None:
        return True
    return any(isinstance(limit, dict) and limit.get("kind") == "session" for limit in limits)


def parse_session(usage):
    """The five-hour window, or None when the reply says no session is
    running: five_hour null, or at 0% with no reset. A reply that leaves
    five_hour out or garbles it raises ValueError, since the starter would
    otherwise send into a session that runs."""
    if "five_hour" not in usage:
        raise ValueError("no five_hour in usage reply")
    session = usage["five_hour"]
    if session is None:
        return None
    if not isinstance(session, dict) or "resets_at" not in session:
        raise ValueError("five_hour is not a window")
    percent = session.get("utilization")
    if not finite_share(percent):
        raise ValueError("five_hour has no utilization")
    reset = epoch_seconds(session["resets_at"])
    if reset is None and (session["resets_at"] is not None or percent != 0):
        raise ValueError("five_hour has no reset")
    return window_from(percent, reset, SESSION_SECONDS)


def claude_usage():
    token = claude_access_token()
    usage = http_json(CLAUDE_USAGE_URL + CLAUDE_USAGE_QUERY, {
        **CLAUDE_READ_HEADERS,
        "Authorization": f"Bearer {token}",
    })
    context = CREDITS_CONTEXT.get()
    if context is not None:
        context["observed"]["claude"] = {"raw": usage, "token": token}
    return parse_claude(usage)


# --- Kimi Code -------------------------------------------------------------

# Kimi Code's usage endpoint, on the host of the region a credential was
# issued for. Every app signed in to the same Kimi account reads the same
# limits, so Ringside asks with whichever credential it finds first.
KIMI_HOSTS = {"global": "api.kimi.ai", "china": "api.kimi.com"}
KIMI_USAGE_PATH = "/coding/v1/usages"
KIMI_USAGE_URLS = {region: f"https://{host}{KIMI_USAGE_PATH}" for region, host in KIMI_HOSTS.items()}
# Where Kimi Code's CLI and VS Code extension keep their settings and
# sign-in, and the base URLs that mean a Kimi Code subscription. A Moonshot
# Platform key, for any other base URL, is pay-as-you-go and never sent.
KIMI_HOME = Path(os.environ.get("KIMI_CODE_HOME") or Path.home() / ".kimi-code")
KIMI_BASES = {"https://api.kimi.ai/coding/v1": "global", "https://api.kimi.com/coding/v1": "china"}
KIMI_GLOBAL_SIGN_IN = "https://auth.kimi.ai"
# Seconds before its expiry a stored sign-in Ringside never renews counts as
# expired.
SIGN_IN_MARGIN = 60
OPENCODE_DATA = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local" / "share") / "opencode"
# OpenCode's providers for a Kimi Code subscription, by region.
OPENCODE_KIMI = {"kimi-code-plan-global": "global", "kimi-code-plan-cn": "china"}


def opencode_credentials(integrations):
    """OpenCode 2's active credentials for these integrations, as
    (integration, value), from its database, which is only read; missing or
    unreadable gives none."""
    database = OPENCODE_DATA / "opencode.db"
    if not sqlite3 or not database.exists():
        return []
    try:
        connection = sqlite3.connect(database.as_uri() + "?mode=ro", uri=True, timeout=2)
        try:
            rows = connection.execute(
                "SELECT integration_id, value FROM credential WHERE active = 1 AND integration_id IN "
                f"({', '.join('?' * len(integrations))})", tuple(integrations)).fetchall()
        finally:
            connection.close()
    except sqlite3.Error:
        return []
    found = []
    for integration, value in rows:
        with contextlib.suppress(ValueError, TypeError):
            if isinstance(credential := json.loads(value), dict):
                found.append((integration, credential))
    return found


def opencode_kimi_keys():
    """The Kimi Code API keys OpenCode keeps, as (region, key): OpenCode 2's
    active ones in its database, then OpenCode 1's in auth.json. Both are
    only read; anything missing or unreadable gives none."""
    found = [(OPENCODE_KIMI[provider], credential.get("key"))
             for provider, credential in opencode_credentials(OPENCODE_KIMI)]
    try:
        auth = read_json(OPENCODE_DATA / "auth.json")
    except (OSError, ValueError):
        auth = {}
    for provider, region in OPENCODE_KIMI.items():
        entry = auth.get(provider) if isinstance(auth, dict) else None
        if isinstance(entry, dict) and entry.get("type") == "api":
            found.append((region, entry.get("key")))
    return found


def kimi_region(provider):
    """The region of a Kimi Code provider in Kimi Code's config.toml, from
    its base URL, or for a sign-in without one from where it signed in;
    None for a provider that isn't Kimi Code's."""
    base, oauth = provider.get("base_url"), provider.get("oauth")
    if isinstance(base, str):
        return KIMI_BASES.get(base.rstrip("/"))
    if isinstance(oauth, dict):
        return "global" if str(oauth.get("oauth_host", "")).rstrip("/") == KIMI_GLOBAL_SIGN_IN else "china"
    return None


def kimi_code_credentials(now):
    """Kimi Code's own credentials, as (source, region, token), and whether a
    sign-in was found expired. Each Kimi Code provider in config.toml gives
    its sign-in while that is unexpired, or its API key. The files are only
    read: Kimi Code renews its sign-in itself, with refresh tokens that work
    once, so a renewal here would sign Kimi Code out."""
    try:
        with open(KIMI_HOME / "config.toml", "rb") as fh:
            providers = tomllib.load(fh).get("providers")
    except (OSError, tomllib.TOMLDecodeError):
        return [], False
    found, expired = [], False
    for provider in providers.values() if isinstance(providers, dict) else ():
        if not isinstance(provider, dict) or provider.get("type") != "kimi" or not (region := kimi_region(provider)):
            continue
        oauth = provider.get("oauth")
        if isinstance(oauth, dict):
            name = oauth.get("key").removeprefix("oauth/") if isinstance(oauth.get("key"), str) else ""
            if not re.fullmatch(r"[\w.-]+", name) or name.startswith("."):
                continue
            try:
                token = read_json(KIMI_HOME / "credentials" / f"{name}.json")
            except (OSError, ValueError):
                continue
            # Signed out leaves the token empty.
            if not isinstance(token, dict) or not usable(token.get("access_token")):
                continue
            expires = token.get("expires_at")
            if finite_share(expires) and expires - now > SIGN_IN_MARGIN:
                found.append(("Kimi Code's sign-in", region, token["access_token"]))
            else:
                expired = True
            continue
        key = provider.get("api_key")
        if not key and isinstance(provider.get("api_key_env"), str):
            key = os.environ.get(provider["api_key_env"])
        if not key and "api_key_env" not in provider and isinstance(provider.get("env"), dict):
            key = provider["env"].get("KIMI_API_KEY")
        found.append(("Kimi Code's key", region, key))
    return found, expired


def kimi_credentials(now):
    """The credentials to ask Kimi with, as (source, region, token), the
    source in the journal's words, each once: Kimi Code's own, then
    OpenCode's; and whether a Kimi Code sign-in was found expired."""
    own, expired = kimi_code_credentials(now)
    unique = []
    for source, region, token in own + [("OpenCode's key", region, key) for region, key in opencode_kimi_keys()]:
        if usable(token) and all(token != t for _, _, t in unique):
            unique.append((source, region, token))
    return unique, expired


def month_before(at):
    """The same moment a calendar month before `at`, in UTC, on that month's
    last day where it is shorter."""
    stamp = datetime.fromtimestamp(at, timezone.utc)
    year, month = (stamp.year, stamp.month - 1) if stamp.month > 1 else (stamp.year - 1, 12)
    return int(stamp.replace(year=year, month=month, day=min(stamp.day, calendar.monthrange(year, month)[1])).timestamp())


def kimi_limit(usages, key):
    """Return one limit from a /coding/v1/usages reply as (percent, reset),
    or None if the limit is missing or can't be read. Kimi gives the share
    used as a number from 0 to 1, sometimes written as a string."""
    limit = usages.get(key) if isinstance(usages, dict) else None
    ratio = limit.get("used_ratio") if isinstance(limit, dict) else None
    if isinstance(ratio, str):
        with contextlib.suppress(ValueError):
            ratio = float(ratio)
    reset = epoch_seconds(limit.get("reset_time")) if isinstance(limit, dict) else None
    return (ratio * 100, reset) if finite_share(ratio) and reset is not None else None


def parse_kimi(body):
    """Read a /coding/v1/usages reply.

    The monthly limit becomes "weekly", the limit the ring shows. Every Kimi
    feature draws on it, and Kimi Code stops once it is used up. The
    five-hour limit becomes "session", and on plans sold before Kimi Plus
    the weekly limit becomes "week"; Ringside only displays these two.

    The reply says when the month resets but not how long it is, so the
    month is taken to start one calendar month before its reset. Kimi's
    five-hour windows run on a fixed clock, so the reply always says when
    the current one resets."""
    usages = body.get("usages") if isinstance(body, dict) else None
    month = kimi_limit(usages, "limit_month_total")
    # As for Claude: a missing share read as 0% could pass for an idle month.
    if month is None:
        raise RuntimeError("no monthly usage in usages reply")
    reading = {"weekly": window_from(*month, month[1] - month_before(month[1])), "scoped": []}
    for key, slot, seconds in (("limit_5h", "session", SESSION_SECONDS), ("limit_7d", "week", WEEK_SECONDS)):
        if limit := kimi_limit(usages, key):
            reading[slot] = window_from(*limit, seconds)
    return reading


def kimi_usage():
    """Ask Kimi with each credential found in turn, until one isn't turned
    away as signed out. With none but an expired Kimi Code sign-in, the
    check fails until Kimi Code runs and renews it."""
    found, expired = kimi_credentials(time.time())
    if not found and expired:
        raise CheckFailed("Kimi Code's sign-in has expired; open Kimi Code to renew it", "expired")
    for index, (source, region, token) in enumerate(found):
        event("debug", "kimi", "credential", source=source)
        try:
            body = http_json(KIMI_USAGE_URLS[region],
                             {"Authorization": f"Bearer {token}", "Accept": "application/json"})
        except SignedOut:
            if index + 1 < len(found):
                continue
            raise
        context = CREDITS_CONTEXT.get()
        if context is not None:
            context["observed"]["kimi"] = {"raw": body, "region": region,
                                           "identity": hashlib.sha256(token.encode()).hexdigest()}
        return parse_kimi(body)
    raise SignedOut()


# --- OpenCode Go -----------------------------------------------------------

# OpenCode Go's limits, which OpenCode itself reads with its sign-in to the
# OpenCode Console, for the organisation that sign-in belongs to. Only a
# sign-in to opencode.ai's Console, at its address or its old one, is sent;
# one to any other Console reads as none.
OPENCODE_GO_URL = "https://opencode.ai/zen/go/v1/usage"
OPENCODE_CONSOLES = ("https://opencode.ai/console", "https://console.opencode.ai")


def opencode_sign_in(now):
    """The token and organisation OpenCode's Console sign-in asks with. The
    sign-in is only read: OpenCode renews it itself, with a refresh token
    that a renewal here would use up, signing OpenCode out. Its access token
    lasts weeks, and once it has run out the check fails until OpenCode runs
    and renews it."""
    for _, credential in opencode_credentials(("opencode",)):
        metadata = credential.get("metadata")
        metadata = metadata if isinstance(metadata, dict) else {}
        server = metadata.get("server", OPENCODE_CONSOLES[0])
        organisation = metadata.get("orgID")
        if not isinstance(server, str) or server.rstrip("/") not in OPENCODE_CONSOLES or not usable(organisation):
            continue
        if credential.get("type") == "key" and usable(credential.get("key")):
            return credential["key"], organisation
        if credential.get("type") != "oauth" or not usable(credential.get("access")):
            continue
        # Epoch milliseconds, 0 for a token that doesn't expire.
        expires = credential.get("expires")
        if finite_share(expires) and (expires == 0 or expires / 1000 - now > SIGN_IN_MARGIN):
            return credential["access"], organisation
        raise CheckFailed("OpenCode's sign-in has expired; open OpenCode to renew it", "expired")
    raise SignedOut()


def go_meter(usage, key):
    """One of a Go usage body's limits, as (percent, reset). A limit OpenCode
    reports as limited is used up whatever its share says."""
    meter = usage.get(key) if isinstance(usage, dict) else None
    percent = meter.get("percent") if isinstance(meter, dict) else None
    if not finite_share(percent):
        raise RuntimeError(f"no {key} usage in Go usage reply")
    reset = epoch_seconds(meter.get("resetsAt"))
    if reset is None:
        raise RuntimeError(f"no {key} reset in Go usage reply")
    return (max(percent, 100) if meter.get("status") == "rate-limited" else percent), reset


def parse_opencode_go(body):
    """Reduce a Go usage body to its windows: the month, which the five-hour
    and weekly limits are shares of, as "weekly", the five hours as
    "session" and the week as "week". OpenCode's own client needs all three
    in a reply, and so does this. Like Kimi's, the reply says when the month
    resets, not how long it is, so it started a calendar month before.

    The five hours start with the first message after the last five ended,
    and until then the reply gives 0% and a reset five hours from when it
    was asked, as Codex does (see session_running()). The week is a
    calendar week and the month runs from the day Go was bought, so no
    message starts either."""
    usage = body.get("usage") if isinstance(body, dict) else None
    month = go_meter(usage, "monthly")
    return {"weekly": window_from(*month, month[1] - month_before(month[1])), "scoped": [],
            "session": window_from(*go_meter(usage, "rolling"), SESSION_SECONDS),
            "week": window_from(*go_meter(usage, "weekly"), WEEK_SECONDS)}


def opencode_usage():
    """Ask OpenCode for Go's limits. A 403 means the sign-in's organisation
    has no Go subscription, as OpenCode itself reads it."""
    token, organisation = opencode_sign_in(time.time())
    try:
        body = http_json(OPENCODE_GO_URL, {"Authorization": f"Bearer {token}", "x-opencode-org-id": organisation,
                                           "Accept": "application/json"})
    except CheckFailed as failure:
        if failure.status != 403:
            raise
        raise CheckFailed("the OpenCode account has no Go subscription", "not-subscribed",
                          failure.host, 403) from failure
    return parse_opencode_go(body)


# --- Antigravity -----------------------------------------------------------

# Google's quota summary can omit Gemini unless the request uses the hub
# client identity. The credit endpoint uses the desktop client identity.
ANTIGRAVITY_BASE_URL = "https://daily-cloudcode-pa.googleapis.com"
ANTIGRAVITY_QUOTA_URL = ANTIGRAVITY_BASE_URL + "/v1internal:retrieveUserQuotaSummary"
ANTIGRAVITY_LOAD_URL = ANTIGRAVITY_BASE_URL + "/v1internal:loadCodeAssist"
ANTIGRAVITY_QUOTA_USER_AGENT = "antigravity/hub/2.24.0 (aidev_client; os_type=linux; arch=x64; cl=963137146)"
ANTIGRAVITY_CREDIT_USER_AGENT = "antigravity/2.24.0 linux/amd64"
ANTIGRAVITY_HEADERS = {
    "Content-Type": "application/json",
    "Accept": "application/json",
    "Accept-Encoding": "gzip",
}
ANTIGRAVITY_GEMINI_DIR = Path(os.environ.get("GEMINI_DIR") or Path.home() / ".gemini")
ANTIGRAVITY_T3_DIR = Path.home() / ".t3" / "userdata" / "providers" / "antigravity"
ANTIGRAVITY_IDE_DBS = (
    CONFIG_HOME / "Antigravity" / "User" / "globalStorage" / "state.vscdb",
    Path.home() / ".antigravity" / "User" / "globalStorage" / "state.vscdb",
)
# Read-only lookup in the desktop keyring when secret-tool is present. Tests
# set this to False so they never touch the host's keyring.
ANTIGRAVITY_KEYRING = True
# zalando/go-keyring stores `agy`'s OAuth payload under service="gemini",
# username="antigravity" in the Freedesktop Secret Service; fall back to
# service="antigravity" for setups keyed by the product name.
ANTIGRAVITY_KEYRING_LOOKUPS = (
    ("service", "gemini", "username", "antigravity"),
    ("service", "antigravity"),
)
ANTIGRAVITY_GOOGLE_TOKEN = re.compile(r"ya29\.[A-Za-z0-9._-]{20,}")
ANTIGRAVITY_SIGNED_OUT = re.compile(
    r"not logged in|not signed in|logged out|unauthori[sz]ed|login required|no browser|agy acp --login",
    re.IGNORECASE,
)


def parse_antigravity_oauth(data, now):
    """Extract (access_token, identity, is_expired, refreshable) from a stored
    Antigravity OAuth JSON object, or None when it holds no usable token."""
    if not isinstance(data, dict):
        return None
    record = data.get("token") if isinstance(data.get("token"), dict) else data
    if not isinstance(record, dict):
        return None
    access = record.get("access_token") or record.get("accessToken") or record.get("apiKey")
    if not usable(access):
        return None
    refresh = record.get("refresh_token") or record.get("refreshToken")
    refresh = refresh if usable(refresh) else None
    raw_expiry = record.get("expiry", record.get("expires_at", record.get("expiresAt")))
    expiry = None
    if type(raw_expiry) in (int, float) and math.isfinite(raw_expiry):
        expiry = int(raw_expiry / 1000) if raw_expiry > 1e12 else int(raw_expiry)
    elif isinstance(raw_expiry, str):
        expiry = epoch_seconds(raw_expiry)
    is_expired = expiry is not None and expiry - now <= SIGN_IN_MARGIN
    identity = hashlib.sha256((refresh or access).encode()).hexdigest()
    return access, identity, is_expired, refresh is not None


def antigravity_file_credential(path, source, acp, now):
    try:
        data = read_json(path)
    except (OSError, ValueError):
        return None
    parsed = parse_antigravity_oauth(data, now)
    if parsed is None:
        return None
    access, identity, is_expired, refreshable = parsed
    return {"source": source, "token": access, "identity": identity, "expired": is_expired,
            "refreshable": refreshable, "acp": acp, "path": path}


def antigravity_keyring_credentials(now):
    """Read an Antigravity OAuth payload from the desktop Secret Service when
    secret-tool is available, without prompting or blocking."""
    if not ANTIGRAVITY_KEYRING or not os.environ.get("DBUS_SESSION_BUS_ADDRESS"):
        return []
    tool = shutil.which("secret-tool")
    if not tool:
        return []
    for query in ANTIGRAVITY_KEYRING_LOOKUPS:
        try:
            result = subprocess.run([tool, "lookup", *query], stdin=subprocess.DEVNULL,
                                    stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=2, check=False)
        except (OSError, subprocess.TimeoutExpired):
            return []
        if result.returncode != 0 or not result.stdout:
            continue
        text = result.stdout.decode("utf-8", "ignore").strip()
        if not text:
            continue
        with contextlib.suppress(ValueError):
            parsed = parse_antigravity_oauth(json.loads(text), now)
            if parsed is not None:
                access, identity, is_expired, refreshable = parsed
                return [{"source": "Antigravity's keyring sign-in", "token": access, "identity": identity,
                         "expired": is_expired, "refreshable": refreshable,
                         "acp": (ANTIGRAVITY_GEMINI_DIR, "antigravity-cli"), "path": None}]
        if usable(text) and text.startswith("ya29."):
            return [{"source": "Antigravity's keyring sign-in", "token": text,
                     "identity": hashlib.sha256(text.encode()).hexdigest(), "expired": False,
                     "refreshable": False, "acp": None, "path": None}]
    return []


def antigravity_ide_value(raw, now):
    """Parse one ItemTable value from Antigravity IDE's state.vscdb."""
    if not isinstance(raw, (str, bytes)):
        return None
    text = raw.decode("utf-8", "ignore") if isinstance(raw, bytes) else raw
    with contextlib.suppress(ValueError):
        parsed = parse_antigravity_oauth(json.loads(text), now)
        if parsed is not None:
            return parsed
    # Unified state sync values can be base64-encoded JSON or protobuf bytes.
    stripped = text.strip()
    if stripped and len(stripped) <= 65536:
        with contextlib.suppress(ValueError):
            decoded = base64.b64decode(stripped, validate=False)
            with contextlib.suppress(ValueError, UnicodeDecodeError):
                parsed = parse_antigravity_oauth(json.loads(decoded.decode("utf-8")), now)
                if parsed is not None:
                    return parsed
            match = ANTIGRAVITY_GOOGLE_TOKEN.search(decoded.decode("latin-1"))
            if match and usable(match.group(0)):
                token = match.group(0)
                return token, hashlib.sha256(token.encode()).hexdigest(), False, False
    return None


def antigravity_ide_credentials(now):
    """Read-only lookup in Antigravity IDE's SQLite state database."""
    if not sqlite3:
        return []
    found = []
    for database in ANTIGRAVITY_IDE_DBS:
        if not database.exists():
            continue
        try:
            connection = sqlite3.connect(database.as_uri() + "?mode=ro", uri=True, timeout=2)
            try:
                rows = connection.execute(
                    "SELECT key, value FROM ItemTable WHERE key IN "
                    "('antigravityAuthStatus', 'antigravityUnifiedStateSync.oauthToken')"
                ).fetchall()
            finally:
                connection.close()
        except sqlite3.Error:
            continue
        for _, value in rows:
            parsed = antigravity_ide_value(value, now)
            if parsed is not None:
                access, identity, is_expired, refreshable = parsed
                found.append({"source": "Antigravity IDE's sign-in", "token": access, "identity": identity,
                              "expired": is_expired, "refreshable": refreshable, "acp": None, "path": None})
    return found


def antigravity_t3_credentials(now):
    """Antigravity OAuth tokens stored by T3 Code, newest file first."""
    if not ANTIGRAVITY_T3_DIR.is_dir():
        return []
    paths = []
    for candidate in ANTIGRAVITY_T3_DIR.glob("*/antigravity-acp/antigravity-oauth-token"):
        with contextlib.suppress(OSError):
            paths.append((candidate.stat().st_mtime_ns, str(candidate), candidate))
    paths.sort(reverse=True)
    found = []
    for _, _, path in paths:
        acp = (path.parent.parent, path.parent.name)
        cred = antigravity_file_credential(path, "T3 Code's Antigravity sign-in", acp, now)
        if cred is not None:
            found.append(cred)
    return found


def antigravity_credentials(now):
    """Discover Antigravity OAuth credentials across the CLI, standalone app,
    OS keyring, Antigravity IDE and T3 Code, split into (fresh, expired)."""
    candidates = []
    static_files = (
        (ANTIGRAVITY_GEMINI_DIR / "antigravity-cli" / "antigravity-oauth-token",
         "Antigravity CLI's sign-in", (ANTIGRAVITY_GEMINI_DIR, "antigravity-cli")),
        (ANTIGRAVITY_GEMINI_DIR / "antigravity" / "antigravity-oauth-token",
         "Antigravity's sign-in", (ANTIGRAVITY_GEMINI_DIR, "antigravity")),
        (ANTIGRAVITY_GEMINI_DIR / "antigravity" / "jetski-standalone-oauth-token",
         "Antigravity's sign-in", None),
        (ANTIGRAVITY_GEMINI_DIR / "jetski-standalone-oauth-token",
         "Antigravity's sign-in", None),
    )
    for path, source, acp in static_files:
        if cred := antigravity_file_credential(path, source, acp, now):
            candidates.append(cred)
    candidates.extend(antigravity_keyring_credentials(now))
    candidates.extend(antigravity_ide_credentials(now))
    candidates.extend(antigravity_t3_credentials(now))
    fresh_list, expired_list, seen = [], [], set()
    for cred in candidates:
        key = (cred["token"], cred["acp"])
        if key in seen:
            continue
        seen.add(key)
        (expired_list if cred["expired"] else fresh_list).append(cred)
    return fresh_list, expired_list


def antigravity_fresh_token(now=None):
    """Return (token, identity) for the first unexpired Antigravity login, or
    None. Never triggers an OAuth renewal."""
    fresh_list, _ = antigravity_credentials(time.time() if now is None else now)
    if fresh_list:
        return fresh_list[0]["token"], fresh_list[0]["identity"]
    return None


def antigravity_acp_command(binary, acp):
    argv = [binary, "acp", "--stdio", "--disable-telemetry"]
    if acp is not None:
        gemini_dir, app_data_dir = acp
        argv.extend(["--gemini-dir", str(gemini_dir), "--app-data-dir", app_data_dir])
    return argv


def stop_process_group(proc):
    if proc.stdin:
        with contextlib.suppress(OSError):
            proc.stdin.close()
    with contextlib.suppress(ProcessLookupError, OSError):
        os.killpg(proc.pid, signal.SIGKILL)
    with contextlib.suppress(OSError):
        proc.wait(timeout=5)


# T3 Code and SSH sessions keep `agy`'s OAuth token in a per-directory file
# instead of the desktop keyring. Running `agy acp` against a file-backed
# token without telling it to stay in file storage lets compositeTokenStorage
# migrate the token into the keyring and delete the file, signing the owning
# tool out. Setting SSH_CONNECTION matches how T3 Code selects file storage,
# and dropping DBUS_SESSION_BUS_ADDRESS ensures it cannot reach the Secret
# Service even if that heuristic changes.
def antigravity_acp_environment(file_storage=False):
    env = cli_environment("GEMINI_DIR")
    if file_storage:
        env.pop("DBUS_SESSION_BUS_ADDRESS", None)
        env["SSH_CONNECTION"] = "127.0.0.1 0 127.0.0.1 0"
    return env


def antigravity_acp_start(binary, acp, file_storage=False):
    private_state_dir()
    WORK_DIR.mkdir(mode=0o700, exist_ok=True)
    return subprocess.Popen(
        antigravity_acp_command(binary, acp),
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        cwd=WORK_DIR, env=antigravity_acp_environment(file_storage=file_storage),
        text=True, start_new_session=True,
    )


def antigravity_acp_call(proc, req_id, method, params, deadline):
    """Send one JSON-RPC 2.0 request to `agy acp --stdio` and wait for its
    matching response, skipping notifications."""
    proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": req_id, "method": method, "params": params}) + "\n")
    proc.stdin.flush()
    for line in lines_until(proc.stdout, deadline):
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        if not isinstance(msg, dict) or msg.get("id") != req_id:
            continue
        if "error" in msg:
            err = msg["error"]
            if isinstance(err, dict):
                raise AppServerError(err.get("message") or str(err), err.get("code"))
            raise AppServerError(str(err))
        return msg.get("result")
    raise RuntimeError("agy acp closed before answering")


def antigravity_refresh(acp, file_storage=False):
    """Ask `agy acp --stdio` to silently renew an expired OAuth token via
    initialize + authenticate, sending no prompt and spending no quota."""
    binary, reason = cli_or_reason("antigravity")
    if reason or not binary:
        return False
    deadline = time.monotonic() + ANSWER_TIMEOUT
    try:
        proc = antigravity_acp_start(binary, acp, file_storage=file_storage)
    except OSError:
        return False
    try:
        antigravity_acp_call(proc, 1, "initialize", {
            "protocolVersion": 1, "clientCapabilities": {},
            "clientInfo": {"name": "ringside", "version": VERSION},
        }, deadline)
        antigravity_acp_call(proc, 2, "authenticate", {"methodId": "oauth-personal"}, deadline)
        return True
    except (OSError, TimeoutError, AppServerError, RuntimeError):
        return False
    finally:
        stop_process_group(proc)


def antigravity_reread(candidate, now):
    """Re-read a candidate's token after `agy acp` renewed it."""
    if candidate["path"] is not None:
        return antigravity_file_credential(candidate["path"], candidate["source"], candidate["acp"], now)
    for item in antigravity_keyring_credentials(now):
        if item["acp"] == candidate["acp"]:
            return item
    return None


def antigravity_group_info(group, buckets):
    ids = [str(bucket.get("bucketId") or "").casefold() for bucket in buckets]
    display = group.get("displayName") if isinstance(group.get("displayName"), str) else ""
    folded = display.strip().casefold()
    gemini_ids = {bid for bid in ids if bid.startswith("gemini-")}
    if gemini_ids.intersection(("gemini-weekly", "gemini-7d", "gemini-5h")) or not gemini_ids and folded in ("gemini", "gemini models"):
        return "gemini", "Gemini"
    if any(bid.startswith("3p-") for bid in ids) or ("claude" in folded and "gpt" in folded):
        return "3p", "Claude & GPT"
    # Separately metered Gemini models do not share the two tracked quotas.
    if gemini_ids or "gemini" in folded:
        return "", ""
    name = display.strip()
    if name:
        return name.casefold(), name
    first = next((bid.split("-", 1)[0] for bid in ids if bid), "")
    return (first, first) if first else ("", "")


def antigravity_bucket_kind(bucket):
    span = str(bucket.get("window") or "").strip().casefold()
    bid = str(bucket.get("bucketId") or "").strip().casefold()
    if span in ("weekly", "week", "7d") or bid.endswith("-weekly") or bid.endswith("-7d"):
        return "week", WEEK_SECONDS
    if span in ("5h", "five_hour", "session") or bid.endswith("-5h"):
        return "session", SESSION_SECONDS
    return None, None


def parse_antigravity(body):
    """Read a v1internal:retrieveUserQuotaSummary reply.

    Antigravity tracks separate rolling weekly and 5-hour quotas for Gemini
    Models and Claude and GPT models. Gemini's weekly quota becomes "weekly"
    (the outer ring), Gemini's 5-hour quota becomes "session", Claude & GPT's
    weekly quota becomes a scoped limit (drawn on the inner ring), and
    Claude & GPT's 5-hour quota goes into "extraSessions" for the popup bars
    and dual-group session starter. Each slot is independent, so an omitted
    Gemini week never inherits another model or period's quota."""
    groups = body.get("groups") if isinstance(body, dict) else None
    if not isinstance(groups, list):
        raise RuntimeError("no quota groups in Antigravity reply")
    reading = {"scoped": []}
    extra_sessions = []
    for group in groups:
        if not isinstance(group, dict):
            continue
        raw_buckets = group.get("buckets")
        if not isinstance(raw_buckets, list):
            continue
        buckets = [bucket for bucket in raw_buckets if isinstance(bucket, dict) and bucket.get("disabled") is not True]
        if not buckets:
            continue
        key, label = antigravity_group_info(group, buckets)
        if not label:
            continue
        week_win, week_id = None, ""
        session_win, session_id = None, ""
        for bucket in buckets:
            kind, length = antigravity_bucket_kind(bucket)
            if kind is None:
                continue
            rem = bucket.get("remainingFraction")
            if not finite_share(rem) or not 0 <= rem <= 1:
                continue
            reset = epoch_seconds(bucket.get("resetTime"))
            if reset is None:
                continue
            win = window_from((1.0 - rem) * 100.0, reset, length)
            bid = bucket.get("bucketId") if isinstance(bucket.get("bucketId"), str) else ""
            if kind == "week" and week_win is None:
                week_win = win
                week_id = bid or f"{key}-weekly"
            elif kind == "session" and session_win is None:
                session_win = win
                session_id = bid or f"{key}-5h"
        if key == "gemini":
            if week_win is not None:
                reading.setdefault("weekly", {**week_win, "label": label})
            if session_win is not None:
                reading.setdefault("session", {**session_win, "label": label})
        else:
            if week_win is not None:
                reading["scoped"].append({"id": week_id, "label": label, **week_win})
            if session_win is not None:
                extra_sessions.append({"id": session_id, "label": label, **session_win})
    if extra_sessions:
        reading["extraSessions"] = extra_sessions
    if not any(reading.values()):
        raise RuntimeError("no quota windows in Antigravity reply")
    return reading


def antigravity_usage():
    """Ask Antigravity with each discovered credential in turn. When a token's
    1-hour access token has expired and `agy` is available, renew it silently
    via `agy acp --stdio` (sending no prompt) and retry once."""
    now = time.time()
    fresh_list, expired_list = antigravity_credentials(now)
    if not fresh_list and not expired_list:
        raise SignedOut()

    def query(candidate):
        event("debug", "antigravity", "credential", source=candidate["source"])
        body = http_json(ANTIGRAVITY_QUOTA_URL,
                         {**ANTIGRAVITY_HEADERS, "User-Agent": ANTIGRAVITY_QUOTA_USER_AGENT,
                          "Authorization": f"Bearer {candidate['token']}"}, {})
        context = CREDITS_CONTEXT.get()
        if context is not None:
            context["observed"]["antigravity"] = {"token": candidate["token"], "identity": candidate["identity"]}
        return parse_antigravity(body)

    tried_refresh = set()
    had_expired = bool(expired_list)

    for candidate in fresh_list:
        try:
            return query(candidate)
        except SignedOut:
            acp = candidate["acp"]
            file_storage = candidate["path"] is not None
            key = (acp, file_storage)
            if acp is not None and candidate["refreshable"] and key not in tried_refresh:
                tried_refresh.add(key)
                if antigravity_refresh(acp, file_storage=file_storage):
                    renewed = antigravity_reread(candidate, time.time())
                    if renewed and not renewed["expired"]:
                        event("debug", "antigravity", "renewed", product=PRODUCTS["antigravity"])
                        with contextlib.suppress(SignedOut):
                            return query(renewed)
                had_expired = True

    for candidate in expired_list:
        acp = candidate["acp"]
        file_storage = candidate["path"] is not None
        key = (acp, file_storage)
        if acp is None or not candidate["refreshable"] or key in tried_refresh:
            continue
        tried_refresh.add(key)
        if not antigravity_refresh(acp, file_storage=file_storage):
            continue
        renewed = antigravity_reread(candidate, time.time())
        if renewed and not renewed["expired"]:
            event("debug", "antigravity", "renewed", product=PRODUCTS["antigravity"])
            with contextlib.suppress(SignedOut):
                return query(renewed)

    if had_expired:
        raise CheckFailed("Antigravity's sign-in has expired; open Antigravity to renew it", "expired")
    raise SignedOut()


# --- prepaid credits -------------------------------------------------------


def credential_digest(path):
    try:
        return hashlib.sha256(path.read_bytes()).hexdigest()
    except OSError:
        return None


def claude_credit_identity():
    """Bind a balance to both CLI account and credential generation."""
    folder = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
    primary = folder / ".claude.json" if os.environ.get("CLAUDE_CONFIG_DIR") else Path.home() / ".claude.json"
    legacy = folder / ".config.json"
    path = primary
    try:
        info = legacy.stat()
        if stat.S_ISREG(info.st_mode) and (info.st_size > 0 or info.st_mode & 0o222 and not primary.exists()):
            path = legacy
    except OSError:
        pass
    try:
        config = read_json(path)
        account = config.get("oauthAccount") if isinstance(config, dict) else None
        if not isinstance(account, dict):
            return None
        account_id = str(uuid.UUID(account["accountUuid"]))
        org = str(uuid.UUID(account["organizationUuid"]))
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return None
    digest = credential_digest(CLAUDE_CREDENTIALS)
    if digest:
        identity = hashlib.sha256((account_id + org + digest).encode()).hexdigest()
        return identity, org
    return None


def parse_claude_credits(body):
    if not isinstance(body, dict):
        raise ValueError("invalid credits")
    amount, currency = body.get("amount"), body.get("currency")
    if not finite_share(amount) or amount < 0 or not isinstance(currency, str) or not re.fullmatch(r"[A-Z]{3}", currency):
        raise ValueError("invalid credits")
    # Claude Code's shipped formatter uses whole units for these three,
    # hundredths for every other currency; the endpoint does not give a scale.
    precision = 0 if currency in ("JPY", "KRW", "VND") else 2
    return {"amount": amount / (100 if precision else 1), "currency": currency, "precision": precision} if amount else None


def claude_prepaid_request(org, authorization):
    return CLAUDE_OAUTH_URL + "/organizations/" + org + "/prepaid/credits", {
        "Authorization": authorization, "Content-Type": "application/json",
        "anthropic-version": "2023-06-01", "anthropic-client-platform": "claude_code_cli",
        "x-organization-uuid": org,
    }


def codex_credit_limit(raw):
    if not isinstance(raw, dict):
        return {}
    by_id = raw.get("rateLimitsByLimitId")
    limit = (by_id.get("codex") if isinstance(by_id, dict) else None) or raw.get("rateLimits")
    return limit if isinstance(limit, dict) else {}


def parse_codex_credits(raw, *, backend=False):
    credits = (raw if backend else codex_credit_limit(raw)).get("credits")
    if not isinstance(credits, dict):
        return "unavailable", None
    enabled = credits.get("has_credits", credits.get("hasCredits"))
    if enabled is False:
        return "disabled", None
    if enabled is not True or type(credits.get("unlimited")) is not bool:
        raise ValueError("invalid credits")
    if credits["unlimited"]:
        return "ok", None
    value = credits.get("balance")
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", value):
        raise ValueError("invalid credits")
    amount = float(value)
    if not math.isfinite(amount):
        raise ValueError("invalid credits")
    return "ok", {"amount": amount, "currency": "", "precision": 2} if amount else None


# The currency to assume for a Kimi balance when the reply doesn't name one,
# by the account's region. Kimi prices its China plans in RMB.
KIMI_CURRENCIES = {"global": "USD", "china": "CNY"}


def kimi_units(value):
    """Return a Kimi wallet amount as an int, or None if it isn't a whole,
    non-negative number. Kimi sometimes sends these as strings."""
    if type(value) is int and value >= 0:
        return value
    if isinstance(value, str) and re.fullmatch(r"[0-9]{1,30}", value):
        return int(value)
    return None


def parse_kimi_credits(raw, region):
    """Return Kimi's Extra Usage balance from the "boosterWallet" in its
    usage reply, read the way Kimi Code reads it.

    A wallet that has ever been topped up has a balance of type "BOOSTER".
    Its amounts are in millionths of a cent, and a missing "amountLeft"
    means nothing is left. The reply names the currency only alongside a
    monthly spending cap or this month's spending; otherwise the account's
    region decides it."""
    wallet = raw.get("boosterWallet") if isinstance(raw, dict) else None
    balance = wallet.get("balance") if isinstance(wallet, dict) else None
    if not isinstance(balance, dict) or balance.get("type") != "BOOSTER":
        return "unavailable", None
    total, left = kimi_units(balance.get("amount")), kimi_units(balance.get("amountLeft", 0))
    if total is None or left is None:
        raise ValueError("invalid credits")
    if total <= 0:
        return "unavailable", None
    named = [part.get("currency") for part in (wallet.get("monthlyChargeLimit"), wallet.get("monthlyUsed")) if isinstance(part, dict)]
    currency = next((c for c in named if isinstance(c, str) and re.fullmatch(r"[A-Z]{3}", c)), KIMI_CURRENCIES[region])
    # Rounded to whole cents with halves going up, and any fraction of a cent
    # shown as one cent, as Kimi Code shows it. Python's round() would send
    # halves to the even cent instead.
    cents = max(1, (left + 500_000) // 1_000_000) if left > 0 else 0
    return "ok", {"amount": cents / 100, "currency": currency, "precision": 2} if cents else None


def parse_antigravity_credits(body):
    """Return Antigravity's AI Credits balance from v1internal:loadCodeAssist.

    The paid tier carries availableCredits entries; GOOGLE_ONE_AI holds the
    integer creditAmount (omitted in proto3 JSON when 0)."""
    if not isinstance(body, dict):
        raise ValueError("invalid credits")
    paid = body.get("paidTier")
    credits = paid.get("availableCredits") if isinstance(paid, dict) else body.get("availableCredits")
    if not isinstance(credits, list):
        return "unavailable", None
    matched = [row for row in credits if isinstance(row, dict) and row.get("creditType") == "GOOGLE_ONE_AI"]
    if not matched:
        return ("ok", None) if isinstance(paid, dict) else ("unavailable", None)
    total = 0
    for row in matched:
        raw = row.get("creditAmount", 0)
        if type(raw) is int and raw >= 0:
            total += raw
        elif isinstance(raw, str) and re.fullmatch(r"[0-9]{1,18}", raw):
            total += int(raw)
        else:
            raise ValueError("invalid credits")
    return "ok", {"amount": total, "currency": "", "precision": 0} if total > 0 else None


def credit_snapshot(name, record, observed=None):
    """Return what ties a balance to the login it was read with. For Claude
    that's (identity, organisation); for Codex, the digest of its login
    file. For Antigravity it's the digest of the active credential's refresh
    or access token. For Kimi it's the digest of the credential this run's
    usage check used or, in a run that didn't check, of the credential the
    balance was last read with."""
    if name == "claude":
        return claude_credit_identity()
    if name == "codex":
        return credential_digest(CODEX_AUTH)
    if name == "antigravity":
        if (observed or {}).get("identity"):
            return observed["identity"]
        fresh_token = antigravity_fresh_token()
        return fresh_token[1] if fresh_token else (record if isinstance(record, dict) else {}).get("identity")
    return (observed or {}).get("identity") or (record if isinstance(record, dict) else {}).get("identity")


def anthropic_hold(cache, now):
    at = cache.get("_anthropicHold")
    return max(0, at - now) if type(at) is int else 0


def antigravity_hold(cache, now):
    at = cache.get("_antigravityHold")
    return max(0, at - now) if type(at) is int else 0


def credits_report(record):
    balance = record.get("balance")
    if not (isinstance(balance, dict) and finite_share(balance.get("amount")) and balance["amount"] > 0
            and type(balance.get("precision")) is int and balance["precision"] in (0, 2)
            and isinstance(balance.get("currency"), str) and (
                balance["currency"] == "" or re.fullmatch(r"[A-Z]{3}", balance["currency"]))):
        balance = None
    elif balance:
        balance = {key: balance[key] for key in ("amount", "currency", "precision")}
    status = record.get("status")
    reason = record.get("reason")
    return {"status": status if status in ("ok", "disabled", "unavailable", "error") else "unavailable",
            "balance": balance, "spent": status == "ok" and balance is not None and record.get("spent") is True,
            "fetchedAt": record.get("fetchedAt") if type(record.get("fetchedAt")) is int else None,
            "retryAt": record.get("retryAt") if type(record.get("retryAt")) is int else None,
            "reason": reason if reason in ("offline", "timeout", "server", "rate-limited", "signed-out", "other") else None}


def credits_spent(record, balance):
    previous = credits_report(record)["balance"]
    return bool(previous and balance and previous["currency"] == balance["currency"]
                and previous["precision"] == balance["precision"] and balance["amount"] < previous["amount"])


def collect_credits(cache, providers, now, started):
    """Update each eligible provider's balance and add it to its report.
    now is when the run began, and started is the same moment by
    time.monotonic(). The next read is due CREDITS_INTERVAL after now, so the
    widget's next run reads it again. When a balance or a refusal actually
    came is now plus the time since started."""
    context = CREDITS_CONTEXT.get()
    if context is None:
        return False
    before = json.dumps(cache, sort_keys=True)
    records = cache.get("_credits")
    if not isinstance(records, dict):
        records = {}
    records = {name: dict(record) for name, record in records.items() if isinstance(record, dict)}
    for record in records.values():
        if type(record.get("retryAt")) is not int:
            record.pop("retryAt", None)
    # Remember an explicit provider refusal even when a caller does not ask
    # for credits, so another widget cannot retry a disabled balance.
    for name, observed in context["observed"].items():
        raw = observed.get("raw")
        if name == "claude":
            extra = raw.get("extra_usage") if isinstance(raw, dict) else None
            enabled = extra.get("is_enabled") if isinstance(extra, dict) else None
        elif name != "codex":
            # Kimi's reply has no on/off switch for Extra Usage that Ringside
            # can rely on.
            continue
        else:
            limit = codex_credit_limit(raw)
            extra = limit.get("credits") if isinstance(limit, dict) else None
            enabled = extra.get("hasCredits") if isinstance(extra, dict) else None
        if type(enabled) is bool:
            record = records.setdefault(name, {})
            record["enabled"] = enabled
            if not enabled:
                # This newer provider refusal replaces any account's old balance;
                # retaining its old identity would discard the refusal on eligibility.
                record.pop("identity", None)
                record.update(status="disabled", balance=None, fetchedAt=now, reason=None, spent=False)
    for name in context["eligible"] & providers.keys():
        record = records.setdefault(name, {})
        observed = context["observed"].get(name, {})
        snapshot = credit_snapshot(name, record, observed)
        identity = snapshot[0] if name == "claude" and snapshot else snapshot
        if not identity or record.get("identity") != identity:
            # Retain the attempt deadline across login changes and missing files.
            keep_enabled = "identity" not in record or bool(observed)
            record = records[name] = {key: record[key] for key in ("retryAt", "enabled")
                                      if key in record and (key != "enabled" or keep_enabled)}
            if identity:
                record["identity"] = identity
        if not identity:
            record.update(status="unavailable", balance=None, fetchedAt=None, reason="signed-out")
        elif record.get("enabled") is False:
            record.update(status="disabled", balance=None, fetchedAt=None, reason=None)
        elif name in ("codex", "kimi"):
            if observed:
                if observed.get("identity") != identity:
                    record.update(status="unavailable", balance=None, fetchedAt=None, reason="signed-out")
                else:
                    try:
                        status, balance = (parse_codex_credits(observed["raw"]) if name == "codex"
                                           else parse_kimi_credits(observed["raw"], observed["region"]))
                        record.update(status=status, balance=balance, spent=credits_spent(record, balance),
                                      fetchedAt=now, retryAt=None, reason=None)
                    except (ValueError, TypeError, AttributeError, OverflowError):
                        record.update(status="error", reason="other")
            elif providers[name].get("status") != "ok":
                reason = "signed-out" if providers[name].get("status") == "signed_out" else providers[name].get("reason", "other")
                record.update(status="error", reason=reason, retryAt=providers[name].get("retryAt"))
        elif name == "antigravity":
            wait = max(antigravity_hold(cache, now), held(cache.get(name), now, PROGRAMS.get(name, "")))
            if wait:
                record.update(status="error", retryAt=max(record.get("retryAt") or 0, now + wait),
                              reason="rate-limited" if antigravity_hold(cache, now) or cache.get(name, {}).get("status") == "rate_limited" else "other")
            elif now >= (record.get("retryAt") or 0):
                record["retryAt"] = now + CREDITS_INTERVAL
                cache["_credits"] = records
                write_private(CACHE_FILE, cache)
                try:
                    token = observed.get("token")
                    if not token:
                        fresh_token = antigravity_fresh_token()
                        if not fresh_token or fresh_token[1] != identity:
                            raise SignedOut()
                        token = fresh_token[0]
                    body = http_json(ANTIGRAVITY_LOAD_URL,
                                     {**ANTIGRAVITY_HEADERS, "User-Agent": ANTIGRAVITY_CREDIT_USER_AGENT,
                                      "Authorization": f"Bearer {token}"},
                                     {"metadata": {"ideType": "ANTIGRAVITY"}},
                                     timeout=CREDITS_TIMEOUT, redirects=False, max_bytes=65536)
                    status, balance = parse_antigravity_credits(body)
                    record.update(status=status, balance=balance,
                                  spent=credits_spent(record, balance) if status == "ok" else False,
                                  fetchedAt=now + int(time.monotonic() - started), reason=None)
                except RateLimited as err:
                    response_at = now + math.ceil(time.monotonic() - started)
                    cache["_antigravityHold"] = response_at + max(CREDITS_INTERVAL, err.retry_after)
                    record.update(status="error", retryAt=cache["_antigravityHold"], reason="rate-limited")
                except SignedOut:
                    record.update(status="error", reason="signed-out")
                except Exception as err:  # noqa: BLE001 - no response text leaves this path
                    reason = getattr(err, "reason", "other")
                    record.update(status="error", reason=reason if reason in ("offline", "timeout", "server") else "other")
                    if getattr(err, "status", None) == 403:
                        record["retryAt"] = now + math.ceil(time.monotonic() - started) + 3600
        else:
            wait = max(anthropic_hold(cache, now), held(cache.get(name), now, PROGRAMS.get(name, "")))
            if wait:
                record.update(status="error", retryAt=max(record.get("retryAt") or 0, now + wait),
                              reason="rate-limited" if anthropic_hold(cache, now) or cache.get(name, {}).get("status") == "rate_limited" else "other")
            elif now >= (record.get("retryAt") or 0):
                # The deadline is persisted before the GET so interruption does
                # not turn a restart into another attempt.
                record["retryAt"] = now + CREDITS_INTERVAL
                cache["_credits"] = records
                write_private(CACHE_FILE, cache)
                try:
                    oauth = read_oauth(CLAUDE_CREDENTIALS)
                    if expired(oauth, 0):
                        raise SignedOut()
                    token = observed.get("token") or oauth["accessToken"]
                    if token != oauth["accessToken"] or claude_credit_identity() != snapshot:
                        raise SignedOut()
                    body = http_json(*claude_prepaid_request(snapshot[1], "Bearer " + token),
                                     timeout=CREDITS_TIMEOUT, redirects=False, max_bytes=65536)
                    balance = parse_claude_credits(body)
                    record.update(status="ok", balance=balance, spent=credits_spent(record, balance),
                                  fetchedAt=now + int(time.monotonic() - started), reason=None)
                except RateLimited as err:
                    response_at = now + math.ceil(time.monotonic() - started)
                    cache["_anthropicHold"] = response_at + max(CREDITS_INTERVAL, err.retry_after)
                    record.update(status="error", retryAt=cache["_anthropicHold"], reason="rate-limited")
                except SignedOut:
                    record.update(status="error", reason="signed-out")
                except Exception as err:  # noqa: BLE001 - no response text leaves this path
                    reason = getattr(err, "reason", "other")
                    record.update(status="error", reason=reason if reason in ("offline", "timeout", "server") else "other")
                    if getattr(err, "status", None) == 403:
                        record["retryAt"] = now + math.ceil(time.monotonic() - started) + 3600
                if claude_credit_identity() != snapshot:
                    record = records[name] = {"status": "unavailable", "balance": None, "fetchedAt": None,
                                             "retryAt": record["retryAt"], "reason": "signed-out"}
        if record.get("status") != "ok":
            record["spent"] = False
        # Copy the base entry before adding report-only fields to a cache hit.
        providers[name] = dict(providers[name], credits=credits_report(record))
    if records:
        cache["_credits"] = records
    return json.dumps(cache, sort_keys=True) != before


# --- shared ----------------------------------------------------------------


def finite_share(value):
    """Whether a reply's share is a number a window can be read from. The
    starter acts on the weekly and session shares, so each parser rejects
    one that is missing, a string, or a float with no value: 1e999 is valid
    JSON and parses to infinity, which clamp_percent would read as 0%."""
    return type(value) in (int, float) and math.isfinite(value)


def clamp_percent(value):
    """A reply's share as a whole percent, 0 to 100, rounded half up as the
    widget rounds; anything that isn't a finite number reads as 0. Only a
    scoped window, which is shown and never acted on, takes that path: see
    finite_share."""
    try:
        number = float(value)
    except (TypeError, ValueError):
        return 0
    if not math.isfinite(number):
        return 0
    return max(0, min(100, math.floor(number + 0.5)))


def epoch_seconds(value):
    """Accept epoch seconds or an ISO-8601 timestamp; None when unparseable."""
    if value is None or isinstance(value, bool):
        return None
    if isinstance(value, (int, float)):
        return int(value) if math.isfinite(value) else None
    try:
        text = re.sub(r"(\.\d{6})\d+", r"\1", str(value).replace("Z", "+00:00"))
        stamp = datetime.fromisoformat(text)
    except ValueError:
        return None
    if stamp.tzinfo is None:
        stamp = stamp.replace(tzinfo=timezone.utc)
    return int(stamp.timestamp())


def window_from(percent, resets_at, seconds):
    return {"percent": clamp_percent(percent), "exhausted": finite_share(percent) and percent >= 100,
            "resetsAt": epoch_seconds(resets_at), "windowSeconds": seconds}


def windows(entry):
    """An entry's weekly window followed by its scoped ones."""
    if entry.get("weekly"):
        yield entry["weekly"]
    yield from entry.get("scoped") or []


def poll(fetch, *, initial=False):
    try:
        report = fetch()
    except SignedOut:
        return {"status": "signed_out"}
    except RateLimited as err:
        return {"status": "rate_limited", "retryAfter": err.retry_after, "message": str(err),
                "reason": "rate-limited", "host": err.host}
    except RuntimeError as err:
        report = {"status": "error", "message": str(err) or "error",
                  "reason": getattr(err, "reason", "other"), "host": getattr(err, "host", "")}
        # For the journal only: hold() leaves it out of the cache.
        if getattr(err, "status", None) is not None:
            report["httpStatus"] = err.status
        if initial and getattr(err, "retryable", False):
            report["_retryable"] = True
        return report
    except Exception as err:  # noqa: BLE001 - every failure becomes a status
        # Anything else could carry request details, a token among them, so
        # only its type is reported.
        return {"status": "error", "message": f"unexpected {err.__class__.__name__}", "reason": "other", "host": ""}
    report["status"] = "ok"
    return report


def locked():
    """Hold usage.lock until the block ends, waiting up to LOCK_WAIT seconds
    for another run to finish.

    Python opens the descriptor non-inheritable, so a process the Codex CLI
    leaves behind cannot keep holding the lock after this run exits.
    """
    CACHE_DIR.mkdir(mode=0o700, parents=True, exist_ok=True)
    return flocked(LOCK_FILE)


@contextlib.contextmanager
def flocked(path):
    """Hold an exclusive lock on path until the block ends, waiting up to
    LOCK_WAIT seconds for it."""
    fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        deadline = time.monotonic() + LOCK_WAIT
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise Busy() from None
                time.sleep(0.2)
        yield
    finally:
        os.close(fd)


def write_private(path, data):
    """Replace path with data as JSON in one step, readable only by the user."""
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.stem}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise


def read_cache():
    try:
        data = read_json(CACHE_FILE)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def well_formed(window, scoped=False):
    """A cached window as window_from() writes one, its length included."""
    return (isinstance(window, dict) and type(window.get("percent")) is int
            and (window.get("resetsAt") is None or type(window.get("resetsAt")) is int)
            and type(window.get("windowSeconds")) is int
            and (not scoped or isinstance(window.get("id"), str)))


# The windows besides "weekly" that a provider's every reading carries. A
# cached reading without them was taken by an older Ringside, and is taken
# again rather than read as a plan without them.
ALWAYS = {"opencode": ("session", "week")}


def fresh(entry, now, name):
    """The provider's cached reading, if young enough to report again.
    Anything malformed in the cache reads as no reading."""
    if not isinstance(entry, dict) or entry.get("status") != "ok":
        return False
    weekly = entry.get("weekly")
    valid_weekly = well_formed(weekly)
    if name == "antigravity":
        # Older caches could store a different model or period in "weekly".
        valid_weekly = (valid_weekly and weekly.get("label") == "Gemini" and weekly["windowSeconds"] == WEEK_SECONDS
                        or "weekly" not in entry and bool(entry.get("session") or entry.get("scoped") or entry.get("extraSessions")))
    return (valid_weekly
            and type(entry.get("fetchedAt")) is int and 0 <= now - entry["fetchedAt"] < CACHE_TTL
            and isinstance(entry.get("scoped", []), list)
            and isinstance(entry.get("extraSessions", []), list)
            and all(entry.get(key) is None or well_formed(entry[key]) for key in ("session", "week"))
            and all(well_formed(entry.get(key)) for key in ALWAYS.get(name, ()))
            and all(well_formed(w, scoped=True) for w in entry.get("scoped", []))
            and all(well_formed(w, scoped=True) for w in entry.get("extraSessions", []))
            and ("bankedResets" not in entry or banked_resets_well_formed(entry["bankedResets"])))


def banked_resets_well_formed(banked):
    """Whether a cached "bankedResets" has the shape
    claude_banked_resets() and codex_banked_resets() return."""
    return (isinstance(banked, dict) and type(banked.get("count")) is int and banked["count"] > 0
            and isinstance(banked.get("expires"), list) and len(banked["expires"]) <= banked["count"]
            and all(type(epoch) is int for epoch in banked["expires"]))


# Failures that depend on which program was run.
PROGRAM_REASONS = ("not-installed", "program")
# Failures that never got an answer from the provider. Their hold is
# Ringside's own, not one the provider asked for, so --retry-providers may
# skip it.
CONNECTION_REASONS = ("offline", "timeout")


def held(entry, now, chosen):
    """Seconds left before a provider whose last poll failed is polled again,
    or 0. Never more than the hold's own length, should the clock have stepped
    back. A program that couldn't be found or run holds back only the
    program chosen then (chosen being the one chosen now), so choosing
    another checks it at once. Anything malformed in the cache reads as no
    hold."""
    if not (isinstance(entry, dict) and entry.get("status") in ("error", "signed_out", "rate_limited")
            and type(entry.get("heldUntil")) is int and type(entry.get("holdSeconds")) is int
            and (entry["status"] != "error" or isinstance(entry.get("message"), str))):
        return 0
    if entry.get("reason") in PROGRAM_REASONS and entry.get("program", "") != chosen:
        return 0
    return max(0, min(entry["heldUntil"] - now, entry["holdSeconds"], HOLD_MAX))


def hold(report, now, chosen):
    """The cache entry that stands in for a failed poll: five minutes, or as
    long as a rate-limit reply asked if that is longer, up to HOLD_MAX. A
    failure of the program keeps the one chosen, for held()."""
    length = CACHE_TTL
    if report["status"] == "rate_limited":
        length = min(max(CACHE_TTL, report["retryAfter"]), HOLD_MAX)
    entry = {"status": report["status"], "heldUntil": now + length, "holdSeconds": length}
    if report["status"] == "error":
        entry["message"] = report["message"]
    if report["status"] != "signed_out":
        entry["reason"], entry["host"] = report["reason"], report["host"]
    if entry.get("reason") in PROGRAM_REASONS:
        entry["program"] = chosen
    return entry


def replay(entry, wait, now):
    """What a held entry reports at now with wait seconds of its hold left.
    A hold cached before failures carried a reason has none to give."""
    if entry["status"] == "signed_out":
        return {"status": "signed_out"}
    reason = entry.get("reason") if isinstance(entry.get("reason"), str) else "other"
    host = entry.get("host") if isinstance(entry.get("host"), str) else ""
    failure = {"reason": reason, "host": host, "retryAt": now + wait}
    if entry["status"] == "rate_limited":
        return {"status": "rate_limited", "retryAfter": wait, "message": rate_limited_message(wait), **failure}
    return {"status": "error", "message": entry["message"], **failure}


def proxy_options(args):
    names = set(args.providers).intersection(PROXY_PROVIDERS).difference(args.direct_providers)
    if not names:
        return None
    config = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    key = args.proxy_key_file or str(config / "cliproxyapi" / "management.key")
    auto_discovery = args.proxy_auto and not (args.proxy_url or args.proxy_key_file)
    if not (args.proxy_url or args.proxy_key_file or Path(key).exists() or auto_discovery):
        return None
    return names, args.proxy_url or PROXY_URL, key, args.proxy_kimi_region, auto_discovery


def proxy_backend():
    # usage.py also runs by path, including callers that load it with their
    # own import spec. Resolve the installed sibling independently of sys.path.
    name = "ringside_usage_proxy"
    if name not in sys.modules:
        spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name("usage_proxy.py"))
        module = importlib.util.module_from_spec(spec)
        sys.modules[name] = module
        spec.loader.exec_module(module)
    return sys.modules[name]


def proxy_client(url, key):
    return proxy_backend().Client(url, key, claude_usage_url=CLAUDE_USAGE_URL + CLAUDE_USAGE_QUERY,
                                  claude_profile_url=CLAUDE_OAUTH_URL + "/profile", claude_headers=CLAUDE_READ_HEADERS,
                                  kimi_usage_urls=KIMI_USAGE_URLS, antigravity_usage_url=ANTIGRAVITY_QUOTA_URL,
                                  antigravity_load_url=ANTIGRAVITY_LOAD_URL,
                                  antigravity_quota_headers={"Content-Type": "application/json",
                                                             "User-Agent": ANTIGRAVITY_QUOTA_USER_AGENT},
                                  antigravity_credit_headers={"Content-Type": "application/json",
                                                              "User-Agent": ANTIGRAVITY_CREDIT_USER_AGENT})


def read_proxy_cache():
    try:
        cache = read_json(CACHE_DIR / "usage-proxy.json")
    except (OSError, ValueError):
        return {}
    return cache if isinstance(cache, dict) else {}


def write_proxy_cache(cache):
    scopes = [(key, state) for key, state in cache.items() if key != "_starterPaused"]
    result = dict(scopes[-8:])
    if paused := proxy_paused_starters(cache):
        result["_starterPaused"] = sorted(paused)
    write_private(CACHE_DIR / "usage-proxy.json", result)


def proxy_paused_starters(cache):
    names = cache.get("_starterPaused")
    return {name for name in STARTERS if isinstance(names, list) and name in names}


def proxy_failure(reason, finished, retry_after=None):
    delay = min(max(CACHE_TTL, retry_after or 0), HOLD_MAX)
    return {"reason": reason, "retryAt": finished + delay, "delay": delay}


def proxy_wait(error, now):
    if not isinstance(error, dict) or any(type(error.get(key)) is not int for key in ("retryAt", "delay")):
        return 0
    error["retryAt"] = min(error["retryAt"], now + error["delay"])
    return max(0, error["retryAt"] - now)


def proxy_recent(at, now):
    return type(at) is int and 0 <= now - at < CACHE_TTL


def proxy_clock(record, key, now):
    if type(record.get(key)) is int and record[key] > now:
        record[key] = now


def proxy_reading_extras(name, body, region, now, eligible):
    extras = {}
    if name == "claude":
        if banked := claude_banked_resets(body.get("cedar_ember"), now):
            extras["bankedResets"] = banked
        extra_usage = body.get("extra_usage")
        if isinstance(extra_usage, dict) and type(enabled := extra_usage.get("is_enabled")) is bool:
            extras["_creditsEnabled"] = enabled
        return extras
    if name == "antigravity":
        return extras

    if name == "codex":
        summary = body.get("rate_limit_reset_credits", body.get("rateLimitResetCredits"))
        if banked := codex_banked_resets(summary):
            extras["bankedResets"] = banked
        credits = body.get("credits")
        if isinstance(credits, dict) and credits.get("has_credits", credits.get("hasCredits")) is False:
            extras["_credit"] = "disabled", None
    if name in eligible:
        try:
            extras["_credit"] = (parse_codex_credits(body, backend=True) if name == "codex"
                                 else parse_kimi_credits(body, region))
        except (ValueError, TypeError, OverflowError):
            extras["_credit"] = "error", None
    return extras


def proxy_credit_reason(reason):
    if reason in ("upstream-auth", "management-auth"):
        return "signed-out"
    if reason == "management-rate-limited":
        return "rate-limited"
    return reason if reason in ("offline", "timeout", "server", "rate-limited") else "other"


def proxy_store_credit(record, status, balance, now, reason=None):
    if status == "error":
        previous = record.get("credits")
        if reason != "signed-out" and isinstance(previous, dict):
            balance, now = previous.get("balance"), previous.get("fetchedAt")
        else:
            now = None
    record["credits"] = {"status": status, "balance": balance, "fetchedAt": now, "reason": reason}


def proxy_read_members(backend, client, work, now, started, deadline, region, eligible):
    """Read a first account before fan-out to detect a rejected or limited
    management request. Every in-flight request shares the discovery deadline."""
    stop = threading.Event()

    def extras(name, body, selected_region, observed):
        return proxy_reading_extras(name, body, selected_region, observed, eligible)

    def read(item):
        credential, record = item
        if stop.is_set():
            return None
        try:
            if time.monotonic() >= deadline:
                raise backend.ProxyError("timeout")
            reading = client.usage(credential, now, claude_parser=parse_session, kimi_parser=parse_kimi,
                                   kimi_region=region, deadline=deadline, extras=extras)
        except backend.ProxyError as err:
            failure = proxy_failure(err.reason, now + math.ceil(time.monotonic() - started), err.retry_after)
            if err.reason in PROXY_MANAGEMENT_STOP:
                stop.set()
                return failure
            if err.reason not in ("offline", "timeout", "server", "rate-limited"):
                record.pop("reading", None)
                record.pop("fetchedAt", None)
                record.pop("credits", None)
                record.pop("creditOrganization", None)
            record["error"] = failure
            return None
        if (enabled := reading.pop("_creditsEnabled", None)) is not None:
            record["creditsEnabled"] = enabled
            if not enabled:
                proxy_store_credit(record, "disabled", None, now)
                record.pop("creditOrganization", None)
            elif record.get("credits", {}).get("status") == "disabled":
                record.pop("credits")
        if credit := reading.pop("_credit", None):
            status, balance = credit
            proxy_store_credit(record, status, balance, now, "other" if status == "error" else None)
        if credential.provider == "codex":
            previous = record.get("reading")
            previous = previous.get("bankedResets") if isinstance(previous, dict) else None
            banked = reading.get("bankedResets")
            if (banked and not banked["expires"] and banked_resets_well_formed(previous)
                    and banked["count"] == previous["count"] and all(at > now for at in previous["expires"])):
                reading["bankedResets"] = banked = previous
            if (banked != previous and record.get("extrasHold", {}).get("reason") == "reset-details-incomplete"):
                record.pop("extrasHold")
        record.update(reading=reading, fetchedAt=now)
        record.pop("error", None)
        return None

    if not work:
        return None
    todo = iter(work)
    management = read(next(todo))
    if management or len(work) == 1:
        return management
    with concurrent.futures.ThreadPoolExecutor(max_workers=PROXY_WORKERS) as executor:
        pending = {executor.submit(read, item) for _ in range(PROXY_WORKERS) if (item := next(todo, None))}
        while pending:
            done, pending = concurrent.futures.wait(pending, return_when=concurrent.futures.FIRST_COMPLETED)
            for future in done:
                failure = future.result()
                if failure and (not management or failure["reason"] == "management-auth" or
                                management["reason"] != "management-auth" and failure["retryAt"] > management["retryAt"]):
                    management = failure
            if not stop.is_set():
                for _ in done:
                    if item := next(todo, None):
                        pending.add(executor.submit(read, item))
    return management


def proxy_read_extras(backend, client, work, now, started, deadline, eligible, persist):
    """Optional GETs share one budget after the core usage and affinity reads."""
    until = min(deadline, time.monotonic() + CREDITS_TIMEOUT)
    for credential, record in sorted(work, key=lambda item: item[1].get("extrasAt", -1)):
        if time.monotonic() >= until:
            break
        if (record.get("error") or record.get("fetchedAt") != now
                or proxy_recent(record.get("extrasAt"), now)
                or proxy_wait(record.get("extrasHold"), now)):
            continue
        reading = record["reading"]
        banked = reading.get("bankedResets")
        claude = (credential.provider == "claude" and "claude" in eligible
                  and record.get("creditsEnabled") is not False)
        antigravity = (credential.provider == "antigravity" and "antigravity" in eligible)
        codex = (credential.provider == "codex" and banked and len(banked["expires"]) < banked["count"])
        if not (claude or antigravity or codex):
            continue
        # Rotate accounts that missed the last budget ahead of those already checked.
        # Save the attempt before the GET so an interrupted run still observes the interval.
        record["extrasAt"] = now
        persist()
        account_deadline = min(until, time.monotonic() + CREDITS_TIMEOUT / 2)
        try:
            if claude:
                org = record.get("creditOrganization")
                if org is None:
                    org = client.claude_organization(credential, deadline=account_deadline)
                    if credential.revision:
                        record["creditOrganization"] = org
                reply = client.claude_credits(credential, org=org, prepaid_request=claude_prepaid_request,
                                              deadline=account_deadline)
                proxy_store_credit(record, "ok", parse_claude_credits(reply), now)
            elif antigravity:
                reply = client.antigravity_credits(credential, deadline=account_deadline)
                status, balance = parse_antigravity_credits(reply)
                proxy_store_credit(record, status, balance, now)
            else:
                reply = client.codex_reset_details(credential, deadline=account_deadline)
                details = codex_banked_resets(reply)
                if (details and details["count"] == banked["count"]
                        and len(details["expires"]) > len(banked["expires"])):
                    reading["bankedResets"] = banked = details
                if len(banked["expires"]) < banked["count"]:
                    finished = now + math.ceil(time.monotonic() - started)
                    record["extrasHold"] = proxy_failure("reset-details-incomplete", finished, CODEX_RESET_DETAILS_HOLD)
                    continue
            record.pop("extrasHold", None)
        except (backend.ProxyError, ValueError, TypeError, OverflowError) as err:
            reason = getattr(err, "reason", "invalid-response")
            retry_after = 3600 if reason == "upstream-auth" else getattr(err, "retry_after", None)
            finished = now + math.ceil(time.monotonic() - started)
            failure = proxy_failure(reason, finished, retry_after)
            if claude or antigravity:
                if claude and reason in ("upstream-auth", "invalid-response"):
                    record.pop("creditOrganization", None)
                proxy_store_credit(record, "error", None, now, proxy_credit_reason(reason))
            if reason in PROXY_MANAGEMENT_STOP:
                return dict(failure, optional=True)
            if (claude or antigravity) and reason == "rate-limited":
                failure["holdsUsage"] = True
            record["extrasHold"] = failure
    return None


def proxy_report(backend, layout, now, affinity, failure=None, *, name, show_credits=False):
    accounts, ages, errors = [], [], []
    management_hold = failure and failure["reason"] == "management-rate-limited"
    optional_stop = failure and failure.get("optional")
    if management_hold:
        failure = dict(failure, reason="rate-limited")
    for record in layout["members"].values():
        reading, at = record.get("reading"), record.get("fetchedAt")
        error = record.get("error")
        if not error and not proxy_recent(at, now):
            extras = record.get("extrasHold")
            if extras and extras.get("holdsUsage") and proxy_wait(extras, now):
                error = extras
        if failure and not ((management_hold or optional_stop) and proxy_recent(at, now)):
            error = error or failure
        if error:
            errors.append(error)
        if isinstance(reading, dict) and type(at) is int:
            ages.append(at)
            row = dict(reading, state="stale" if error or not proxy_recent(at, now) else "ok", fetchedAt=at)
            if error:
                row["reason"] = error["reason"]
            if banked_resets_well_formed(banked := row.pop("bankedResets", None)):
                expires = [expiry for expiry in banked["expires"] if expiry > now]
                count = banked["count"] - (len(banked["expires"]) - len(expires))
                if count:
                    row["bankedResets"] = {"count": count, "expires": expires}
            credit = record.get("credits")
            if show_credits and isinstance(credit, dict):
                if credit.get("status") == "ok" and not (row["state"] == "ok" and proxy_recent(credit.get("fetchedAt"), now)):
                    credit = dict(credit, status="error", reason=proxy_credit_reason(
                        (error or record.get("extrasHold") or failure or {}).get("reason")))
                row["credits"] = credits_report(credit)
            accounts.append(row)
        else:
            accounts.append({"state": "unavailable", "reason": error["reason"] if error else "timeout"})
    contributors = {}
    report = backend.aggregate(accounts, now, contributors=contributors)
    report.update(source="cliproxyapi", pool=layout["pool"], proxyStatus="connected")
    if isinstance(affinity, dict):
        report["affinity"] = affinity
    has_usage = "weekly" in report or name == "antigravity" and (report["scoped"] or report.get("session"))
    if has_usage and ages:
        report.update(status="ok", fetchedAt=min(ages), stale=any(account["state"] != "ok" for account in accounts))
    else:
        retry_at = min((error["retryAt"] for error in errors if error.get("retryAt", 0) > now), default=now + CACHE_TTL)
        limited = management_hold or bool(errors) and all(error["reason"] == "rate-limited" for error in errors)
        if management_hold:
            retry_at = max(retry_at, failure["retryAt"])
        report.update(status="rate_limited" if limited else "error", retryAt=retry_at,
                      reason="rate-limited" if limited else "proxy-read", host="",
                      message="The hub couldn't read the accounts' limits.")
        if limited:
            report["retryAfter"] = retry_at - now
    if management_hold:
        report.setdefault("retryAt", failure["retryAt"])
    record_pool_history(backend, layout, report, contributors, now)
    return report


def proxy_member_due(record, now):
    extras = record.get("extrasHold")
    if extras and extras.get("holdsUsage") and proxy_wait(extras, now):
        return False
    return not proxy_wait(record.get("error"), now) and (
        record.get("error") or not proxy_recent(record.get("fetchedAt"), now))


def proxy_roster(backend, members, region, previous, now, work):
    """Keep member holds and only readings belonging to this roster. A
    fresh reading of an unchanged member can still serve a new roster."""
    pool = backend.pool_fingerprint(members)
    if region:
        pool = hashlib.sha256(f"{pool}:{region}".encode()).hexdigest()
    prior = previous.get("members", {})
    records = {}
    for member in members:
        record = prior.get(member.fingerprint, {})
        if member.requires_sign_in:
            record = {"requiresSignIn": True, "error": proxy_failure("upstream-auth", now)}
        elif record.get("requiresSignIn"):
            record = {}
        elif pool != previous.get("pool") and not proxy_recent(record.get("fetchedAt"), now):
            record = {key: record[key] for key in ("error", "extrasAt", "extrasHold") if key in record}
        if member.revision != record.pop("revision", ""):
            # A refreshed file can still represent the same account. Its old
            # optional values require a fresh observation from that file.
            record.pop("credits", None)
            record.pop("creditsEnabled", None)
            record.pop("creditOrganization", None)
            if record.get("extrasHold", {}).get("reason") == "reset-details-incomplete":
                record.pop("extrasHold")
            if isinstance(reading := record.get("reading"), dict):
                reading.pop("bankedResets", None)
        if member.revision:
            record["revision"] = member.revision
        records[member.fingerprint] = record
        if work is not None and proxy_member_due(record, now):
            work.append((member, record))
    return {"pool": pool, "members": records,
            "history": previous.get("history") if pool == previous.get("pool") else {},
            "regionNeeded": region == "auto" and any(member.region is None for member in members)}


def record_proxy_failure(state, failure):
    if failure["reason"] == "management-auth" and not failure.get("optional"):
        # A rejection can outlive the hub's restart or management-key change.
        # Recheck slowly so a wrong key doesn't keep the local client blocked.
        extra = max(0, PROXY_AUTH_HOLD - failure["delay"])
        failure = dict(failure, retryAt=failure["retryAt"] + extra, delay=failure["delay"] + extra)
    state["discoveryError"] = failure
    return failure


def collect_proxy(options, now, started, eligible):
    """Resolve Auto sources and keep the account cache independent of all
    direct usage, balances, reset history and starter planning."""
    names, url, key, region, auto_discovery = options
    backend = proxy_backend()
    cache = read_proxy_cache()
    before = json.dumps(cache)
    scope = hashlib.sha256(os.fsencode(url) + b"\0" + os.fsencode(key)).hexdigest()
    previous = cache.get(scope) if isinstance(cache.get(scope), dict) else {}
    try:
        client = proxy_client(url, key)
    except backend.ProxyError as err:
        status = "key-needed" if err.reason == "key-file" else "configuration"
        if status == "key-needed" and auto_discovery and not Path(key).exists():
            if not proxy_recent(previous.get("keylessAt"), now):
                previous.update(keylessAt=now, keylessFound=backend.discover(url, deadline=started + PROXY_TIMEOUT))
                cache.pop(scope, None)
                cache[scope] = previous
                write_proxy_cache(cache)
            if previous.get("keylessFound") is not True:
                return {}, {}
        return {}, dict.fromkeys(names, status)
    state = previous if previous.get("revision") == client.configuration_fingerprint else {}
    state["revision"] = client.configuration_fingerprint
    rosters = state.setdefault("rosters", {})
    if not isinstance(rosters, dict):
        rosters = state["rosters"] = {}
    slots = {name: f"kimi:{region}" if name == "kimi" else name for name in names}

    def save_state():
        cache.pop(scope, None)
        cache[scope] = state
        write_proxy_cache(cache)

    def persist_attempt():
        # This write can be the last one if the process is interrupted.
        pooled_starters = {name for name in STARTERS if slots.get(name) in rosters}
        if paused := proxy_paused_starters(cache) | pooled_starters:
            cache["_starterPaused"] = sorted(paused)
        save_state()

    for slot, layout in list(rosters.items()):
        members = layout.get("members") if isinstance(layout, dict) else None
        if (not isinstance(members, dict) or not members or not isinstance(layout.get("pool"), str)
                or not all(isinstance(record, dict) for record in members.values())):
            del rosters[slot]
            state.pop("discoveredAt", None)
            continue
        for record in members.values():
            if slot == "antigravity" and isinstance(reading := record.get("reading"), dict) and "weekly" in reading:
                weekly = reading["weekly"]
                if isinstance(weekly, dict) and weekly.get("label") == "Gemini" and weekly.get("period") == "week":
                    weekly["id"] = "gemini-weekly"
                else:
                    # Legacy fallbacks could also misidentify the session.
                    # Keep the poll time so the next check respects the interval.
                    record.pop("reading")
            proxy_clock(record, "fetchedAt", now)
            proxy_clock(record, "extrasAt", now)
            if type(record.get("extrasAt")) is not int:
                record.pop("extrasAt", None)
            if isinstance(record.get("credits"), dict):
                proxy_clock(record["credits"], "fetchedAt", now)
    proxy_clock(state, "discoveredAt", now)
    discovery = state.get("discoveryError")
    if state.pop("unauthorized", False):
        discovery = record_proxy_failure(state, discovery or proxy_failure("management-auth", now))
    deadline = started + PROXY_TIMEOUT
    work = []
    checked = False
    if not proxy_wait(discovery, now):
        due = bool(discovery) or not proxy_recent(state.get("discoveredAt"), now)
        for slot in slots.values():
            records = rosters.get(slot, {}).get("members", {}).values()
            due |= any(proxy_member_due(record, now) for record in records)
        if due:
            try:
                credentials = client.credentials(deadline=deadline)
            except backend.ProxyError as err:
                discovery = record_proxy_failure(state, proxy_failure(
                    err.reason, now + math.ceil(time.monotonic() - started), err.retry_after))
            else:
                checked = True
                state["discoveredAt"] = now
                state.pop("discoveryError", None)
                discovery = None
                for name in PROXY_PROVIDERS:
                    members = credentials.get(name) or []
                    for selected_region in ("auto", "global", "china") if name == "kimi" else (None,):
                        slot = f"kimi:{selected_region}" if selected_region else name
                        if members:
                            rosters[slot] = proxy_roster(backend, members, selected_region, rosters.get(slot, {}), now,
                                                         work if slots.get(name) == slot else None)
                        else:
                            rosters.pop(slot, None)
                if failure := proxy_read_members(backend, client, work, now, started, deadline, region, eligible):
                    discovery = record_proxy_failure(state, failure)
                elif time.monotonic() < deadline:
                    try:
                        state["affinity"] = client.affinity(deadline=deadline)
                    except backend.ProxyError as err:
                        if err.reason in PROXY_MANAGEMENT_STOP:
                            discovery = record_proxy_failure(state, proxy_failure(
                                err.reason, now + math.ceil(time.monotonic() - started), err.retry_after))
                if not discovery:
                    failure = proxy_read_extras(backend, client, work, now, started, deadline, eligible, persist_attempt)
                    if failure:
                        discovery = record_proxy_failure(state, failure)

    management_hold = discovery and discovery["reason"] == "management-rate-limited"
    optional_auth = discovery and discovery.get("optional") and discovery["reason"] == "management-auth"
    if discovery and discovery["reason"] == "management-auth" and not optional_auth:
        reports, statuses = {}, dict.fromkeys(names, "unauthorized")
    elif discovery and not (management_hold or optional_auth) and discovery["reason"] not in ("server", "rate-limited"):
        status = "unsupported" if discovery["reason"] in ("configuration", "invalid-response") else "offline"
        reports, statuses = {}, dict.fromkeys(names, status)
    else:
        reports, statuses = {}, {}
        unavailable_status = "rate-limited" if management_hold else "unauthorized" if optional_auth else "offline"
        for name, slot in slots.items():
            layout = rosters.get(slot)
            if not layout:
                statuses[name] = unavailable_status if discovery else "no-accounts"
                continue
            if all(record.get("error", {}).get("reason") == "unsupported-credential"
                   for record in layout["members"].values()):
                statuses[name] = "region-needed" if layout.get("regionNeeded") else "unsupported"
                continue
            reports[name] = proxy_report(backend, layout, now, state.get("affinity"), discovery, name=name,
                                         show_credits=name in eligible)
            if management_hold:
                reports[name]["proxyStatus"] = "rate-limited"
            elif optional_auth:
                reports[name]["proxyStatus"] = "unauthorized"
            elif discovery:
                reports[name]["proxyStatus"] = "offline"
            elif layout.get("regionNeeded"):
                reports[name]["proxyStatus"] = "region-needed"
    selected = dict(statuses, **{name: report["proxyStatus"] for name, report in reports.items()})
    last_status = previous.get("status", {}) if isinstance(previous.get("status"), dict) else {}
    last_pools = previous.get("poolStatus", {}) if isinstance(previous.get("poolStatus"), dict) else {}
    for name, status in selected.items():
        if status != last_status.get(name):
            event("info", name, "proxy-source", status=status)
    for name, report in reports.items():
        status = "incomplete" if report.get("stale") else "current" if report["status"] == "ok" else "unavailable"
        if status != last_pools.get(name) or checked:
            event("warning" if status != "current" and status != last_pools.get(name) else "debug",
                  name, "proxy-pool", status=status)
        last_pools[name] = status
    state["status"] = dict(last_status, **selected)
    state["poolStatus"] = last_pools
    # A hub report must establish the preflight guard before the starter
    # state is written, which can fail independently of the usage cache.
    if paused := proxy_paused_starters(cache) | (reports.keys() & STARTERS):
        cache["_starterPaused"] = sorted(paused)
    cache[scope] = state
    if json.dumps(cache) != before:
        save_state()
    return reports, statuses


def collect(fetchers, now=None, *, initial=(), credits=(), retrying=(), proxy=None, starters=()):
    """Poll each provider unless its last poll is recent enough to report
    again.

    Every completed check's result is cached, so other runs never poll a
    provider within CACHE_TTL: a reading is served until it is that old, and a
    failure or a sign-out is reported again as it was. Both count from when
    the run that checked began, not from when the provider answered, which
    may be seconds later; the widget runs every CACHE_TTL or more, so its
    next run finds every provider due again. A rate-limit reply holds the
    provider back for as long as Retry-After asked, counted from the end of
    the run, if that is longer, and reports the seconds left. A hold with
    more left than its own length means the clock stepped back; it is cut to
    that length so it still ends on time. A reading taken after now means the same, and it
    counts as taken now, so it is served for CACHE_TTL more rather than
    polled again at once. The cache is shared with runs that ask for other
    providers, so their entries stay as they were. The lock covers everything
    from reading the cache to writing it and the history, so a run that
    waited for another finds its result fresh; the time is taken once the
    lock is held, since a reading from a run that started later would
    otherwise look like one from the future. A provider in retrying has its
    hold after a connection failure skipped, and nothing else.
    """
    with locked():
        now = int(time.time()) if now is None else now
        started = time.monotonic()
        pooled, fallback = collect_proxy(proxy, now, started, set(credits)) if proxy else ({}, {})
        if starters:
            run_starters((name for name in starters if name not in pooled), lock_held=True)
        direct = {name: fetch for name, fetch in fetchers.items() if name not in pooled}
        direct_now = now + int(time.monotonic() - started) if proxy else now
        context_token = CREDITS_CONTEXT.set({"eligible": set(credits), "observed": {}})
        rechecked = set()
        try:
            if direct:
                providers, history = collect_locked(direct, direct_now, initial=initial, retrying=retrying,
                                                    rechecked=rechecked)
            else:
                providers, history = {}, {}
        finally:
            CREDITS_CONTEXT.reset(context_token)
        finished = now + int(time.monotonic() - started)
        for name, status in fallback.items():
            providers[name] = dict(providers[name], proxyStatus=status)
        providers.update(pooled)
        replan_starters(providers, finished, rechecked=rechecked)
    attach_history(providers, history, finished)
    return providers


def collect_locked(fetchers, now, *, initial=(), retrying=(), rechecked=None):
    """collect's work, for a caller already holding the lock: the entries
    and the history, which isn't attached yet."""
    cache = read_cache()
    providers, polled = {}, {}
    stepped = False
    started = time.monotonic()
    deadline = started + INITIAL_GRACE
    pending = []
    for name in fetchers:
        entry = cache.get(name)
        if isinstance(entry, dict) and type(entry.get("fetchedAt")) is int and entry["fetchedAt"] > now:
            entry["fetchedAt"] = now
            stepped = True
        if fresh(entry, now, name):
            providers[name] = entry
            event("debug", name, "cached", age=now - entry["fetchedAt"])
            continue
        shared = anthropic_hold(cache, now) if name == "claude" else antigravity_hold(cache, now) if name == "antigravity" else 0
        if shared:
            hold_host = "api.anthropic.com" if name == "claude" else ANTIGRAVITY_BASE_URL.split("/")[2]
            providers[name] = replay(hold({"status": "rate_limited", "retryAfter": shared,
                                           "reason": "rate-limited", "host": hold_host},
                                          now, ""), shared, now)
            continue
        wait = held(entry, now, PROGRAMS.get(name, ""))
        if wait and name in retrying and entry["status"] == "error" and entry.get("reason") in CONNECTION_REASONS:
            event("debug", name, "retry", wait=wait)
        elif wait:
            if entry["heldUntil"] - now > wait:
                entry["heldUntil"] = now + wait
                stepped = True
            providers[name] = replay(entry, wait, now)
            event("debug", name, "held", wait=wait, why=failure_why(name, entry))
            continue
        pending.append(name)

    retry, first_at, last_at = {}, {}, {}

    def check(name):
        first_at.setdefault(name, time.monotonic())
        report = poll(fetchers[name], initial=name in initial)
        again = report.pop("_retryable", False)
        polled[name] = report
        last_at[name] = time.monotonic()
        context = CREDITS_CONTEXT.get()
        credit_records = cache.get("_credits")
        if name == "claude" and report["status"] == "rate_limited" and (
                context and "claude" in context["eligible"] or isinstance(credit_records, dict) and "claude" in credit_records):
            cache["_anthropicHold"] = now + math.ceil(last_at[name] - started) + max(CREDITS_INTERVAL, report["retryAfter"])
        if name == "antigravity" and report["status"] == "rate_limited" and (
                context and "antigravity" in context["eligible"] or isinstance(credit_records, dict) and "antigravity" in credit_records):
            cache["_antigravityHold"] = now + math.ceil(last_at[name] - started) + max(CREDITS_INTERVAL, report["retryAfter"])
        retry.pop(name, None)
        if again and time.monotonic() < deadline:
            retry[name] = time.monotonic() + INITIAL_RETRY_DELAY

    for name in pending:
        check(name)
    while retry:
        due = min(min(retry.values()), deadline)
        time.sleep(max(0, due - time.monotonic()))
        if time.monotonic() >= deadline:
            break
        for name in list(retry):
            if time.monotonic() >= deadline:
                break
            if retry[name] <= time.monotonic():
                event("debug", name, "initial-retry")
                check(name)

    finished = now + int(time.monotonic() - started)
    for name, report in polled.items():
        entry = cache.get(name)
        ms = round((last_at[name] - first_at[name]) * 1000)
        if report["status"] == "ok":
            report["fetchedAt"] = now
            cache[name] = providers[name] = report
            if rechecked is not None:
                rechecked.add(name)
        else:
            # A rate limit is waited out from the end of the run, which is
            # after the reply came. Anything else is checked again by the next
            # run, CACHE_TTL after this one began.
            since = finished if report["status"] == "rate_limited" else now
            cache[name] = hold(report, since, PROGRAMS.get(name, ""))
            providers[name] = replay(cache[name], cache[name]["heldUntil"] - finished, finished)
        note_check(name, report, entry, ms, cache[name])
    credits_changed = collect_credits(cache, providers, now, started)
    history = read_history()
    if polled or stepped or credits_changed:
        write_private(CACHE_FILE, cache)
    if any(report["status"] == "ok" for report in polled.values()):
        history = record_history(history, polled, now)
        write_private(HISTORY_FILE, history)
    return providers, history


# --- history ---------------------------------------------------------------


def points(series):
    """The well-formed [time, percent] pairs of a stored series."""
    if not isinstance(series, list):
        return []
    return [[point[0], point[1]] for point in series
            if isinstance(point, list) and len(point) == 2 and all(type(v) is int for v in point)]


def append_history_point(series, at, percent):
    # Keep the ends of a flat stretch without saving each poll in between.
    point = [at, percent]
    if len(series) >= 2 and series[-2][1] == series[-1][1] == percent:
        series[-1] = point
    else:
        series.append(point)


def record_pool_history(backend, layout, report, contributors, now):
    """Keep seven days of comparable snapshots for the current pool."""
    history = {}
    stored = layout.get("history")
    if isinstance(stored, dict):
        for key, saved in stored.items():
            if isinstance(saved, dict):
                series = [point for point in points(saved.get("points")) if now - WEEK_SECONDS <= point[0] <= now]
                if series:
                    history[key] = {"members": saved.get("members"), "points": series[-HISTORY_POINTS:]}
    members = list(layout["members"])
    windows = [report.get("weekly"), *report["otherPeriods"], *report["scoped"]]
    for window in windows:
        indexes = contributors.get(id(window))
        if not indexes:
            continue
        key = json.dumps([window.get("id"), *backend.window_key(window)])
        previous = history.get(key, {})
        series = previous.get("points", [])
        if not window.get("incomplete"):
            identities = sorted({members[index] for index in indexes})
            if identities != previous.get("members"):
                series = []
            # The same poll can be served to several widget instances.
            at = max(report["accounts"][index]["fetchedAt"] for index in indexes)
            if not series or at > series[-1][0]:
                append_history_point(series, at, window["percent"])
            series = series[-HISTORY_POINTS:]
            history[key] = {"members": identities, "points": series}
        window["history"] = series
    layout["history"] = history


def reset_record(record):
    """A stored window's reset record as track_reset() makes one, or None
    for none or anything malformed."""
    if not isinstance(record, dict) or "resetsAt" not in record or not (
            record["resetsAt"] is None or type(record["resetsAt"]) is int):
        return None
    kept = {"resetsAt": record["resetsAt"]}
    early = record.get("early")
    if isinstance(early, dict) and type(early.get("at")) is int and type(early.get("from")) is int:
        kept["early"] = {"at": early["at"], "from": early["from"]}
    return kept


def read_history():
    """The stored series as {provider: {"weekly": [...], "scoped": {id: [...]},
    "resets": {"weekly": record, "scoped": {id: record}}}}, a record being a
    window's reset record (see track_reset()) or None.

    An unreadable file reads as empty, and any malformed part of a readable
    one is left out, so a damaged file costs history but never a report.
    """
    try:
        data = read_json(HISTORY_FILE)
    except (OSError, ValueError):
        return {}
    history = {}
    for name, series in (data.items() if isinstance(data, dict) else ()):
        if isinstance(series, dict):
            scoped = series.get("scoped")
            resets = series.get("resets") if isinstance(series.get("resets"), dict) else {}
            scoped_resets = resets.get("scoped") if isinstance(resets.get("scoped"), dict) else {}
            # The old Antigravity series could mix Gemini with other quotas.
            weekly_known = name != "antigravity" or series.get("weeklyScope") == "gemini"
            history[name] = {"weekly": points(series.get("weekly")) if weekly_known else [],
                             "scoped": ({key: points(value) for key, value in scoped.items()}
                                        if isinstance(scoped, dict) else {}),
                             "resets": {"weekly": reset_record(resets.get("weekly")) if weekly_known else None,
                                        "scoped": {key: reset_record(value) for key, value in scoped_resets.items()}}}
            if name == "antigravity":
                history[name]["weeklyScope"] = "gemini"
    return history


def within(series, window, now):
    """The points of a series inside the window's current span.

    The span starts windowSeconds before the reset, so when a reset moves
    resetsAt a week out the old week's points fall away. Nothing older than a
    week, or than the window where it is longer, is kept either way.
    """
    start = now - max(WEEK_SECONDS, window["windowSeconds"])
    if window.get("resetsAt") is not None:
        start = max(start, window["resetsAt"] - window["windowSeconds"])
    return [point for point in series if start <= point[0] <= now]


def extend_series(series, window, now):
    """The series with this poll's percent added.

    A fall of HISTORY_CLEARED points or more means the provider cleared the
    window, so the series starts over. A flat stretch keeps only its first and
    last sample: when the last two points match the new percent, the last one
    moves to now instead.
    """
    kept = within(series, window, now)
    percent = window["percent"]
    if kept and kept[-1][1] - percent >= HISTORY_CLEARED:
        kept = []
    append_history_point(kept, now, percent)
    return kept[-HISTORY_POINTS * math.ceil(max(WEEK_SECONDS, window["windowSeconds"]) / WEEK_SECONDS):]


def track_reset(name, series, record, window, now):
    """The window's reset record after this poll: {"resetsAt": ...}, None
    for a week no one has started, with "early": {"at": ..., "from": ...}
    while it has an early reset. series and record are the window's stored
    history and record from before the poll. A reading in use that doesn't
    say when its week resets changes nothing.

    A window reset early when its reset was still over EARLY_MARGIN away
    and it gave back some of what had been used: it went back to a week no
    one has used (see unused()), moved its reset out by more than
    RESET_MOVED, as code/reset.js has it, or fell in place by
    HISTORY_CLEARED points or more to a quarter of what had been used or
    less. A limit raised part-way through a week shrinks its share in place
    too, by half for a doubled limit, and is no reset; nor is a reset time
    that moved with nothing given back, as when a provider moves the day a
    week starts. The reset is dated at the new window's start when that
    lies after the last poll, else at this poll. It is kept while the week
    it started goes on, unused or not, for the pace to count from; the
    report tells of it for EARLY_SHOWN (see attach()).
    """
    reset, percent = window["resetsAt"], window["percent"]
    if reset is None and percent > 0:
        return record
    kept = {"resetsAt": reset}
    if not record:
        return kept
    was = record["resetsAt"]
    idle = unused(window, now)
    used = series[-1][1] if series else 0
    moved = reset is not None and was is not None and reset > was + RESET_MOVED
    if (was is not None and was > now + EARLY_MARGIN and percent < used
            and (idle or moved or used - percent >= HISTORY_CLEARED and percent * 4 <= used)):
        start = reset - window["windowSeconds"] if moved else now
        kept["early"] = {"at": start if series[-1][0] < start <= now else now, "from": used}
        span = "monthly" if window["windowSeconds"] > WEEK_SECONDS else "weekly"
        event("info", name, "early-reset", which=f"a model's {span} limit" if "id" in window else f"the {span} limit")
    elif "early" in record and (was is None or idle and was > now or reset is not None and abs(reset - was) <= RESET_MOVED):
        kept["early"] = record["early"]
    return kept


def unused(window, now):
    """Whether a window is a week no one has used yet: Claude may give one
    no reset time, and Codex a reset a week from whenever it is asked (see
    weekly_running())."""
    reset = window["resetsAt"]
    return window["percent"] == 0 and (reset is None or abs(reset - now - window["windowSeconds"]) <= ROLLING_SLACK)


def record_history(history, polled, now):
    """The history with this run's real polls added.

    A provider loses the series and reset records of limits it no longer
    reports. A failed poll, or one that finds the CLI signed out, leaves
    them as they were: the week's span drops what no longer belongs to it.
    """
    updated = dict(history)
    for name, entry in polled.items():
        if entry["status"] != "ok":
            continue
        old = history.get(name) or {"weekly": [], "scoped": {}, "resets": {"weekly": None, "scoped": {}}}
        weekly = entry.get("weekly")
        weekly_reset = track_reset(name, old["weekly"], old["resets"]["weekly"], weekly, now) if weekly else None
        scoped, scoped_resets = {}, {}
        for window in entry["scoped"]:
            series = old["scoped"].get(window["id"], [])
            scoped[window["id"]] = extend_series(series, window, now)
            scoped_resets[window["id"]] = track_reset(name, series, old["resets"]["scoped"].get(window["id"]), window, now)
        updated[name] = {
            "weekly": extend_series(old["weekly"], weekly, now) if weekly else [],
            "scoped": scoped,
            "resets": {"weekly": weekly_reset, "scoped": scoped_resets}}
        if name == "antigravity":
            updated[name]["weeklyScope"] = "gemini"
    return updated


def waiting(ids, message, *, credits=()):
    """What a run that couldn't get the lock reports: what the cache would
    serve, read without the lock since the cache is only ever replaced whole,
    and the message for the rest."""
    now = int(time.time())
    cache = read_cache()
    providers = {}
    for name in ids:
        entry = cache.get(name)
        if fresh(entry, now, name):
            providers[name] = entry
            event("debug", name, "cached", age=now - entry["fetchedAt"])
            continue
        wait = held(entry, now, PROGRAMS.get(name, ""))
        if wait:
            providers[name] = replay(entry, wait, now)
            event("debug", name, "held", wait=wait, why=failure_why(name, entry))
        else:
            providers[name] = {"status": "error", "message": message, "reason": "busy", "host": "", "retryAt": now}
            event("warning", name, "busy", wait=LOCK_WAIT)
    records = cache.get("_credits")
    for name in set(credits) & providers.keys():
        record = records.get(name) if isinstance(records, dict) else None
        snapshot = credit_snapshot(name, record)
        identity = snapshot[0] if name == "claude" and snapshot else snapshot
        if identity and isinstance(record, dict) and record.get("identity") == identity:
            if record.get("status") == "disabled" or record.get("enabled") is False:
                report = credits_report(dict(record, status="disabled", balance=None))
            else:
                report = credits_report(dict(record, status="error", reason="other"))
        else:
            report = credits_report({"status": "unavailable", "reason": "signed-out"})
        providers[name] = dict(providers[name], credits=report)
    attach_history(providers, read_history(), now)
    return providers


def attach_history(providers, history, now):
    for name, entry in providers.items():
        if entry.get("status") != "ok" or entry.get("source") == "cliproxyapi":
            continue
        series = history.get(name) or {"weekly": [], "scoped": {}, "resets": {"weekly": None, "scoped": {}}}
        if weekly := entry.get("weekly"):
            attach(weekly, series["weekly"], series["resets"]["weekly"], now)
        for window in entry.get("scoped") or []:
            attach(window, series["scoped"].get(window["id"], []), series["resets"]["scoped"].get(window["id"]), now)


def attach(window, series, record, now):
    """Gives a reported window its history and, after an early reset, when
    it started and, while that is under EARLY_SHOWN old, the reset."""
    window["history"] = within(series, window, now)
    early = (record or {}).get("early")
    if early:
        window["startedAt"] = early["at"]
        if now - early["at"] < EARLY_SHOWN:
            window["earlyReset"] = dict(early, until=early["at"] + EARLY_SHOWN)


# --- session starter -------------------------------------------------------


class NotSent(Exception):
    """A send that never reached the provider; it is tried again later and
    doesn't count as unconfirmed. The starter shows as failed meanwhile,
    with the reason or "not-sent"."""

    def __init__(self, reason=None):
        super().__init__(reason)
        self.reason = reason


class Failed(Exception):
    """The starter can't send until the user acts, or Ringside is updated;
    reason is "not-installed", "program", "signed-out", "not-subscription"
    or "no-model"."""

    def __init__(self, reason):
        super().__init__(reason)
        self.reason = reason


class SwitchedOff(Exception):
    """The user switched the starter off while its step ran, before the
    message went out."""


class Unreadable(Exception):
    """The limits couldn't be read; the next try waits at least `wait`
    seconds, as long as the provider asked."""

    def __init__(self, wait=0):
        super().__init__()
        self.wait = wait


class Defer(Exception):
    """The cache holds a reading too old to decide on and too young to
    replace; the step runs again once it is stale."""

    def __init__(self, until):
        super().__init__()
        self.until = until


STATES = ("waiting", "confirming", "started", "weekly", "failed", "retrying", "paused")
REASONS = ("not-installed", "program", "signed-out", "not-subscription", "not-responding", "unchecked", "not-sent",
           "no-model")


def blank_record():
    """A provider's starter state. Besides what the report shows: sentAt, the
    last send not yet confirmed; pending, a send under way, written before
    it starts so a run that dies mid-send still confirms it; uncertain,
    unconfirmed sends in a row; failures, failed reads or sends in a row;
    steppedAt, when a step last ran; period, the detected window's length."""
    return {"state": "waiting", "at": None, "next": None, "reason": None,
            "sentAt": None, "pending": None, "uncertain": 0, "failures": 0, "steppedAt": None, "period": None}


def record_from(raw):
    """A stored record with anything malformed replaced by its default.
    Losing a record costs at most one extra send."""
    record = blank_record()
    if not isinstance(raw, dict):
        return record
    for key in ("at", "next", "sentAt", "pending", "steppedAt"):
        if type(raw.get(key)) is int:
            record[key] = raw[key]
    for key in ("uncertain", "failures"):
        if type(raw.get(key)) is int and raw[key] >= 0:
            record[key] = raw[key]
    if type(raw.get("period")) is int and raw["period"] > 0:
        record["period"] = raw["period"]
    if raw.get("proxyPaused") is True:
        record["proxyPaused"] = True
    if raw.get("reason") in REASONS:
        record["reason"] = raw["reason"]
    state = raw.get("state")
    if (state in STATES and (state != "failed" or record["reason"])
            and (state not in ("confirming", "retrying") or record["sentAt"] is not None)):
        record["state"] = state
    return record


def unstep(record, now):
    """Move the times the last step set back with the clock, if it has
    stepped back since that step ran, as before NTP corrects a clock that
    was fast: each wait is then as long from now as it was when set, and a
    send no later than now. True when it moved them."""
    if record["steppedAt"] is None or now >= record["steppedAt"]:
        return False
    shift = record["steppedAt"] - now
    for key in ("next", "sentAt", "pending"):
        if record[key] is not None:
            record[key] -= shift
    # Only these states' at is a send; a started window's comes from the provider.
    if record["state"] in ("confirming", "retrying") and record["at"] is not None:
        record["at"] -= shift
    record["steppedAt"] = now
    return True


def read_starter_states():
    try:
        data = read_json(STARTER_STATE)
    except (OSError, ValueError):
        return {}
    if not isinstance(data, dict):
        return {}
    return {name: record_from(data[name]) for name in STARTERS if name in data}


def switched_windows(name, value):
    """A stored switch as the windows it is on for, in order. true, as a
    switch was stored before its windows could be chosen, is every window;
    anything else unreadable is off."""
    if value is True:
        return list(OFFERED[name])
    return [window for window in OFFERED[name] if isinstance(value, list) and window in value]


def read_switches():
    """Each provider's switched-on windows; anything unreadable is off."""
    try:
        data = read_json(STARTER_FILE)
    except (OSError, ValueError):
        data = {}
    if not isinstance(data, dict):
        data = {}
    return {name: switched_windows(name, data.get(name)) for name in STARTERS}


def private_state_dir():
    STATE_DIR.parent.mkdir(parents=True, exist_ok=True)
    STATE_DIR.mkdir(mode=0o700, exist_ok=True)


def set_switches(changes):
    """Apply changes, {provider: [windows]}, to the switch file, each
    replacing that provider's windows. A lock of its own keeps two widgets
    from losing each other's change without waiting for a send. Each switch
    that changes goes to the journal."""
    private_state_dir()
    with flocked(SWITCH_LOCK):
        try:
            data = read_json(STARTER_FILE)
        except (OSError, ValueError):
            data = {}
        if not isinstance(data, dict):
            data = {}
        turned = [name for name, on in changes.items() if switched_windows(name, data.get(name)) != on]
        data.update(changes)
        STARTER_FILE.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        write_private(STARTER_FILE, data)
    for name in turned:
        if changes[name]:
            event("info", name, "starter-on", windows=", ".join(changes[name]))
        else:
            event("info", name, "starter-off")


class Starter:
    """One provider's session starter, run when its next time comes.

    It reads the limits and holds while a window runs (until its reset and a
    second) or while a limit every model shares is reached (see used_up():
    until that resets, or as after a failed read when the reading doesn't
    say when).
    Otherwise it sends one word, and five minutes later reads again: a
    running window confirms the send. An unconfirmed send is tried once
    more after another five minutes; two in a row pause the starter for
    five hours. Reads go through the cache, so they keep its five-minute
    floor, and failed reads and sends that never left back off 5, 15, then
    60 minutes.

    read(not_before) returns the provider's reading, or raises Defer when
    the cached one was taken before not_before, Failed or Unreadable.
    check() returns the CLI or raises Failed; send(binary) raises Failed,
    NotSent or SwitchedOff when nothing went out. aim(reading) lists the
    windows to keep running on the reading's plan: those switched on that
    the plan lets it start. With none, as for Claude on a plan without a
    five-hour limit, it rests until a reading offers one. The caller holds
    usage.lock throughout. name is the provider's, for the journal.
    """

    def __init__(self, name, record, *, read, check, send, aim, persist, clock):
        self.name, self.record, self.read, self.check, self.send = name, record, read, check, send
        self.aim, self.persist, self.clock = aim, persist, clock

    def window_name(self):
        return "session" if self.record["period"] == SESSION_SECONDS else WINDOWS[self.name]

    def set(self, state, at=None, next_=None, reason=None):
        """Moves to a state. A failure goes to the journal as it starts or
        its reason changes, and as debug while it repeats."""
        rec = self.record
        if state == "failed":
            again = rec["state"] == "failed" and rec["reason"] == reason
            event("debug" if again else "warning", self.name, "starter-failed-again" if again else "starter-failed",
                  why=STARTER_WHY.get(reason, "an unknown reason"), wait=next_ - self.clock())
        rec.update(state=state, at=at, next=next_, reason=reason)
        self.persist()

    def back_off(self, at_least=0, reason="unchecked"):
        rec = self.record
        rec["failures"] += 1
        wait = max(RETRY_DELAYS[min(rec["failures"], len(RETRY_DELAYS)) - 1], at_least)
        # A failed read while a send awaits its confirmation or its retry
        # leaves that to the next try.
        if reason == "unchecked" and rec["state"] in ("confirming", "retrying"):
            self.set(rec["state"], rec["at"], self.clock() + wait)
        else:
            self.set("failed", next_=self.clock() + wait, reason=reason)

    def unconfirmed(self, now):
        """Count the send being confirmed as unconfirmed. The second in a
        row pauses the starter, and returns True."""
        rec = self.record
        rec["uncertain"] += 1
        if rec["uncertain"] < 2:
            return False
        rec["sentAt"] = None
        self.set("paused", next_=now + PAUSE)
        event("warning", self.name, "starter-paused", hours=PAUSE // 3600, window=self.window_name())
        return True

    def step(self):
        rec, now = self.record, self.clock()
        if unstep(rec, now):
            self.persist()
        if rec["pending"] is not None:
            rec["sentAt"], rec["pending"] = rec["pending"], None
            self.set("confirming", rec["sentAt"], rec["sentAt"] + CONFIRM_DELAY)
        if rec["next"] is not None and now < rec["next"]:
            return
        # Claim the step before reading: should it fail part-way, the
        # widget tries again in five minutes rather than every 30 seconds,
        # and a state that can't be written stops it before any read.
        rec.update(next=now + RETRY_DELAYS[0], steppedAt=now)
        self.persist()
        if rec["state"] == "paused":
            rec["uncertain"] = 0
        # A send older than the window it was for can no longer be told
        # apart from one that never started, as after a long time switched
        # off. Records from before window detection use the provider default.
        period = rec["period"] or window_length(WINDOWS[self.name])
        if rec["sentAt"] is not None and now - rec["sentAt"] >= period:
            rec.update(sentAt=None, state="waiting")
        try:
            binary = self.check()
            reading = self.read(rec["sentAt"] + CONFIRM_SLACK if rec["state"] == "confirming" else None)
            windows = self.aim(reading)
            if not windows:
                rec.update(sentAt=None, uncertain=0, failures=0, period=None)
                self.set("waiting")
                return
            # A send for another window than the one aimed at now, as after
            # the plan or the switches changed, can't confirm it. It counts
            # only toward the send throttle: even alternating windows can't
            # bypass the two-send pause.
            period = window_length("session" if "session" in windows else "week")
            changed = rec["sentAt"] is not None and period != (rec["period"] or window_length(WINDOWS[self.name]))
            if changed:
                rec["state"] = "waiting"
                if self.unconfirmed(now):
                    return
                rec["sentAt"] = None
            rec["period"] = period
            window = aimed_running(self.name, reading, now, windows)
        except Failed as err:
            # A send this read was to confirm goes unconfirmed, so a brief
            # sign-out can't let a third send out before the pause.
            if rec["state"] != "confirming" or not self.unconfirmed(now):
                self.set("failed", next_=now + RETRY_DELAYS[0], reason=err.reason)
            return
        except Defer as err:
            rec["next"] = err.until
            self.persist()
            return
        except Unreadable as err:
            self.back_off(err.wait)
            return
        limit = used_up(reading, self.name)
        if limit and limit["resetsAt"] is None:
            # Reached, with no word of when it resets: as good as unread.
            self.back_off()
            return
        if limit and limit["resetsAt"] > now:
            rec.update(sentAt=None, failures=0)
            if not changed:
                rec["uncertain"] = 0
            self.set("weekly", next_=limit["resetsAt"] + 1)
            return
        if window:
            start = window["resetsAt"] - window["windowSeconds"]
            # A step again within the window it started, as after the clock
            # stepped back, finds it started still.
            ours = rec["sentAt"] is not None or (rec["state"] == "started" and rec["at"] == start)
            if rec["sentAt"] is not None:
                event("info", self.name, "starter-confirmed", window=self.window_name())
            rec.update(sentAt=None, failures=0)
            if not changed:
                rec["uncertain"] = 0
            if ours:
                self.set("started", start, window["resetsAt"] + 1)
            else:
                self.set("waiting", next_=window["resetsAt"] + 1)
            return
        if rec["state"] == "confirming":
            if not self.unconfirmed(now):
                self.set("retrying", rec["sentAt"], now + CONFIRM_DELAY)
                event("info", self.name, "starter-unconfirmed", window=self.window_name(), wait=CONFIRM_DELAY)
            return
        rec["pending"] = now
        self.persist()
        try:
            self.send(binary)
        except Failed as err:
            rec["pending"] = None
            self.set("failed", next_=now + RETRY_DELAYS[0], reason=err.reason)
        except NotSent as err:
            rec["pending"] = None
            self.back_off(reason=err.reason or "not-sent")
        except SwitchedOff:
            # Due at once should it be switched on again.
            rec.update(pending=None, sentAt=None, uncertain=0)
            self.set("waiting")
            event("info", self.name, "starter-switched-off")
        else:
            rec.update(pending=None, sentAt=now, failures=0)
            self.set("confirming", now, now + CONFIRM_DELAY)
            event("info", self.name, "starter-sent", wait=CONFIRM_DELAY)


def claude_running(reading, now):
    """Claude's five-hour window while it runs, else None."""
    session = reading.get("session")
    if session and session["resetsAt"] is not None and session["resetsAt"] > now:
        return session
    return None


def session_running(reading, now):
    """Codex's five-hour window while it runs, else None. An idle account
    may report 0% and a reset one window from whenever it is asked, which
    moves with the clock; that is no session, and the next message starts
    one. A session in use that doesn't say when it resets runs all the same,
    so the reading is as good as unread."""
    session = reading.get("session")
    if not session:
        return None
    reset = session["resetsAt"]
    if reset is None and session["percent"] > 0:
        raise Unreadable()
    if reset is None or reset <= now:
        return None
    if session["percent"] == 0 and abs(reset - reading["fetchedAt"] - session["windowSeconds"]) <= ROLLING_SLACK:
        return None
    return session


def weekly_running(reading, now):
    """Codex's week while it runs, else None, with the same idle rolling
    reset rule as session_running()."""
    week = reading["weekly"]
    reset = week["resetsAt"]
    if reset is None and week["percent"] > 0:
        raise Unreadable()
    if reset is None or reset <= now:
        return None
    if week["percent"] == 0 and abs(reset - reading["fetchedAt"] - week["windowSeconds"]) <= ROLLING_SLACK:
        return None
    return week


def rolling_running(window, fetched_at, now):
    """A rolling window while it runs, else None. An idle account may report
    0% and a reset one window from whenever it is asked, which moves with the
    clock; that is no active window."""
    if not window:
        return None
    reset = window["resetsAt"]
    if reset is None and window["percent"] > 0:
        raise Unreadable()
    if reset is None or reset <= now:
        return None
    if window["percent"] == 0 and abs(reset - fetched_at - window["windowSeconds"]) <= ROLLING_SLACK:
        return None
    return window


def antigravity_groups(reading):
    """Antigravity's independent model groups as (group_id, weekly, session)."""
    weekly, session = reading.get("weekly"), reading.get("session")
    groups = [("gemini", weekly, session)] if weekly or session else []
    extras = list(reading.get("extraSessions") or [])
    for scoped in reading.get("scoped") or []:
        sid = str(scoped.get("id") or "").casefold()
        prefix = sid.rsplit("-", 1)[0] if "-" in sid else sid
        group_id = "3p" if prefix == "3p" or "claude" in str(scoped.get("label") or "").casefold() else (prefix or sid)
        matched = next((item for item in extras
                        if str(item.get("id") or "").casefold().startswith(prefix + "-")
                        or item.get("label") == scoped.get("label")), None)
        groups.append((group_id, scoped, matched))
    return groups


def antigravity_needed_groups(reading, now, windows):
    """The Antigravity model groups whose weekly limit isn't exhausted and
    which have at least one aimed window not currently running."""
    needed = []
    fetched_at = reading["fetchedAt"]
    for group_id, weekly, session in antigravity_groups(reading):
        if weekly and weekly["percent"] >= 100:
            continue
        for window in windows:
            target = weekly if window == "week" else (session if session is not None else weekly)
            if target and rolling_running(target, fetched_at, now) is None:
                needed.append(group_id)
                break
    return needed


def used_up(reading, name=None):
    """The reading's used-up limit that every model waits on longest, or
    None: its "weekly" one, and OpenCode Go's week beside its month. For
    Antigravity's independent model groups, it holds only when every group's
    weekly limit is reached, and waits until the soonest one resets. One that
    doesn't say when it resets comes first, since it can't be waited out."""
    if name == "antigravity":
        weeklies = [weekly for _, weekly, _ in antigravity_groups(reading)]
        if weeklies and all(window and window["percent"] >= 100 for window in weeklies):
            return min(weeklies, key=lambda window: (window["resetsAt"] is not None, window["resetsAt"] or 0))
        return None
    reached = [window for window in (reading["weekly"], reading.get("week")) if window and window["percent"] >= 100]
    return min(reached, key=lambda window: (window["resetsAt"] is not None, -(window["resetsAt"] or 0)), default=None)


def startable(name, reading):
    """The windows the reading's plan lets the starter start, in order: a
    five-hour session where the plan has that limit, and for Codex and
    Antigravity their week, unless its only window is five hours long. A
    garbled session is still a limit the plan has."""
    if name == "antigravity":
        groups = antigravity_groups(reading)
        windows = ["session"] if any(session for _, _, session in groups) else []
        if any(weekly for _, weekly, _ in groups):
            windows.append("week")
        return windows
    session = "session" in reading or reading.get("sessionUnknown") is True
    if name == "codex" and not session and reading["weekly"]["windowSeconds"] == SESSION_SECONDS:
        return ["session"]
    return [window for window in OFFERED[name] if window == "week" or session]


def window_length(window):
    return SESSION_SECONDS if window == "session" else WEEK_SECONDS


def window_running(name, window, reading, now):
    """The named window while it runs, else None. Codex reports a plan whose
    only window is five hours long as its week."""
    if window == "week":
        return weekly_running(reading, now)
    if reading.get("sessionUnknown"):
        raise Unreadable()
    if name == "claude":
        return claude_running(reading, now)
    return session_running(reading, now) if "session" in reading else weekly_running(reading, now)


def aimed_running(name, reading, now, windows):
    """With each of the windows running, the one that ends first; with any
    not running, None, since one message starts it. For Antigravity, checks
    every non-exhausted model group so an idle group is still started while
    another is already running. Raises Unreadable when the reading can't tell."""
    if name == "antigravity":
        fetched_at = reading["fetchedAt"]
        running, exhausted = [], []
        for _, weekly, session in antigravity_groups(reading):
            if weekly and weekly["percent"] >= 100:
                if weekly["resetsAt"] is not None and weekly["resetsAt"] > now:
                    exhausted.append(weekly)
                continue
            for window in windows:
                target = weekly if window == "week" else (session if session is not None else weekly)
                if target is None:
                    continue
                active = rolling_running(target, fetched_at, now)
                if active is None:
                    return None
                running.append(active)
        if not running:
            return None
        soonest = min(running, key=lambda window: window["resetsAt"])
        if exhausted:
            earliest_reset = min(exhausted, key=lambda window: window["resetsAt"])
            if earliest_reset["resetsAt"] < soonest["resetsAt"]:
                return earliest_reset
        return soonest
    running = [window_running(name, window, reading, now) for window in windows]
    if any(window is None for window in running):
        return None
    return min(running, key=lambda window: window["resetsAt"])


def starter_read(name, now, not_before):
    """The provider's reading, through the cache and its floor as any poll.
    A confirmation needs a reading taken after the send; while the cache
    still holds an older one, the step waits for it to go stale."""
    entry = read_cache().get(name)
    if fresh(entry, now, name) and not_before is not None and entry["fetchedAt"] < not_before:
        raise Defer(entry["fetchedAt"] + CACHE_TTL)
    entry = collect_locked({name: fetchers()[name]}, now)[0][name]
    if entry["status"] == "signed_out":
        raise Failed("signed-out")
    if entry["status"] != "ok":
        raise Unreadable(entry.get("retryAfter", 0))
    return entry


def installed(name):
    binary, reason = cli_or_reason(name)
    if reason:
        raise Failed(reason)
    return binary


def run_cli(argv, env, timeout):
    """Run a CLI in WORK_DIR with no input; its exit code and output.

    It runs in a session of its own, and whatever it leaves running there
    is killed once it exits or runs out of time. Output goes to a file, so
    a process that survives outside the session can't stall the read.
    Raises OSError when it can't start and subprocess.TimeoutExpired when
    it ran out of time.
    """
    private_state_dir()
    WORK_DIR.mkdir(mode=0o700, exist_ok=True)
    with tempfile.TemporaryFile(dir=STATE_DIR) as out:
        proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.DEVNULL,
                                cwd=WORK_DIR, env=env, start_new_session=True)
        try:
            code = proc.wait(timeout=timeout)
        finally:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
        out.seek(0)
        return code, out.read().decode("utf-8", "replace")


# Only what the CLIs need to run and reach the network. An API key or a
# provider override in the session would bill the send to it instead of
# the subscription, and starting a window on the subscription is the point.
CLI_ENVIRONMENT = ("HOME", "USER", "LOGNAME", "PATH", "LANG", "TZ", "XDG_RUNTIME_DIR", "XDG_CONFIG_HOME",
                   "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "DBUS_SESSION_BUS_ADDRESS",
                   "SSL_CERT_FILE", "SSL_CERT_DIR", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "ALL_PROXY",
                   "http_proxy", "https_proxy", "no_proxy", "all_proxy")


def cli_environment(config_home, settings=None):
    env = {key: value for key, value in os.environ.items()
           if key in CLI_ENVIRONMENT or key == config_home or key.startswith("LC_")}
    env.update(settings or {})
    return env


# The output cap leaves room for a short greeting: a reply that runs past
# it costs the CLI more requests to finish.
def claude_environment():
    return cli_environment("CLAUDE_CONFIG_DIR", {
        "MAX_THINKING_TOKENS": "0", "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "256",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "CLAUDE_CODE_DISABLE_TERMINAL_TITLE": "1",
        "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION": "false", "CLAUDE_CODE_DISABLE_ADVISOR_TOOL": "1",
        "CLAUDE_CODE_SKIP_PROMPT_HISTORY": "1"})


def claude_options():
    """A send that loads no settings, tools, MCP servers, skills or project
    files, keeps no session, and ends after one short reply."""
    return ["--model", CLAUDE_MODEL, "--safe-mode", "--setting-sources", "",
            "--tools", "", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
            "--disable-slash-commands", "--no-session-persistence", "--permission-prompts", "none",
            "--max-turns", "1", "--output-format", "json", "--no-chrome",
            "--prompt-suggestions", "false", "--system-prompt", "Reply with OK."]


def send_claude(binary, wanted):
    """Send Claude one word so a five-hour window starts, if wanted() still
    says so once the login and the CLI have been checked.

    The login is renewed first if it expires within CLI_TOKEN_MARGIN, under
    the lock the caller holds, so the CLI has no reason to spend the
    single-use refresh token itself while Ringside might. `claude auth
    status` then checks the login and, since it rejects root options it
    doesn't know, the flags; a problem there means nothing was sent. A
    preflight that times out, can't be read or fails otherwise shows as
    "not-responding", and a login other than a claude.ai subscription as
    "not-subscription".

    Once the send has started, the reading five minutes later decides
    whether it worked; the CLI's output is not checked, since a send can
    start a window and still exit with an error.
    """
    try:
        claude_access_token(CLI_TOKEN_MARGIN)
    except SignedOut:
        raise Failed("signed-out") from None
    except Exception:  # noqa: BLE001 - a login that couldn't be renewed sends nothing
        raise NotSent() from None
    env = claude_environment()
    try:
        code, out = run_cli([binary, *claude_options(), "auth", "status"], env, PREFLIGHT_TIMEOUT)
        auth = json.loads(out)
    except (OSError, subprocess.TimeoutExpired, ValueError):
        raise NotSent("not-responding") from None
    if not isinstance(auth, dict):
        raise NotSent("not-responding")
    if auth.get("loggedIn") is not True:
        raise Failed("signed-out")
    # An API key or a cloud provider would bill the send without starting
    # a subscription window.
    if auth.get("authMethod") != "claude.ai" or auth.get("apiProvider") != "firstParty":
        raise Failed("not-subscription")
    if code != 0:
        raise NotSent("not-responding")
    if not wanted():
        raise SwitchedOff()
    try:
        run_cli([binary, *claude_options(), "-p", PROMPT], env, SEND_TIMEOUT)
    except OSError:
        raise NotSent() from None
    except subprocess.TimeoutExpired:
        pass


def codex_model():
    """The model and reasoning effort to send with: of the gpt-<version>-luna
    models the CLI lists for choosing, the highest version, at the lightest
    effort it supports. The list is the CLI's own cache, so a model or a
    list that can't be read counts as not listed."""
    try:
        models = read_json(CODEX_MODEL_CACHE)["models"]
    except (OSError, ValueError, KeyError, TypeError):
        models = []
    newest, newest_version = None, ()
    for model in models if isinstance(models, list) else []:
        slug = model.get("slug") if isinstance(model, dict) else None
        luna = re.fullmatch(r"gpt-([0-9]+(?:\.[0-9]+)*)-luna", slug) if isinstance(slug, str) else None
        if luna and model.get("visibility") == "list":
            version = tuple(int(part) for part in luna[1].split("."))
            if version > newest_version:
                newest, newest_version = model, version
    if newest is None:
        return CODEX_MODEL, CODEX_EFFORT
    levels = newest.get("supported_reasoning_levels")
    listed = [level.get("effort") for level in levels if isinstance(level, dict)] if isinstance(levels, list) else []
    return newest["slug"], next((effort for effort in EFFORTS if effort in listed), CODEX_EFFORT)


def codex_command(binary):
    """One turn that keeps no session, needs no git repository, loads none of
    the user's config or rules, can only read, and thinks as little as the
    model allows."""
    model, effort = codex_model()
    return [binary, "exec", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config", "--ignore-rules",
            "--sandbox", "read-only", "--color", "never", "--json", "--cd", str(WORK_DIR),
            "--config", f'model_reasoning_effort="{effort}"', "--model", model, PROMPT]


def send_codex(binary, wanted):
    """Send Codex one word so its five-hour session or week starts, if
    wanted() still says so. As for Claude, the reading five minutes later
    decides whether it worked."""
    command = codex_command(binary)
    if not wanted():
        raise SwitchedOff()
    try:
        run_cli(command, cli_environment("CODEX_HOME"), SEND_TIMEOUT)
    except OSError:
        raise NotSent() from None
    except subprocess.TimeoutExpired:
        pass


# The Go models a start is sent with, least counted toward the limits first;
# the first one OpenCode lists is used. Each is open to a workspace with Go's
# default privacy settings, and none is one of the free models, which stay
# open once the limits are reached, so count toward none and start nothing.
OPENCODE_MODELS = ("mimo-v2.6-flash", "mimo-v2.5", "hy3", "glm-5.3-flash")


def opencode_model(listing):
    """The model to send with, from what `opencode models` printed, or None."""
    listed = set(listing.split())
    return next((f"opencode-go/{model}" for model in OPENCODE_MODELS if f"opencode-go/{model}" in listed), None)


def send_opencode(binary, wanted):
    """Send OpenCode Go one word so its five hours start, if wanted() still
    says so once OpenCode has listed its models; a list that can't be had
    shows as "not-responding", and one without any of OPENCODE_MODELS as
    "no-model". Each command runs a private server of its own, so none is
    left running after it, and the message's session is archived, out of
    OpenCode's session list, with a title, so OpenCode asks no model for
    one. As for Claude, the reading five minutes later decides whether it
    worked."""
    env = cli_environment("OPENCODE_CONFIG_DIR")
    try:
        code, out = run_cli([binary, "models", "--standalone"], env, PREFLIGHT_TIMEOUT)
    except (OSError, subprocess.TimeoutExpired):
        raise NotSent("not-responding") from None
    if code != 0:
        raise NotSent("not-responding")
    model = opencode_model(out)
    if model is None:
        raise Failed("no-model")
    if not wanted():
        raise SwitchedOff()
    try:
        run_cli([binary, "run", "--standalone", "--archived", "--title", "Ringside", "--model", model, PROMPT],
                env, SEND_TIMEOUT)
    except OSError:
        raise NotSent() from None
    except subprocess.TimeoutExpired:
        pass


def antigravity_model_rank(model_id, group):
    """Rank available Antigravity model IDs so the cheapest usable model in
    `group` ("gemini" or "3p") sorts first, or None if not in that group."""
    lower = model_id.casefold()
    if any(skip in lower for skip in ("image", "tts", "embed", "audio", "video")):
        return None
    effort = 0 if lower.endswith("-minimal") else 1 if lower.endswith("-low") else 2 if lower.endswith("-medium") else 3 if lower.endswith("-high") else 2
    if group == "gemini":
        if not lower.startswith("gemini-"):
            return None
        tier = 0 if ("flash-lite" in lower or "flash_lite" in lower) else 1 if "flash" in lower else 2 if "pro" in lower else 3
        return tier, effort
    if group == "3p":
        if not (lower.startswith("claude-") or lower.startswith("gpt-") or re.match(r"o[1-9]-", lower)):
            return None
        tier = (0 if ("gpt-oss" in lower or "-nano" in lower or "-mini" in lower)
                else 1 if "haiku" in lower
                else 2 if ("sonnet" in lower or lower.startswith("gpt-"))
                else 3 if "opus" in lower
                else 4)
        return tier, effort
    return None


def antigravity_pick_models(available_models, groups):
    """Pick the cheapest available model ID for each needed Antigravity group."""
    ids = [row.get("modelId") for row in (available_models or [])
           if isinstance(row, dict) and isinstance(row.get("modelId"), str) and row.get("modelId")]
    chosen = []
    for group in groups:
        ranked = [(antigravity_model_rank(mid, group), index, mid)
                  for index, mid in enumerate(ids)]
        ranked = [entry for entry in ranked if entry[0] is not None]
        if not ranked:
            return None
        ranked.sort()
        chosen.append((group, ranked[0][2]))
    return chosen


def send_antigravity(binary, wanted, groups=("gemini", "3p")):
    """Send Antigravity one word per idle model group (cheapest available
    Gemini model and/or cheapest available Claude/GPT model) through
    `agy acp --stdio`, if wanted() still says so. As for the other starters,
    the reading five minutes later decides whether it worked."""
    fresh_list, expired_list = antigravity_credentials(time.time())
    candidates = fresh_list + expired_list
    if not candidates:
        raise Failed("signed-out")
    targets = []
    for cred in candidates:
        if cred["acp"] is not None:
            target = (cred["acp"], cred["path"] is not None)
            if target not in targets:
                targets.append(target)
    if not targets:
        targets.append((None, False))

    for target_index, (acp, file_storage) in enumerate(targets):
        deadline = time.monotonic() + PREFLIGHT_TIMEOUT
        try:
            proc = antigravity_acp_start(binary, acp, file_storage=file_storage)
        except OSError:
            raise NotSent("not-responding") from None
        try:
            try:
                antigravity_acp_call(proc, 1, "initialize", {
                    "protocolVersion": 1, "clientCapabilities": {},
                    "clientInfo": {"name": "ringside", "version": VERSION},
                }, deadline)
                antigravity_acp_call(proc, 2, "authenticate", {"methodId": "oauth-personal"}, deadline)
                session = antigravity_acp_call(proc, 3, "session/new", {"cwd": str(WORK_DIR), "mcpServers": []}, deadline)
            except AppServerError as err:
                if ANTIGRAVITY_SIGNED_OUT.search(str(err)):
                    if target_index + 1 < len(targets):
                        continue
                    raise Failed("signed-out") from None
                raise NotSent("not-responding") from None
            except (OSError, TimeoutError, RuntimeError):
                raise NotSent("not-responding") from None
            if not isinstance(session, dict) or not isinstance(session.get("sessionId"), str):
                raise NotSent("not-responding")
            models_block = session.get("models") if isinstance(session.get("models"), dict) else {}
            picked = antigravity_pick_models(models_block.get("availableModels"), groups)
            if not picked:
                raise Failed("no-model")
            if not wanted():
                raise SwitchedOff()
            req_id = 4
            sent_any = False
            for index, (_, model_id) in enumerate(picked):
                if index > 0 and not wanted():
                    break
                send_deadline = time.monotonic() + SEND_TIMEOUT
                try:
                    if index == 0:
                        sid = session["sessionId"]
                    else:
                        created = antigravity_acp_call(proc, req_id, "session/new",
                                                       {"cwd": str(WORK_DIR), "mcpServers": []}, send_deadline)
                        req_id += 1
                        sid = created.get("sessionId") if isinstance(created, dict) else session["sessionId"]
                    antigravity_acp_call(proc, req_id, "session/set_model",
                                         {"sessionId": sid, "modelId": model_id}, send_deadline)
                    req_id += 1
                    sent_any = True
                    antigravity_acp_call(proc, req_id, "session/prompt",
                                         {"sessionId": sid, "prompt": [{"type": "text", "text": PROMPT}]}, send_deadline)
                    req_id += 1
                except TimeoutError:
                    pass
                except (OSError, AppServerError, RuntimeError):
                    if not sent_any:
                        raise NotSent() from None
            return
        finally:
            stop_process_group(proc)


# The per-provider tables are functions so that the names are looked up
# when a run needs them: the tests patch the fetchers and senders on the
# module, which a dict built at import would not see.
def fetchers():
    return {"claude": claude_usage, "codex": codex_usage, "kimi": kimi_usage, "opencode": opencode_usage,
            "antigravity": antigravity_usage}


# How each provider's starter sends its message.
def senders():
    return {"claude": send_claude, "codex": send_codex, "opencode": send_opencode, "antigravity": send_antigravity}


def run_starter(name):
    """Run the provider's starter step if its switch is on, holding
    usage.lock from the switch check to the last write, so no poll runs
    between a read and a send and none renews Claude's login while the CLI
    might.

    The switch has a lock of its own, so the user can turn it off while
    the step reads, renews and checks the CLI, which can take most of a
    minute; the sender reads it again just before the message goes out, and
    sends only while every window the step began with is still on."""
    with locked():
        run_starter_locked(name)


def run_starter_locked(name):
    on = read_switches()[name]
    if not on:
        return
    states = read_starter_states()
    record = states.setdefault(name, blank_record())
    if record.get("proxyPaused") or name in proxy_paused_starters(read_proxy_cache()):
        return

    def persist():
        private_state_dir()
        write_private(STARTER_STATE, states)

    sender = senders()[name]
    last_aim = {}

    def aim(reading):
        windows = [window for window in startable(name, reading) if window in on]
        last_aim["reading"], last_aim["windows"] = reading, windows
        return windows

    def send(binary):
        wanted = lambda: set(on) <= set(read_switches()[name])  # noqa: E731
        if name == "antigravity" and "reading" in last_aim:
            groups = antigravity_needed_groups(last_aim["reading"], int(time.time()), last_aim["windows"])
            if not groups:
                raise NotSent()
            return sender(binary, wanted, groups=tuple(groups))
        return sender(binary, wanted)

    Starter(name, record,
            read=lambda not_before: starter_read(name, int(time.time()), not_before),
            check=lambda: installed(name),
            send=send,
            aim=aim,
            persist=persist, clock=lambda: int(time.time())).step()
    if record["next"] is not None:
        event("debug", name, "starter-next", state=record["state"],
              at=time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(record["next"])))


def run_starters(names, *, lock_held=False):
    for name in names:
        # A state that can't be written stops the starter, never the report.
        try:
            if lock_held:
                run_starter_locked(name)
            else:
                run_starter(name)
        except (Busy, OSError) as err:
            print(err, file=sys.stderr)
            event("warning", name, "starter-stopped", why=os_why(err))


def replan_starters(providers, now, *, rechecked=()):
    """Makes a starter due at once when a reading shows that what it waits
    for came early: the window it waits out has ended, or its reset moved by
    more than RESET_MOVED, or the limit it holds for is no longer
    reached, as when a provider resets the limits ahead of time. Its times
    would otherwise stand until they came, telling of a session that is over
    and holding off a start that could happen now. The widget then runs
    --start, which plans afresh from the reading. The caller holds
    usage.lock; a state that can't be written is left for --start to report.
    """
    switches = read_switches()
    pooled = {name for name in STARTERS if providers.get(name, {}).get("source") == "cliproxyapi"}
    if not pooled and not rechecked and not any(switches.values()):
        return
    states = read_starter_states()
    proxy_cache = read_proxy_cache()
    proxy_paused = proxy_paused_starters(proxy_cache)
    changed = False
    for name in pooled:
        state = states.setdefault(name, blank_record())
        if not state.get("proxyPaused"):
            state["proxyPaused"] = True
            changed = True
    for name in (proxy_paused & set(rechecked)) - pooled:
        states.setdefault(name, blank_record())
    verified = set()
    for name, state in states.items():
        if name not in providers or name in pooled:
            continue
        if state.get("proxyPaused") or name in proxy_paused:
            # A cached Direct reading can predate the source switch. Keep
            # previous send confirmations and backoff until Direct is read.
            if name not in rechecked:
                continue
            state.pop("proxyPaused", None)
            if state["state"] in ("waiting", "started", "weekly"):
                state["next"] = now
            verified.add(name)
            changed = True
        elif switches[name] and providers[name].get("status") == "ok" and (
                overtaken(name, state, providers[name], now, switches[name])):
            state["next"] = now
            event("info", name, "starter-overtaken")
            changed = True
    if changed:
        try:
            private_state_dir()
            write_private(STARTER_STATE, states)
        except OSError:
            return
    if verified & proxy_paused:
        proxy_cache["_starterPaused"] = sorted(proxy_paused - verified)
        with contextlib.suppress(OSError):
            write_proxy_cache(proxy_cache)


def overtaken(name, record, reading, now, on):
    """Whether a reading shows that what a starter waits for came early (see
    replan_starters()), for the windows on that the plan lets it start. A
    reading that can't tell whether a session runs never does."""
    if record["state"] not in ("started", "waiting", "weekly") or record["next"] is None or record["next"] <= now:
        return False
    awaited = record["next"] - 1
    if record["state"] == "weekly":
        limit = used_up(reading, name)
        return limit is None or limit["resetsAt"] is not None and abs(limit["resetsAt"] - awaited) > RESET_MOVED
    windows = [window for window in startable(name, reading) if window in on]
    if not windows:
        return False
    try:
        window = aimed_running(name, reading, now, windows)
    except Unreadable:
        return False
    return window is None or abs(window["resetsAt"] - awaited) > RESET_MOVED


STARTER_OFF = {"enabled": False, "state": "off", "at": None, "next": None, "reason": None}


def starter_report(name, switches, states, now, reading=None, *, proxy_paused=False):
    """What the report says of a provider's starter: the windows switched
    on, those the plan lets it start, and the one it works toward, which its
    status names. Without a reading to tell the plan by, the windows switched
    on count, and the last window it worked toward is named."""
    record = states.get(name) or blank_record()
    on = switches.get(name, [])
    pooled = reading is not None and reading.get("source") == "cliproxyapi"
    windows = startable(name, reading) if reading is not None and reading.get("status") == "ok" and not pooled else None
    aimed = [window for window in on if windows is None or window in windows]
    if windows is not None:
        window = "session" if "session" in (aimed or windows or OFFERED[name]) else "week"
    elif record["period"]:
        window = "session" if record["period"] == SESSION_SECONDS else "week"
    else:
        window = WINDOWS[name]
    if on and (pooled or proxy_paused or record.get("proxyPaused")):
        return {"enabled": True, "on": on, "windows": windows, "state": "paused", "at": None,
                "next": None, "reason": "proxy-source", "window": window}
    if not aimed:
        return dict(STARTER_OFF, on=on, windows=windows, window=window)
    # Should the clock have stepped back, the starter is due, so a --start
    # moves its times back for good.
    stepped = unstep(record, now)
    state, at, next_ = record["state"], record["at"], record["next"]
    if record["pending"] is not None:
        state, at, next_ = "confirming", record["pending"], record["pending"] + CONFIRM_DELAY
    if stepped or next_ is None:
        next_ = now
    return {"enabled": True, "on": on, "windows": windows, "state": state, "at": at, "next": next_,
            "reason": record["reason"] if state == "failed" else None, "window": window}


def attach_starters(providers, now):
    switches, states = read_switches(), read_starter_states()
    paused = proxy_paused_starters(read_proxy_cache())
    for name, entry in providers.items():
        if name in STARTERS:
            entry["starter"] = starter_report(name, switches, states, now, entry, proxy_paused=name in paused)


# --- clock zone ------------------------------------------------------------


def read_groups(path):
    """A KConfig file as {"[a][b]": {key: value}}, keyed by the full group header.

    Applet ids repeat at different depths (an applet inside the system tray can
    share its id with a panel applet), so only the full header names a group.
    """
    groups = {}
    group = None
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line.startswith("["):
            group = groups.setdefault(line, {})
        elif group is not None and "=" in line and not line.startswith("#"):
            key, _, value = line.partition("=")
            group[key.split("[")[0].strip()] = value.strip()
    return groups


def zone_named(name):
    """An IANA zone, or Qt's fixed-offset "UTC+05:30" form; None when unknown."""
    fixed = re.fullmatch(r"UTC([+-])(\d\d):(\d\d)", name)
    try:
        if fixed:
            offset = timedelta(hours=int(fixed[2]), minutes=int(fixed[3]))
            return timezone(offset if fixed[1] == "+" else -offset, name)
        return ZoneInfo(name)
    except (ValueError, ZoneInfoNotFoundError):
        return None


def clock_zone():
    """The zone Plasma's digital clock shows instead of system time, or None.

    The clock shows lastSelectedTimezone, where "Local" is system time; KConfig
    leaves that default out of the file. Clocks that disagree leave reset times
    in system time, as does a config that cannot be read.
    """
    try:
        groups = read_groups(APPLETSRC)
    except (OSError, UnicodeDecodeError):
        return None
    shown = {groups.get(header + "[Configuration][Appearance]", {}).get("lastSelectedTimezone") or "Local"
             for header, keys in groups.items() if keys.get("plugin") == CLOCK_PLUGIN}
    if len(shown) != 1 or shown == {"Local"}:
        return None
    return zone_named(shown.pop())


def show_in_zone(providers, zone):
    """Give each window's reset the zone's offset and abbreviation at that
    moment, each session included, and each starter the same at its next
    time, or at its last when it has no next. A starter's last time gets its
    own, atClockZone, so each wall clock reads in its own zone.

    A time the zone cannot place stays in system time on its own.
    """
    for entry in providers.values():
        times = [(window, "clockZone", window.get("resetsAt")) for window in windows(entry)]
        for slot in ("session", "week"):
            if entry.get(slot):
                times.append((entry[slot], "clockZone", entry[slot].get("resetsAt")))
        for extra in entry.get("extraSessions") or []:
            if isinstance(extra, dict):
                times.append((extra, "clockZone", extra.get("resetsAt")))
        if entry.get("starter"):
            starter = entry["starter"]
            times.append((starter, "clockZone",
                          starter["next"] if starter.get("next") is not None else starter.get("at")))
            times.append((starter, "atClockZone", starter.get("at")))
        for item, key, epoch in times:
            if not epoch:
                continue
            try:
                at = datetime.fromtimestamp(epoch, zone)
            except (ValueError, OverflowError, OSError):
                continue
            item[key] = {"offset": int(at.utcoffset().total_seconds()), "abbreviation": at.tzname()}


# --- main ------------------------------------------------------------------


def provider_list(text):
    ids = list(dict.fromkeys(name.strip() for name in text.split(",")))
    unknown = [name for name in ids if name not in PROVIDERS]
    if unknown:
        raise argparse.ArgumentTypeError(f"unknown provider {unknown[0]!r} (choose from {', '.join(PROVIDERS)})")
    return ids


def switch(text):
    """A --starter-set value: the provider and the windows it is on for."""
    name, _, value = text.partition("=")
    if name in STARTERS and value in ("on", "off"):
        return name, list(OFFERED[name]) if value == "on" else []
    windows = value.split(",")
    if name not in STARTERS or not set(windows) <= set(OFFERED[name]):
        raise argparse.ArgumentTypeError(f"expected <provider>=on, off or a list of its windows, not {text!r}")
    return name, [window for window in OFFERED[name] if window in windows]


def chosen_program(text):
    """A --program value: the provider, then the path, which may hold "=" too."""
    name, sep, path = text.partition("=")
    if name not in CLIS or not sep:
        raise argparse.ArgumentTypeError(f"expected <provider>=<path>, not {text!r}")
    return name, path


def arguments(argv):
    parser = argparse.ArgumentParser(description="Report the usage limits of Claude Code, Codex, Kimi Code, OpenCode Go and Antigravity as JSON.")
    parser.add_argument("--providers", type=provider_list, default=list(PROVIDERS),
                        help="comma-separated providers to poll and report (default: claude,codex,kimi,opencode,antigravity)")
    parser.add_argument("--credits-providers", type=provider_list, default=[],
                        help="providers whose prepaid credits may be reported")
    parser.add_argument("--initial-providers", type=provider_list, default=[],
                        help="providers awaiting their first report; briefly retry connection failures")
    parser.add_argument("--retry-providers", type=provider_list, default=[],
                        help="providers to check again now after a connection failure, skipping its hold")
    parser.add_argument("--proxy-url", default="", help="loopback CLIProxyAPI server URL")
    parser.add_argument("--proxy-key-file", default="", help="private file containing the CLIProxyAPI management key")
    parser.add_argument("--proxy-auto", action="store_true", help="discover the default CLIProxyAPI server without a key")
    parser.add_argument("--direct-providers", type=provider_list, default=[],
                        help="providers whose usage is always read directly")
    parser.add_argument("--proxy-kimi-region", choices=("auto", "global", "china"), default="auto",
                        help="region of CLIProxyAPI Kimi credentials (default: auto)")
    parser.add_argument("--start", action="store_true",
                        help="run the session starter of each listed provider that is switched on and due")
    parser.add_argument("--starter-set", type=switch, action="append", default=[], metavar="PROVIDER=on|off|WINDOWS",
                        help="switch a provider's session starter on for this user for every window, none, or "
                             "the comma-separated windows named (session, week)")
    parser.add_argument("--starter-switch-only", action="store_true",
                        help="apply --starter-set without reading usage")
    parser.add_argument("--program", type=chosen_program, action="append", default=[], metavar="PROVIDER=PATH",
                        help="run the program at PATH for a provider rather than finding it; ~ is the home folder")
    args = parser.parse_args(argv)
    if any(name not in args.providers for name in args.credits_providers):
        parser.error("--credits-providers must be a subset of --providers")
    if any(name not in args.providers for name in args.initial_providers):
        parser.error("--initial-providers must be a subset of --providers")
    if any(name not in args.providers for name in args.retry_providers):
        parser.error("--retry-providers must be a subset of --providers")
    if (args.initial_providers or args.retry_providers) and (args.start or args.starter_set):
        parser.error("--initial-providers and --retry-providers are only for usage checks")
    if args.starter_switch_only and (not args.starter_set or args.start or any(on for _, on in args.starter_set)):
        parser.error("--starter-switch-only requires --starter-set with every switch off")
    return args


def main(argv=None):
    args = arguments(argv)
    ids = args.providers
    PROGRAMS.update(args.program)
    if args.starter_set:
        # A switch that can't be written stays as it was, and the report
        # shows it so, which moves the widget's switch back. The widget
        # shows the line on stderr under the switch as the reason.
        try:
            set_switches(dict(args.starter_set))
        except (Busy, OSError) as err:
            print(err, file=sys.stderr)
            for name in dict(args.starter_set):
                event("warning", name, "starter-switch-failed", why=os_why(err))
    if args.starter_switch_only:
        providers = {name: {} for name, _ in args.starter_set}
    else:
        proxy = proxy_options(args)
        starters = [name for name in ids if args.start and name in STARTERS]
        if not proxy:
            run_starters(starters)
        sources = fetchers()
        credited = [name for name in args.credits_providers if name in CREDITED]
        try:
            providers = collect({name: sources[name] for name in ids}, initial=args.initial_providers,
                                credits=credited, retrying=args.retry_providers, proxy=proxy,
                                starters=starters if proxy else ())
        except Busy as err:
            undecided = proxy[0] if proxy else ()
            providers = waiting([name for name in ids if name not in undecided], str(err), credits=credited)
            for name in undecided:
                event("warning", name, "busy", wait=LOCK_WAIT)
    report = {"fetchedAt": int(time.time()), "providers": providers, "events": EVENTS}
    attach_starters(providers, report["fetchedAt"])
    for name, entry in providers.items():
        if name in CLIS and not args.starter_switch_only:
            entry["program"] = program(name)
    # Read on every run, cached or not, so a change of clock zone shows by the
    # next poll; the cache itself never holds it.
    zone = clock_zone()
    if zone:
        show_in_zone(report["providers"], zone)
    json.dump(report, sys.stdout)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
