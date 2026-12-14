#!/usr/bin/env python3
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import tempfile
import threading
import time
import uuid

HERE = Path(__file__).resolve().parent
REXCO = HERE / "rexco.sh"
RECEIPT = HERE / "receipt.ts"
OBSERVER = HERE / "fixtures" / "receipt-observer.ts"


def run(*args, env=None, cwd=None, input=None):
    return subprocess.run(args, env=env, cwd=cwd, input=input, text=True, capture_output=True, timeout=40)


def rex(*args, env=None):
    result = run("rex", *args, env=env)
    if result.returncode:
        raise RuntimeError(result.stderr)
    return result.stdout


def check_case(case):
    with tempfile.TemporaryDirectory(prefix="receipt-") as tmp:
        root = Path(tmp)
        state = root / "state" / "probe"
        profile = root / "agent"
        state.mkdir(parents=True)
        profile.mkdir()
        if case == "wrong-key":
            (profile / "keybindings.json").write_text(json.dumps({"tui.input.submit": "f6"}))
        launch = ["/usr/bin/env", "-i", "HOME=" + tmp, "PATH=" + os.environ["PATH"],
                  "TERM=xterm-256color", "PI_CODING_AGENT_DIR=" + str(profile),
                  "REXCO_RECEIPT_DIR=" + str(state), "REXCO_TEST_DIR=" + tmp,
                  "REXCO_TEST_STOP=" + ("1" if case == "stop-before-ack" else "0"),
                  "REXCO_TEST_INPUT=" + (case if case in ("handled", "transformed") else ""),
                  "REXCO_TEST_CONSUME=" + ("1" if case == "intercept-draft" else "0"),
                  "REXCO_TEST_EDITOR=" + ("prefilled" if case in ("prefilled", "prefilled-submitted") else "custom" if case == "custom-editor" else ""),
                  shutil.which("pi"), "--no-approve", "--no-session", "--offline", "-nt", "-ne",
                  "--no-mcp", "-ns", "-nc", "-np", "--no-themes", "-e", str(OBSERVER),
                  "--model", "receipt-fixture/fixture"]
        if case != "unsupported":
            launch += ["-e", str(RECEIPT)]
        session = json.loads(rex("new", "receipt-test-" + uuid.uuid4().hex[:12], "--json", "--shell", "none",
                                 "-c", tmp, "--keep-open", "--", *launch))
        sid = session["session_id"]
        try:
            block = json.loads(rex("session", "inspect", sid, "--json"))["windows"][0]["focused_block_id"]
            env = dict(os.environ, REX_BLOCK=block, REXCO_STATE=str(state.parent))
            for _ in range(150):
                if (root / "ready").exists() and (case == "unsupported" or (state / "receipt-endpoint.json").exists()):
                    break
                time.sleep(0.1)
            else:
                raise AssertionError("Pi did not initialize: " + rex("capture", "-b", block, "--trim", env=env)[-2000:])
            time.sleep(0.3)
            (state / "meta").write_text("block=" + block + "\ncwd=" + tmp + "\n")
            original = "NEEDS_DECISION\nQ: dummy?\n1) yes\n2) no\n"
            (state / "result.md").write_text(original)
            status = run(str(REXCO), "status", cwd=tmp, env=env)
            match = re.search(r"== probe  NEEDS_DECISION  rev=(\d+)", status.stdout)
            assert match, status.stdout + status.stderr
            if case in ("human-submitted", "prefilled-submitted"):
                if case == "human-submitted":
                    rex("send", "-b", block, "human-answer", env=env)
                rex("send-key", "-b", block, "enter", env=env)
                for _ in range(100):
                    status = run(str(REXCO), "status", cwd=tmp, env=env)
                    match = re.search(r"== probe  (?:NEEDS_DECISION|UNREPORTED)  rev=(\d+)", status.stdout)
                    if (root / "inputs").exists() and match:
                        break
                    time.sleep(0.1)
                else:
                    raise AssertionError("human input did not settle: " + status.stdout + status.stderr)
                direct = run("python3", str(HERE / "receipt-client.py"), str(state), "dummy-answer", cwd=tmp, env=env)
                assert direct.returncode == 4, direct.stdout + direct.stderr
            if case == "dialog-draft":
                rex("send", "-b", block, "/fixture-dialog", env=env)
                rex("send-key", "-b", block, "enter", env=env)
                time.sleep(0.5)
            if case in ("draft", "dialog-draft", "intercept-draft"):
                rex("send", "-b", block, "human-dummy-draft", env=env)
                time.sleep(0.3)
            if case == "dialog-draft":
                direct = run("python3", str(HERE / "receipt-client.py"), str(state), "dummy-answer", cwd=tmp, env=env)
                assert direct.returncode == 4, direct.stdout + direct.stderr
            if case == "wrong-id":
                listener = socket.socket()
                listener.bind(("127.0.0.1", 0))
                listener.listen(1)
                listener.settimeout(5)
                (state / "receipt-endpoint.json").write_text(json.dumps({"port": listener.getsockname()[1], "token": "fixture"}))
                def send_wrong_receipt():
                    with listener:
                        try:
                            connection, _ = listener.accept()
                        except TimeoutError:
                            return
                        with connection:
                            connection.recv(65536)
                            connection.sendall(b'{"id":"other","status":"received"}\n')
                thread = threading.Thread(target=send_wrong_receipt, daemon=True)
                thread.start()
            args = ("nudge", "probe", match[1]) if case == "nudge" else ("send", "probe", match[1], "dummy-answer")
            result = run(str(REXCO), *args, cwd=tmp, env=env)
            if case == "wrong-id":
                thread.join(timeout=5)
            inputs = [json.loads(line) for line in (root / "inputs").read_text().splitlines()] if (root / "inputs").exists() else []
            if case in ("correct", "wrong-key", "nudge"):
                assert result.returncode == 0, result.stdout + result.stderr
                assert len(inputs) == 1, inputs
                reply = re.search(r"received (reply-[0-9a-f]{32})", result.stdout)
                assert reply and inputs[0].startswith(f"[rexco {reply[1]}] "), (inputs, result.stdout)
                started = [json.loads(line) for line in (root / "started").read_text().splitlines()]
                assert started == inputs, (started, inputs)
                if case != "nudge":
                    assert inputs[0].endswith(" dummy-answer"), inputs
                assert (state / "result.prev").read_text() == original
            elif case in ("stop-before-ack", "wrong-id", "handled", "transformed"):
                assert result.returncode == 5, result.stdout + result.stderr
                assert len(inputs) == (0 if case == "wrong-id" else 1), inputs
                assert (state / "pending" / "result.md").read_text() == original
                after = run(str(REXCO), "status", cwd=tmp, env=env)
                assert "NEEDS_DECISION" in after.stdout and "受理不明" in after.stdout, after.stdout
                again = run(str(REXCO), "send", "probe", match[1], "dummy-answer", cwd=tmp, env=env)
                assert again.returncode != 0, again.stdout
                nudge = run(str(REXCO), "nudge", "probe", match[1], cwd=tmp, env=env)
                assert nudge.returncode != 0, nudge.stdout
                restart = run(str(REXCO), "spawn", "probe", "--", "pi", cwd=tmp, env=env, input="dummy task\n")
                assert restart.returncode == 5, restart.stdout + restart.stderr
            else:
                expected = {"draft": (4,), "prefilled": (4,), "custom-editor": (4,), "dialog-draft": (3, 4), "intercept-draft": (4,), "human-submitted": (3, 4), "prefilled-submitted": (3, 4), "unsupported": (6,)}[case]
                assert result.returncode in expected, result.stdout + result.stderr
                assert inputs == {"human-submitted": ["human-answer"], "prefilled-submitted": ["human-dummy-draft"]}.get(case, []), inputs
                assert (state / "result.md").read_text() == original
                if case in ("draft", "prefilled", "dialog-draft", "intercept-draft"):
                    screen = rex("capture", "-b", block, "--trim", env=env)
                    assert "human-dummy-draft" in screen, screen
            print("PASS", case, flush=True)
        finally:
            rex("kill", sid)


def check_spawn():
    with tempfile.TemporaryDirectory(prefix="receipt-spawn-") as tmp:
        root = Path(tmp)
        profile = root / "agent"
        profile.mkdir()
        (profile / "keybindings.json").write_text(json.dumps({
            "tui.input.submit": ["super+enter", "ctrl+enter"], "tui.input.newLine": ["enter", "shift+enter", "ctrl+j"],
        }))
        session = json.loads(rex("new", "receipt-test-" + uuid.uuid4().hex[:12], "--json", "--shell", "none",
                                 "-c", tmp, "--keep-open", "--", "/bin/sh"))
        sid = session["session_id"]
        try:
            block = json.loads(rex("session", "inspect", sid, "--json"))["windows"][0]["focused_block_id"]
            env = dict(os.environ, REX_BLOCK=block, REXCO_STATE=str(root / "state"))
            args = ("spawn", "probe", "--", "pi", "--agent-dir", str(profile), "--no-approve", "--no-session",
                    "--offline", "-nt", "-ne", "--no-mcp", "-ns", "-nc", "-np", "--no-themes",
                    "-e", str(OBSERVER), "--model", "receipt-fixture/fixture")
            started = run(str(REXCO), *args, cwd=tmp, env=env, input="dummy task\n")
            assert started.returncode == 0, started.stdout + started.stderr
            task = root / "state" / "probe"
            brief = (task / "brief.md").read_text()
            assert brief.count("## 着手前の確認（必須）") == 1, brief
            assert "dummy task" in brief, brief
            for _ in range(100):
                if (task / "receipt-endpoint.json").exists() and (task / "brief-received").exists():
                    break
                time.sleep(0.1)
            else:
                detail = run(str(REXCO), "peek", "probe", "30", cwd=tmp, env=env)
                raise AssertionError(f"spawn did not load receipt extension: files={list(task.rglob('*'))} meta={(task / 'meta').read_text()} " + detail.stdout + detail.stderr)
            sub = re.search(r"block=(\S+)", started.stdout)[1]
            rex("send-key", "-b", sub, "cmd+enter", env=env)
            for _ in range(50):
                if (task / "cmd-enter").exists():
                    break
                time.sleep(0.1)
            else:
                raise AssertionError("Pi did not observe cmd+enter")
            (task / "result.md").write_text("NEEDS_DECISION\nQ: dummy?\n1) yes\n2) no\n")
            status = run(str(REXCO), "status", cwd=tmp, env=env)
            match = re.search(r"== probe  NEEDS_DECISION  rev=(\d+)", status.stdout)
            assert match, status.stdout + status.stderr
            result = run(str(REXCO), "send", "probe", match[1], "dummy-answer", cwd=tmp, env=env)
            assert result.returncode == 0, result.stdout + result.stderr
            inputs = [json.loads(line) for line in (task / "inputs").read_text().splitlines()]
            reply = re.search(r"received (reply-[0-9a-f]{32})", result.stdout)
            assert len(inputs) == 1 and reply and inputs[0] == f"[rexco {reply[1]}] dummy-answer", inputs
            started = [json.loads(line) for line in (task / "started").read_text().splitlines()]
            assert started == inputs, (started, inputs)
            print("PASS real-spawn", flush=True)
        finally:
            rex("kill", sid)


if __name__ == "__main__":
    for case in ("correct", "nudge", "wrong-key", "stop-before-ack", "wrong-id", "handled", "transformed", "draft", "prefilled", "custom-editor", "dialog-draft", "intercept-draft", "human-submitted", "prefilled-submitted", "unsupported"):
        check_case(case)
    check_spawn()
