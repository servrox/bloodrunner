"""Isolated, untimed functional Pi OR Hermes smoke. No login, installed profile or fallback."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import urllib.parse
import urllib.request

MODEL = "qwen4-35b-a3b-uncensored"
PROMPT = "Reply with exactly BLOODRUNNER_OK. Do not use any tools. /no_think"


def validate_endpoint(url: str) -> str:
    parsed = urllib.parse.urlsplit(url)
    if (parsed.scheme != "http" or parsed.hostname != "127.0.0.1"
            or parsed.port is None or parsed.port in (1337, 18089)
            or parsed.username or parsed.password or parsed.path != "/v1"
            or parsed.query or parsed.fragment):
        raise ValueError("use Bloodrunner's exact READY loopback /v1 URL")
    return url


def verified_endpoint(url: str, ctx: int, timeout=5) -> None:
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args):
            return None

    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    with opener.open(url + "/models", timeout=timeout) as response:
        if json.load(response)["data"][0]["id"] != MODEL:
            raise RuntimeError("model alias mismatch")
    with opener.open(url.removesuffix("/v1") + "/props", timeout=timeout) as response:
        if json.load(response)["default_generation_settings"]["n_ctx"] != ctx:
            raise RuntimeError("context mismatch")


def isolated_env(home: Path) -> dict[str, str]:
    # Only loader/locale/runtime necessities. Never inherit provider credentials or profile paths.
    env = {k: os.environ[k] for k in ("PATH", "LANG", "LC_ALL", "LD_LIBRARY_PATH", "TERM") if k in os.environ}
    env.update(HOME=str(home), XDG_CONFIG_HOME=str(home / "config"),
               XDG_CACHE_HOME=str(home / "cache"), XDG_DATA_HOME=str(home / "data"),
               NO_PROXY="127.0.0.1,localhost", no_proxy="127.0.0.1,localhost",
               DO_NOT_TRACK="1", PYTHONNOUSERSITE="1")
    return env


def pi_turn(process, prompt, *, cancel=False, tool=False):
    def send(command):
        process.stdin.write(json.dumps(command).encode() + b"\n")
        process.stdin.flush()

    send({"type": "prompt", "message": prompt})
    streamed = interrupted = False
    calls = 0
    answer = ""
    for line in process.stdout:
        event = json.loads(line)
        kind = event["type"]
        if kind == "response" and not event["success"]:
            raise RuntimeError("Pi rejected RPC request")
        if kind == "message_update":
            delta = event["assistantMessageEvent"]
            if delta["type"] == "text_delta" and delta["delta"]:
                streamed = True
                if cancel and not interrupted:
                    send({"type": "abort"})
                    interrupted = True
        if kind == "tool_execution_end":
            calls += 1
            if (not tool or calls > 1 or event["toolName"] != "ping" or event["isError"]
                    or event["result"]["content"][0]["text"] != "PONG_7"):
                raise RuntimeError("Unexpected Pi tool result")
        if kind == "message_end" and event["message"]["role"] == "assistant":
            msg = event["message"]
            answer = "".join(p["text"] for p in msg["content"] if p["type"] == "text")
            if msg.get("stopReason") == "error":
                raise RuntimeError("Pi provider error")
        if kind == "agent_settled":
            expected = "PONG_7" if tool else "BLOODRUNNER_OK"
            if (not streamed or event["aborted"] != cancel or calls != int(tool)
                    or (not cancel and answer.strip() != expected)):
                raise RuntimeError("Pi stream, abort, tool or answer mismatch")
            return
    raise RuntimeError("Pi exited before completing the request")


def qualify_pi(args, home, env, no_timeout=False):
    from threading import Timer

    with subprocess.Popen(args, cwd=home, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as process:
        timer = Timer(120, process.kill)
        if not no_timeout:
            timer.start()
        try:
            pi_turn(process, PROMPT)
            pi_turn(process, "Call ping once with value 7. Reply only with its result. /no_think", tool=True)
            pi_turn(process, "Write the numbers 1 to 200 in full, one per line. /no_think", cancel=True)
            pi_turn(process, PROMPT)
            process.stdin.close()
            if process.wait(timeout=None if no_timeout else 5):
                raise RuntimeError("Pi shutdown failed")
        finally:
            timer.cancel()
            if process.poll() is None:
                process.kill()
    print("PI_OK STREAM_OK PING_OK CANCEL_OK RECOVERY_OK")


def run_client(client: str, url: str, ctx: int, no_timeout=False) -> None:
    verified_endpoint(url, ctx, None if no_timeout else 5)
    executable = shutil.which(client)
    if executable is None:
        raise RuntimeError(f"{client} client is unavailable")
    with tempfile.TemporaryDirectory(prefix="bloodrunner-client-") as directory:
        home = Path(directory)
        env = isolated_env(home)
        if client == "pi":
            agent = home / "pi"
            agent.mkdir(mode=0o700)
            (agent / "models.json").write_text(json.dumps({"providers": {"bloodrunner-local": {
                "baseUrl": url, "api": "openai-completions",
                "apiKey": "BLOODRUNNER_LOCAL_TOKEN", "authHeader": True,
                "models": [{"id": MODEL, "contextWindow": ctx, "maxTokens": 256}],
            }}}))
            env.update(PI_CODING_AGENT_DIR=str(agent), BLOODRUNNER_LOCAL_TOKEN="bloodrunner-local")
            env["PI_OFFLINE"] = "1"
            args = [executable, "--no-session", "--no-builtin-tools", "--no-mcp",
                    "--no-extensions", "-e", str(Path(__file__).resolve().with_name("ping.mjs")),
                    "--tools", "ping", "--no-skills", "--no-context-files", "--no-prompt-templates",
                    "--thinking", "off", "--mode", "rpc", "--provider", "bloodrunner-local",
                    "--model", MODEL]
            return qualify_pi(args, home, env, no_timeout)
        else:
            hermes = home / "hermes"
            hermes.mkdir(mode=0o700)
            env["HERMES_HOME"] = str(hermes)
            # Explicit custom endpoint, safe mode, no inherited auth. A placeholder is not a real key.
            args = [executable, "chat", "--safe-mode", "--provider", "custom", "--base-url", url,
                    "--api-key", "bloodrunner-local", "--model", MODEL, "--reasoning", "none",
                    "--toolsets", "bloodrunner-smoke-no-tools", "--max-turns", "1", "--run-budget", "45", "--oneshot", "-Q", "-q", PROMPT]
        run = subprocess.run(args, cwd=home, env=env, capture_output=True, text=True, timeout=None if no_timeout else 60, check=False)
        if run.returncode:
            raise RuntimeError(f"{client} failed with exit {run.returncode}; no fallback attempted")
        correct = any(line.strip() == "BLOODRUNNER_OK" for line in run.stdout.splitlines())
        if not correct:
            raise RuntimeError(f"{client} did not return the expected final response")
        print(f"{client.upper()}_OK")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("client", choices=("pi", "hermes"))
    parser.add_argument("url")
    parser.add_argument("--context", type=int, choices=(32768, 262144), required=True)
    parser.add_argument("--no-timeout", action="store_true")
    args = parser.parse_args()
    run_client(args.client, validate_endpoint(args.url), args.context, args.no_timeout)
