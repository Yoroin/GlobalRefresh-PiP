"""Read-only QA for one self-signed Control Center cold start after installation."""
import argparse
import re
import subprocess
from datetime import datetime, timedelta

BUNDLE = "com.yoroin.globalrefresh"
INTENTS = ("SetSelfWindow", "RefreshSelfControlStatus")
STAMP = r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}"
SYSTEM = re.compile(rf"^({STAMP})\s+\w+\s+(\w+)\[([^]]+)\] (.*)$")
APP = re.compile(rf"^[^|]+\((\d+)\) \| ({STAMP}) \| .*? \| .*? \| pip_swift/[^|]+ \| (.*)$")
FILTER = '''(process == "linkd" AND (eventMessage CONTAINS "com.yoroin.globalrefresh"
 OR eventMessage CONTAINS "SetSelfWindow" OR eventMessage CONTAINS "RefreshSelfControlStatus"))
 OR (process IN {"chronod", "pip_swift", "siriactionsd"} AND eventMessage CONTAINS "SetSelfWindow")
 OR (process == "RefreshWidget" AND eventMessage CONTAINS "Control read status=")'''


def system_events(lines):
    requests = {}
    for line in lines:
        match = SYSTEM.match(line)
        if not match:
            continue
        stamp, proc, thread, msg = match.groups()
        time = datetime.fromisoformat(stamp)
        if proc == "linkd":
            if f"[{BUNDLE}] Inserting canonical bundle" in msg:
                yield time, "indexed"
            for intent in INTENTS:
                if msg.endswith(f"Request from {BUNDLE}.widget for AppIntent:{intent}"):
                    requests[thread, intent] = time
                if "Decoded" in msg and intent in msg:
                    start = requests.pop((thread, intent), None)
                    if start and timedelta() <= time - start < timedelta(seconds=1):
                        yield time, intent
        elif proc == "siriactionsd" and f"SetSelfWindow" in msg and f"\x60{BUNDLE}\x60" in msg and "only allowed in app" in msg:
            yield time, "host"
        elif proc == "chronod" and "identifier: SetSelfWindow," in msg:
            if "Starting to run action:" in msg:
                yield time, "tap"
            if "Successfully ran action:" in msg:
                yield time, "completed"
        elif proc == "pip_swift" and "Invoking SetSelfWindow.perform()" in msg:
            yield time, "perform"
        elif proc == "RefreshWidget" and f"[{BUNDLE}.widget:WindowControl]" in msg:
            if re.search(r"Control read status=运行中 age=[01]s replied=true\b", msg):
                yield time, "live-reply"


def app_events(lines, build):
    markers = {
        "Home viewDidLoad;": "launch",
        "Control decision: target=true resolved=true": "decision",
        "Control Center: target=true, active=false": "open",
        "PiP did start": "pip",
        "Widget state: active=true, write=0, readback=true, suspended=false": "shared-state",
        "Control settled: published, target=true, applied=true": "published",
    }
    for line in lines:
        match = APP.match(line)
        if match and match[1] == build:
            time, msg = datetime.fromisoformat(match[2]), match[3]
            if msg.startswith("Session started:"):
                yield time, "0.1pt" if re.search(r"\bheight=0\.10*(?:,|$)", msg) else "wrong-height"
            for prefix, kind in markers.items():
                if msg.startswith(prefix):
                    yield time, kind


def check(events, start, end):
    events = sorted(set((t, k) for t, k in events if start <= t < end))
    times = {}
    for time, kind in events:
        times.setdefault(kind, []).append(time)
    for kind in ("indexed", *INTENTS, "host", "tap", "launch", "perform", "decision", "open",
                 "0.1pt", "pip", "shared-state", "published", "completed", "live-reply"):
        if kind not in times:
            raise ValueError("missing evidence: " + kind)
    if "wrong-height" in times or any(len(times[k]) != 1 for k in ("tap", "launch", "perform", "open", "0.1pt", "pip")):
        raise ValueError("ambiguous session or wrong height; select one cold start")
    tap = times["tap"][0]
    index = max(times["indexed"])
    if not all(any(index <= t <= tap for t in times[k]) for k in (*INTENTS, "host")):
        raise ValueError("no matching registration and routing before tap")
    if not tap <= times["launch"][0] <= times["perform"][0]:
        raise ValueError("app started outside the control action")
    last = tap
    for kind in ("perform", "decision", "open", "0.1pt", "pip", "shared-state", "published", "completed", "live-reply"):
        last = next((t for t in times[kind] if t >= last), None)
        if last is None or last - tap > timedelta(seconds=10):
            raise ValueError("out of order or late: " + kind)
    return (last - tap).total_seconds()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", required=True)
    parser.add_argument("--start", type=datetime.fromisoformat, required=True, help="local time just before installation")
    parser.add_argument("--end", type=datetime.fromisoformat, required=True, help="local time just after a single tap test")
    parser.add_argument("app_log")
    parser.add_argument("archives", nargs="+")
    args = parser.parse_args()
    if args.start >= args.end or args.start.tzinfo or args.end.tzinfo:
        parser.error("use a bounded local time range without offsets")
    events = []
    for archive in args.archives:
        logs = subprocess.check_output([
            "/usr/bin/log", "show", "--archive", archive, "--style", "compact", "--timezone", "local",
            "--info", "--debug", "--start", str(args.start), "--end", str(args.end), "--predicate", FILTER,
        ], text=True)
        events.extend(system_events(logs.splitlines()))
    with open(args.app_log, encoding="utf-8") as source:
        events.extend(app_events(source, args.build))
    try:
        delay = check(events, args.start, args.end)
    except ValueError as exc:
        parser.exit(1, f"NOT VERIFIED: {exc}\n")
    print(f"PASS {args.build}: registration, single cold start, 0.1 pt PiP, shared state and live reply in {delay:.3f}s")
    print("Confirm the visible window and switch separately. Logs cannot prove screen contents.")


if __name__ == "__main__":
    main()
