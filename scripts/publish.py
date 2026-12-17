#!/usr/bin/env python3
"""一键发布剪贴簿新版本到 GitHub（Release 更新包 + appcast.json）。

用法：
  ./scripts/publish.sh                       # 自动递增 patch 版本并发布
  ./scripts/publish.sh "修复说明"             # 自动递增 patch 版本，带更新说明
  ./scripts/publish.sh minor "新增功能说明"   # 递增 minor
  ./scripts/publish.sh 1.2.0 "更新说明"       # 指定版本号
  ./scripts/publish.sh --local 1.1.0 "说明"   # 只本地构建 zip + appcast.json，不上传

环境：
  GitHub Token 从 GH_TOKEN、~/.dsh/github-token、~/.zshrc 的 GITHUB_TOKEN、环境变量 GITHUB_TOKEN
  中按顺序尝试，自动选用第一个有效凭据；不会写入任何仓库文件。
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

OWNER = "Badegg404"
REPO = "ClipboardRecorder"
REPO_URL = f"https://github.com/{OWNER}/{REPO}"
API = "https://api.github.com"
ROOT = Path(__file__).resolve().parent.parent
APP_NAME = "剪贴簿"
APP_PATH = ROOT / "build" / f"{APP_NAME}.app"
VERSION_FILE = ROOT / "VERSION"
BUILD_FILE = ROOT / "BUILD_NUMBER"
APPCAST_FILE = ROOT / "appcast.json"
SEMVER_RE = re.compile(r"^v?(\d+)\.(\d+)\.(\d+)$")


def die(msg: str, code: int = 1) -> None:
    print(f"错误：{msg}", file=sys.stderr)
    sys.exit(code)


def read_text(path: Path, default: str = "") -> str:
    try:
        return path.read_text(encoding="utf-8").strip()
    except OSError:
        return default


def parse_args(argv: list[str]):
    local_only = False
    args = list(argv)
    if "--local" in args:
        local_only = True
        args.remove("--local")
    if not args:
        return local_only, None, "功能更新与问题修复"
    first = args[0]
    if SEMVER_RE.match(first) or first in ("patch", "minor", "major"):
        version_spec = first
        notes = " ".join(args[1:]).strip() or "功能更新与问题修复"
    else:
        version_spec = None
        notes = " ".join(args).strip() or "功能更新与问题修复"
    return local_only, version_spec, notes


def bump_version(current: str, spec: str) -> str:
    m = SEMVER_RE.match(current)
    if not m:
        die(f"当前 VERSION 无法解析：{current}")
    major, minor, patch = (int(x) for x in m.groups())
    if spec == "major":
        return f"{major + 1}.0.0"
    if spec == "minor":
        return f"{major}.{minor + 1}.0"
    if spec == "patch":
        return f"{major}.{minor}.{patch + 1}"
    m2 = SEMVER_RE.match(spec)
    if not m2:
        die(f"版本号格式无效：{spec}（应为 x.y.z 或 patch/minor/major）")
    return ".".join(str(int(x)) for x in m2.groups())


def is_higher_version(new_ver: str, old_ver: str) -> bool:
    def parts(v: str):
        m = SEMVER_RE.match(v)
        return tuple(int(x) for x in m.groups()) if m else (0, 0, 0)
    return parts(new_ver) > parts(old_ver)


def token_candidates() -> list[tuple[str, str]]:
    candidates: list[tuple[str, str]] = []
    if os.environ.get("GH_TOKEN"):
        candidates.append(("GH_TOKEN", os.environ["GH_TOKEN"].strip()))
    token_file = Path.home() / ".dsh" / "github-token"
    if token_file.is_file():
        try:
            val = token_file.read_text(encoding="utf-8").strip()
            if val:
                candidates.append((str(token_file), val))
        except OSError:
            pass
    zshrc = Path.home() / ".zshrc"
    if zshrc.is_file():
        try:
            for line in zshrc.read_text(encoding="utf-8", errors="ignore").splitlines():
                m = re.match(r"^\s*export\s+GITHUB_TOKEN=(.+?)\s*$", line)
                if m:
                    val = m.group(1).strip().strip('"').strip("'")
                    if val:
                        candidates.append(("~/.zshrc GITHUB_TOKEN", val))
        except OSError:
            pass
    if os.environ.get("GITHUB_TOKEN"):
        candidates.append(("GITHUB_TOKEN", os.environ["GITHUB_TOKEN"].strip()))
    # 去重保序
    seen = set()
    out = []
    for src, val in candidates:
        if val and val not in seen:
            seen.add(val)
            out.append((src, val))
    return out


def api(method: str, url: str, token: str, payload=None, raw: bytes | None = None,
        content_type: str = "application/json", timeout: int = 60):
    headers = {
        "Authorization": f"token {token}",
        "Accept": "application/vnd.github+json",
        "User-Agent": "ClipboardRecorder-Publisher",
    }
    if raw is not None:
        data = raw
        headers["Content-Type"] = content_type
    elif payload is not None:
        data = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/json"
    else:
        data = None
    req = urllib.request.Request(url, method=method, data=data, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read()
            return resp.status, (json.loads(body.decode("utf-8")) if body else None)
    except urllib.error.HTTPError as e:
        body = e.read()
        try:
            parsed = json.loads(body.decode("utf-8")) if body else None
        except Exception:
            parsed = body.decode("utf-8", errors="replace")
        return e.code, parsed
    except Exception as e:
        return 0, {"message": str(e)}


def find_valid_token():
    for src, token in token_candidates():
        status, data = api("GET", f"{API}/user", token)
        if status == 200 and isinstance(data, dict):
            return token, src, data.get("login", "")
        print(f"提示：{src} 的 GitHub Token 无效（HTTP {status}），继续尝试其它来源…")
    return None, None, None


def build_and_package(version: str) -> tuple[Path, str]:
    print(f"== 构建 v{version} ==")
    subprocess.run([str(ROOT / "scripts" / "build.sh")], cwd=str(ROOT), check=True)
    if not APP_PATH.is_dir():
        die(f"构建后未找到应用：{APP_PATH}")
    info_plist = APP_PATH / "Contents" / "Info.plist"
    got = subprocess.check_output(
        ["/usr/libexec/PlistBuddy", "-c", "Print :CFBundleShortVersionString", str(info_plist)]
    ).decode().strip()
    if got != version:
        die(f"应用版本号不一致：期望 {version}，实际 {got}")

    zip_path = ROOT / "build" / f"ClipboardRecorder-{version}.zip"
    if zip_path.exists():
        zip_path.unlink()
    print(f"== 打包 {zip_path.name} ==")
    subprocess.run(["ditto", "-c", "-k", "--keepParent", str(APP_PATH), str(zip_path)], check=True)
    sha = hashlib.sha256(zip_path.read_bytes()).hexdigest()
    print(f"   sha256: {sha}")
    return zip_path, sha


def write_local_appcast(version: str, url: str, sha: str, notes: str) -> bytes:
    appcast = {
        "version": version,
        "url": url,
        "sha256": sha,
        "notes": notes,
        "minOS": "13.0",
    }
    data = (json.dumps(appcast, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    APPCAST_FILE.write_bytes(data)
    return data


def upload_release(version: str, zip_path: Path, notes: str, token: str):
    tag = f"v{version}"
    asset_name = zip_path.name
    release_body = (
        f"## 剪贴簿 v{version}\n\n{notes}\n\n"
        f"### 安装/升级\n"
        f"- 已安装用户：菜单栏或设置里点击「检查更新…」，发现新版本后点击「下载并安装」即可自动替换并重启。\n"
        f"- 首次安装：下载本页 zip 解压后把「剪贴簿.app」拖入「应用程序」；首次打开如被 Gatekeeper 拦截，右键应用选择「打开」一次即可。\n"
    )
    status, release = api("GET", f"{API}/repos/{OWNER}/{REPO}/releases/tags/{tag}", token)
    if status == 404:
        print(f"== 创建 Release {tag} ==")
        status, release = api(
            "POST", f"{API}/repos/{OWNER}/{REPO}/releases", token,
            payload={
                "tag_name": tag,
                "target_commitish": "main",
                "name": f"剪贴簿 v{version}",
                "body": release_body,
                "draft": False,
                "prerelease": False,
            },
        )
    elif status == 200:
        print(f"== 更新已有 Release {tag} ==")
        status, release = api(
            "PATCH", f"{API}/repos/{OWNER}/{REPO}/releases/{release['id']}", token,
            payload={"name": f"剪贴簿 v{version}", "body": release_body},
        )
    if status not in (200, 201) or not isinstance(release, dict) or "id" not in release:
        die(f"创建/更新 Release 失败：HTTP {status} {release}")

    # 删除同名旧资源，支持同版本重新发布
    status, assets = api("GET", f"{API}/repos/{OWNER}/{REPO}/releases/{release['id']}/assets", token)
    if status == 200 and isinstance(assets, list):
        for a in assets:
            if a.get("name") == asset_name:
                api("DELETE", f"{API}/repos/{OWNER}/{REPO}/releases/assets/{a['id']}", token)
    print(f"== 上传更新包 {asset_name} ==")
    upload_url = f"https://uploads.github.com/repos/{OWNER}/{REPO}/releases/{release['id']}/assets?name={urllib.parse.quote(asset_name)}"
    status, asset = api("POST", upload_url, token, raw=zip_path.read_bytes(),
                        content_type="application/zip", timeout=300)
    if status not in (200, 201) or not isinstance(asset, dict) or "browser_download_url" not in asset:
        die(f"上传更新包失败：HTTP {status} {asset}")
    return release, asset


def update_appcast(version: str, appcast_bytes: bytes, token: str):
    path = "appcast.json"
    contents_url = f"{API}/repos/{OWNER}/{REPO}/contents/{path}"
    status, info = api("GET", contents_url, token)
    sha = info.get("sha") if status == 200 and isinstance(info, dict) else None
    payload = {
        "message": f"release: v{version}",
        "content": base64.b64encode(appcast_bytes).decode("ascii"),
        "branch": "main",
    }
    if sha:
        payload["sha"] = sha
    status, res = api("PUT", contents_url, token, payload=payload)
    if status not in (200, 201):
        die(f"更新 appcast.json 失败：HTTP {status} {res}")


def main():
    local_only, version_spec, notes = parse_args(sys.argv[1:])
    current = read_text(VERSION_FILE, "1.0.2")
    if version_spec is None:
        version = bump_version(current, "patch")
    elif version_spec in ("patch", "minor", "major"):
        version = bump_version(current, version_spec)
    else:
        version = bump_version(current, version_spec)
        if not (is_higher_version(version, current) or version == current):
            die(f"新版本 {version} 不能低于当前版本 {current}")

    token = None
    if not local_only:
        token, token_src, login = find_valid_token()
        if not token:
            die(
                "没有可用的 GitHub Token（本地 ~/.dsh/github-token 与 ~/.zshrc 中的 GITHUB_TOKEN 均已失效）。\n"
                "请到 GitHub → Settings → Developer settings → Personal access tokens 重新生成（需要 repo 权限），"
                "更新 ~/.dsh/github-token（chmod 600）或 ~/.zshrc 后重试。"
            )
        if login != OWNER:
            die(f"当前 Token 属于账号 {login}，不是目标账号 {OWNER}")
        print(f"== GitHub 凭据有效：{login}（来源：{token_src}）==")

    old_ver = current
    if version != current:
        old_build = int(read_text(BUILD_FILE, "0") or "0")
        VERSION_FILE.write_text(version + "\n", encoding="utf-8")
        BUILD_FILE.write_text(str(old_build + 1) + "\n", encoding="utf-8")
        notes_full = notes
    else:
        notes_full = notes

    zip_path, sha = build_and_package(version)
    asset_url = f"{REPO_URL}/releases/download/v{version}/{zip_path.name}"
    appcast_bytes = write_local_appcast(version, asset_url, sha, notes_full)
    print(f"== 本地 appcast.json 已更新（v{version}）==")
    print(json.dumps(json.loads(appcast_bytes.decode("utf-8")), ensure_ascii=False, indent=2))

    if local_only:
        print("\n✅ 本地发布产物已生成（未上传 GitHub）：")
        print(f"   更新包：{zip_path}")
        print(f"   清单：  {APPCAST_FILE}")
        print(f"   当前版本：{old_ver} -> {version}")
        return

    release, asset = upload_release(version, zip_path, notes_full, token)
    published_url = asset["browser_download_url"]
    # 使用 GitHub 返回的真实下载地址刷新 appcast 并上传
    appcast_bytes = write_local_appcast(version, published_url, sha, notes_full)
    update_appcast(version, appcast_bytes, token)
    print("\n✅ 发布完成：")
    print(f"   Release：{release.get('html_url', REPO_URL + '/releases')}")
    print(f"   更新包： {published_url}")
    print(f"   appcast：https://raw.githubusercontent.com/{OWNER}/{REPO}/main/appcast.json")
    print(f"   版本：   {old_ver} -> {version}")
    print("   已安装用户打开应用后自动检查，或在菜单/设置点击「检查更新…」→「下载并安装」即可。")


if __name__ == "__main__":
    main()
