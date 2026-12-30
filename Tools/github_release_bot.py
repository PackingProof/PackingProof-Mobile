"""Run mobile release commands with a fresh, repository-scoped GitHub App token."""

import base64
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request


REPO = "PackingProof/PackingProof-Mobile"
REMOTE = f"https://github.com/{REPO}.git"


def encode(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=")


def installation_token():
    root = Path(os.environ.get("PACKINGPROOF_GITHUB_RELEASE_BOT_DIR") or
                Path.home() / ".config/PackingProof/github-apps/packingproof-release-bot")
    app = json.loads((root / "app.json").read_text(encoding="utf-8-sig"))
    key = root / (app.get("private_key_file") or "private-key.pem")
    openssl = shutil.which("openssl")
    if not openssl and sys.platform == "win32":
        # Git for Windows ships OpenSSL outside the default PowerShell PATH.
        openssl = Path(shutil.which("git") or "git").resolve().parents[1] / "usr/bin/openssl.exe"
    if not openssl or not Path(openssl).is_file() or not key.is_file():
        raise RuntimeError("请检查 OpenSSL 和 GitHub App 私钥配置")
    now = int(time.time())
    claims = {"iat": now - 60, "exp": now + 540, "iss": str(app["app_id"])}
    unsigned = encode(b'{"alg":"RS256","typ":"JWT"}') + b"." + encode(json.dumps(claims).encode())
    signature = subprocess.run(
        [str(openssl), "dgst", "-sha256", "-sign", str(key)],
        input=unsigned, capture_output=True, check=True,
    ).stdout
    jwt = (unsigned + b"." + encode(signature)).decode("ascii")
    request = urllib.request.Request(
        f"https://api.github.com/app/installations/{int(app['installation_id'])}/access_tokens",
        data=json.dumps({"repositories": [REPO.split("/")[1]],
                         "permissions": {"contents": "write"}}).encode(),
        headers={"Authorization": "Bearer " + jwt, "Content-Type": "application/json",
                 "User-Agent": "PackingProof-Release-Bot"},
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        result = json.load(response)
    token = result.get("token")
    if not token or result.get("permissions", {}).get("contents") != "write":
        raise RuntimeError("请检查发布机器人对手机版仓库的内容写入权限")
    return token


def rc_push_args(tag, confirm):
    if not re.fullmatch(r"v\d+\.\d+\.\d+\+\d+", tag):
        raise RuntimeError("需要完整的手机版发布标签")

    def git(*args):
        return subprocess.check_output(
            ["git", "--no-replace-objects", *args], text=True).strip()

    branch = "refs/heads/release/rc"
    ref = "refs/tags/" + tag
    commit = git("rev-parse", "--verify", branch)
    if (git("rev-parse", "--is-shallow-repository") != "false" or
            git("rev-parse", "--verify", ref) != commit or
            set(git("log", "--format=%T", commit).splitlines()) !=
            {"4b825dc642cb6eb9a060e54bf8d69288fbee4904"}):
        raise RuntimeError("只能推送与轻量标签一致的独立空历史 release/rc")
    print(f"{REMOTE} release/rc {tag} {commit}", flush=True)
    return ["git", "-c", "push.followTags=false", "push", "--atomic",
            *([] if confirm else ["--dry-run"]), REMOTE,
            f"{commit}:{branch}", f"{commit}:{ref}"]


def source_push_args(tag, confirm):
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+\+[0-9]+", tag):
        raise RuntimeError("需要完整的手机版发布标签")

    def git(*args):
        return subprocess.check_output(
            ["git", "--no-replace-objects", *args], encoding="utf-8").strip()

    commit = git("rev-parse", "--verify", f"refs/tags/source-{tag}^{{commit}}")
    if (git("rev-parse", "--is-shallow-repository") != "false" or
            f"version: {tag[1:]}" not in git("show", f"{commit}:pubspec.yaml").splitlines()):
        raise RuntimeError("需要完整的构建历史且版本必须与源码标签一致")
    print(f"{REMOTE} {tag} {commit} source+history", flush=True)
    return ["git", "-c", "push.followTags=false", "push",
            *([] if confirm else ["--dry-run"]), REMOTE, f"{commit}:refs/tags/{tag}"]


def run(args):
    env = os.environ.copy()
    for name in ("GH_TOKEN", "GITHUB_TOKEN", "GH_DEBUG", "GH_HOST"):
        env.pop(name, None)
    push = {"push-rc": rc_push_args, "push-source": source_push_args}
    if len(args) in (2, 3) and args[0] in push and args[2:] in ([], ["--confirm"]):
        command = push[args[0]](args[1], len(args) == 3)
        auth = base64.b64encode(("x-access-token:" + installation_token()).encode()).decode()
        env.update(GIT_TERMINAL_PROMPT="0", GIT_CONFIG_COUNT="2",
                   GIT_CONFIG_KEY_0="credential.helper", GIT_CONFIG_VALUE_0="",
                   GIT_CONFIG_KEY_1=f"http.{REMOTE}.extraheader",
                   GIT_CONFIG_VALUE_1="Authorization: Basic " + auth)
    else:
        if args == ["check"]:
            command = ["gh", "api", f"repos/{REPO}/releases", "--silent"]
        elif args[:1] == ["release"] and args[1:2] in (["view"], ["create"], ["upload"]):
            command = ["gh", *args, "--repo", REPO]
        else:
            raise RuntimeError("仅支持 check、release view/create/upload 或 push-source/push-rc TAG [--confirm]")
        env.update(GH_TOKEN=installation_token(), GH_HOST="github.com", GH_PROMPT_DISABLED="1")
    return subprocess.run(command, env=env).returncode


if __name__ == "__main__":
    try:
        sys.exit(run(sys.argv[1:]))
    except urllib.error.HTTPError as error:
        print(f"GitHub App 签发失败（HTTP {error.code}），请检查安装权限和系统时间", file=sys.stderr)
    except urllib.error.URLError:
        print("无法连接 GitHub App 服务，请检查网络", file=sys.stderr)
    except (OSError, KeyError, ValueError, TypeError, subprocess.CalledProcessError):
        print("请检查 GitHub App 配置、私钥、工具链和本地引用", file=sys.stderr)
    except RuntimeError as error:
        print(error, file=sys.stderr)
    sys.exit(1)
