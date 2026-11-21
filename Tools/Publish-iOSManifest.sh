#!/bin/bash
# 在 TestFlight 上传成功后，把 iOS 平台最新构建发布为 Release 附件。
#
#   ./Tools/Publish-iOSManifest.sh [tag] [build-manifest.json]
#
# 电脑端只从 ios-latest.json 判断 iOS 推荐更新；没有这个附件就不向 iOS
# 下发“发现新版”。Android 继续使用 build-manifest.json，两者互不兜底。

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

REPO_SLUG="PackingProof/PackingProof-Mobile"
TAG="${1:-}"
if [ -z "$TAG" ]; then
  TAG="$(git describe --tags --exact-match 2>/dev/null || true)"
fi
if [ -z "$TAG" ]; then
  echo "当前提交没有精确 tag，无法发布 ios-latest.json" >&2
  exit 1
fi

BUILD_MANIFEST="${2:-dist/ios/build-manifest.json}"
if [ ! -f "$BUILD_MANIFEST" ]; then
  echo "找不到 iOS 构建清单：${BUILD_MANIFEST}" >&2
  exit 1
fi

OUTPUT_DIR="$(dirname "$BUILD_MANIFEST")"
IOS_MANIFEST="$OUTPUT_DIR/ios-latest.json"

python3 - "$BUILD_MANIFEST" "$IOS_MANIFEST" "$TAG" <<'PY'
import json
import sys
from pathlib import Path

source = Path(sys.argv[1])
target = Path(sys.argv[2])
tag = sys.argv[3]
data = json.loads(source.read_text(encoding="utf-8"))

version_name = str(data.get("versionName", "")).strip()
build_number = int(data.get("versionCode", 0))
revision = str(data.get("revision", "")).strip()
built_at = str(data.get("builtAtUtc", "")).strip()
if not version_name or build_number <= 0:
    raise SystemExit("iOS build-manifest.json 缺少 versionName/versionCode")
if not revision or not built_at:
    raise SystemExit("iOS build-manifest.json 缺少 revision/builtAtUtc")

target.write_text(
    json.dumps(
        {
            "schemaVersion": 1,
            "platform": "ios",
            "versionName": version_name,
            "buildNumber": build_number,
            "sourceRevision": revision,
            "publishedAtUtc": built_at,
            "testFlightUrl": "https://testflight.apple.com/join/KR4qNs6t",
            "releaseTag": tag,
        },
        ensure_ascii=False,
        indent=2,
    )
    + "\n",
    encoding="utf-8",
)
PY

echo "iOS 清单已生成：${IOS_MANIFEST}"

NOTES_FILE="$REPO_ROOT/RELEASE_NOTES-${TAG}.md"
if [ -f "$NOTES_FILE" ]; then
  RELEASE_NOTES="$(cat "$NOTES_FILE")"
else
  RELEASE_NOTES="iOS TestFlight build ${TAG}"
fi

# GitHub 只接受显式提供的机器人 token，不回退个人 gh 登录态。
if [ -n "${GH_TOKEN:-}" ] || [ -n "${GITHUB_TOKEN:-}" ]; then
  if ! gh release view "$TAG" --repo "$REPO_SLUG" >/dev/null 2>&1; then
    gh release create "$TAG" "$IOS_MANIFEST" \
      --repo "$REPO_SLUG" \
      --title "$TAG iOS" \
      --notes "$RELEASE_NOTES"
  else
    gh release upload "$TAG" "$IOS_MANIFEST" --repo "$REPO_SLUG" --clobber
  fi
  echo "GitHub 已上传：ios-latest.json"
else
  echo "未设置 GH_TOKEN/GITHUB_TOKEN，跳过 GitHub iOS 清单上传"
fi

BOT_TOKEN_FILE="${PACKINGPROOF_GITEE_RELEASE_BOT_TOKEN_FILE:-$HOME/.config/PackingProof/gitee-release-bot/token.txt}"
if [ -f "$BOT_TOKEN_FILE" ]; then
  export GITEE_TOKEN="$(tr -d '\r\n' < "$BOT_TOKEN_FILE")"
elif [ -n "${GITEE_RELEASE_TOKEN:-}" ]; then
  export GITEE_TOKEN="$GITEE_RELEASE_TOKEN"
else
  echo "缺少 Gitee Release Bot token，无法上传 ios-latest.json" >&2
  exit 1
fi

if ! gitee release list --repo "$REPO_SLUG" >/dev/null 2>&1; then
  echo "Gitee Release Bot 认证失败" >&2
  exit 1
fi

if ! gitee release view "$TAG" --repo "$REPO_SLUG" >/dev/null 2>&1; then
  gitee release create \
    --repo "$REPO_SLUG" \
    --tag "$TAG" \
    --target main \
    --name "$TAG iOS" \
    --notes "$RELEASE_NOTES" >/dev/null
fi

if gitee release view "$TAG" --repo "$REPO_SLUG" --json 2>/dev/null |
  python3 -c 'import json,sys; data=json.load(sys.stdin); raise SystemExit(0 if any(str(a.get("name"))=="ios-latest.json" for a in data.get("assets",[])) else 1)'
then
  echo "Gitee 已存在 ios-latest.json，本次不重复上传"
else
  gitee release upload --repo "$REPO_SLUG" "$TAG" "$IOS_MANIFEST" >/dev/null
  echo "Gitee 已上传：ios-latest.json"
fi
