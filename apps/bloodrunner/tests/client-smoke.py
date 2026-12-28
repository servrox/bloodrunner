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


def verified_endpoint(url: str, ctx: int) -> None:
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open(url + "/models", timeout=5) as response:
        if json.load(response)["data"][0]["id"] != MODEL:
            raise RuntimeError("model alias mismatch")
    with opener.open(url.removesuffix("/v1") + "/props", timeout=5) as response:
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


def run_client(client: str, url: str, ctx: int) -> None:
    verified_endpoint(url, ctx)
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
            args = [executable, "--no-session", "--no-tools", "--no-extensions", "--no-skills", "--no-context-files",
                    "--thinking", "off", "--mode", "json", "-p", "--provider", "bloodrunner-local",
                    "--model", MODEL, PROMPT]
        else:
            hermes = home / "hermes"
            hermes.mkdir(mode=0o700)
            env["HERMES_HOME"] = str(hermes)
            # Explicit custom endpoint, safe mode, no inherited auth. A placeholder is not a real key.
            args = [executable, "chat", "--safe-mode", "--provider", "custom", "--base-url", url,
                    "--api-key", "bloodrunner-local", "--model", MODEL, "--reasoning", "none",
                    "--toolsets", "bloodrunner-smoke-no-tools", "--max-turns", "1", "--run-budget", "45", "--oneshot", "-Q", "-q", PROMPT]
        run = subprocess.run(args, cwd=home, env=env, capture_output=True, text=True, timeout=60, check=False)
        if run.returncode:
            raise RuntimeError(f"{client} failed with exit {run.returncode}; no fallback attempted")
        if client == "pi":
            replies = []
            for line in run.stdout.splitlines():
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                message = event.get("message", {})
                if event.get("type") == "message_end" and message.get("role") == "assistant":
                    replies.append("".join(part.get("text", "") for part in message.get("content", [])
                                           if part.get("type") == "text"))
            correct = bool(replies) and replies[-1].strip() == "BLOODRUNNER_OK"
        else:
            correct = any(line.strip() == "BLOODRUNNER_OK" for line in run.stdout.splitlines())
        if not correct:
            raise RuntimeError(f"{client} did not return the expected final response")
        print(f"{client.upper()}_OK")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("client", choices=("pi", "hermes"))
    parser.add_argument("url")
    parser.add_argument("--context", type=int, choices=(32768, 262144), required=True)
    args = parser.parse_args()
    run_client(args.client, validate_endpoint(args.url), args.context)
