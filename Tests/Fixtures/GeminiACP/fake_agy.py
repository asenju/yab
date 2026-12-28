#!/usr/bin/python3 -I
"""Offline agy command used by GeminiACPTests in a fresh directory per case."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time
import uuid

binary = Path(__file__).resolve()
root = binary.parent
if binary.name != "agy" or not root.name.startswith("gemini acp "):
    sys.exit("Requires a disposable GeminiACPTests fixture directory")
uuid.UUID(root.name[len("gemini acp "):])
os.umask(0o077)
signal.alarm(12)
mode = (root / "mode").read_text().strip()
if mode not in {
    "unsupported", "initialize-error", "initialize-null", "initialize-no-newline",
    "pending", "success", "success-exit", "fragmented", "server-request",
    "already-signed-in", "misleading-success", "controlled", "no-url", "error",
    "early-exit", "exit-with-child", "logout-error", "no-logout", "long-diagnostic",
    "identity-prompt", "identity-prompt-refused", "identity-prompt-cancel",
}:
    sys.exit("Unsupported fixture mode")


def record(row):
    with (root / "calls.jsonl").open("a") as stream:
        print(json.dumps(row), file=stream)


def wait_for(name):
    while not (root / name).is_file():
        time.sleep(0.01)


def launch():
    # Exercise the launcher written by Fixture.init. It writes the URL to
    # a file for the client to read. Never invoke the system browser.
    launcher = Path(os.environ["BROWSER"]).resolve()
    page = Path(os.environ["YAB_GEMINI_PAGE"]).resolve()
    if launcher != root / "browser" or page != root / "page":
        sys.exit("Non-fixture launcher or destination")
    subprocess.run([str(launcher), "https://accounts.google.com/fixture?state=fixture%2Bstate"],
                   env={"YAB_GEMINI_PAGE": str(page)}, timeout=2, check=True)


def respond(i, result=None, error=None, newline=True, split=False):
    message = {"jsonrpc": "2.0", "id": i}
    if error:
        message["error"] = {"code": -32000, "message": error}
    else:
        message["result"] = result
    data = json.dumps(message).encode() + (b"\n" if newline else b"")
    if split:
        sys.stdout.buffer.write(data[:7])
        sys.stdout.buffer.flush()
        time.sleep(0.08)
        data = data[7:]
    sys.stdout.buffer.write(data)
    sys.stdout.buffer.flush()


def authenticate(i):
    if mode == "early-exit":
        sys.exit(1)
    if mode == "exit-with-child":
        # Keep stdout and stderr open across the initial command's exit.
        # Swift terminates this process in Fixture.close(). It also times out.
        child = subprocess.Popen(["/bin/sleep", "8"], stdin=subprocess.DEVNULL)
        (root / "child-pid").write_text(str(child.pid))
        sys.exit(1)
    if mode == "no-url":
        return
    if mode in {"error", "long-diagnostic"}:
        if mode == "long-diagnostic":
            print("x" * 12288 + "SENSITIVE_LONG_TOKEN", file=sys.stderr, flush=True)
        respond(i, error="Authentication refused")
        return
    if mode == "controlled":
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
    if mode != "already-signed-in" and not mode.startswith("identity-prompt"):
        launch()
    if mode == "pending":
        return
    if mode == "misleading-success":
        respond(i + 100, {})
        return
    if mode == "controlled":
        wait_for("complete")
    if mode == "server-request":
        print(json.dumps({"jsonrpc": "2.0", "method": "session/request_permission",
                          "id": i + 100, "params": {}}), flush=True)
        denial = json.loads(sys.stdin.readline())
        if denial.get("id") != i + 100 or denial.get("error", {}).get("code") != -32601:
            sys.exit("Expected a refusal during sign-in")
    (root / "completed").touch()
    respond(i, {}, split=mode == "fragmented")
    if mode == "controlled":
        (root / "replied").touch()
    if mode in {"success-exit", "controlled"}:
        sys.exit(0)


def acp():
    for line in sys.stdin:
        req = json.loads(line)
        i, method, params = req["id"], req["method"], req["params"]
        if req["jsonrpc"] != "2.0" or method not in {"initialize", "logout", "authenticate", "session/new"}:
            sys.exit("Unexpected request")
        record(req)
        if method == "initialize":
            if mode == "unsupported":
                sys.exit(2)
            if mode == "initialize-error":
                respond(i, error="Initialize refused")
                return
            if mode == "initialize-null":
                respond(i, None)
                return
            caps = {} if mode == "no-logout" else {"auth": {"logout": {}}}
            respond(i, {"protocolVersion": 1, "agentCapabilities": caps,
                        "authMethods": [{"id": "oauth-personal", "name": "Fixture"}]},
                    newline=mode != "initialize-no-newline")
            if mode == "initialize-no-newline":
                return
        elif method == "logout":
            if mode == "logout-error":
                respond(i, error="Logout refused")
            else:
                (root / "completed").unlink(missing_ok=True)
                respond(i, {})
        elif method == "authenticate":
            if params.get("methodId") != "oauth-personal":
                sys.exit("Unexpected authentication method")
            authenticate(i)
        elif method == "session/new":
            model = {"id": "model", "type": "select", "currentValue": "gemini-fixture",
                     "options": [{"value": "gemini-fixture", "name": "Gemini Fixture"}]}
            respond(i, {"sessionId": "offline-fixture", "configOptions": [model]})


def usage():
    (root / "checking").touch()
    if mode == "identity-prompt-cancel":
        wait_for("check-release")
    (root / "checked").touch()
    if mode == "identity-prompt-refused" or not (root / "completed").is_file():
        sys.exit("Authentication required")
    group = {"name": "Gemini Models", "buckets": [{"id": "gemini-weekly", "remaining_fraction": 0.76}]}
    print(json.dumps({"status": "SUCCESS", "command": {"name": "usage", "data": {"groups": [group]}}}))


args = sys.argv[1:]
if args not in (["acp"], ["-p", "/usage", "--output-format", "json"], ["--agent", "yab"]):
    sys.exit("Unsupported command")
record({"argv": args})
if args == ["acp"]:
    acp()
elif args[0] == "-p":
    usage()
else:
    (root / "identity-prompt").touch()
    print("? for shortcuts", flush=True)
    sys.stdin.readline()
