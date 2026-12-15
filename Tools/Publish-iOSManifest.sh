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

# 只向已发布的公开空提交追加清单，禁止自动创建标签或 Release。
dart tool/check_public_release.dart "$TAG"
. "$REPO_ROOT/Tools/GiteeAuth.Common.sh"
import_gitee_token
export GH_TOKEN="${GH_TOKEN:-$(read_dotenv GH_TOKEN)}"
if [ -z "$GH_TOKEN" ]; then
  echo "缺少 GitHub 发布机器人令牌，无法上传 ios-latest.json" >&2
  exit 1
fi
gh release view "$TAG" --repo "$REPO_SLUG" >/dev/null
gitee release view "$TAG" --repo "$REPO_SLUG" >/dev/null
gh release upload "$TAG" "$IOS_MANIFEST" --repo "$REPO_SLUG" --clobber
echo "GitHub 已上传：ios-latest.json"

if gitee release view "$TAG" --repo "$REPO_SLUG" --json 2>/dev/null |
  python3 -c 'import json,sys; data=json.load(sys.stdin); raise SystemExit(0 if any(str(a.get("name"))=="ios-latest.json" for a in data.get("assets",[])) else 1)'
then
  echo "Gitee 已存在 ios-latest.json，本次不重复上传"
else
  gitee release upload --repo "$REPO_SLUG" "$TAG" "$IOS_MANIFEST" >/dev/null
  echo "Gitee 已上传：ios-latest.json"
fi
