#!/bin/bash
# 用当前 build/XSpace.app 发布 GitHub Release：打包 DMG -> 创建/覆盖 Release -> 上传附件 -> 写说明。
# 若 Release 已存在则覆盖资产并追加说明；不存在则新建。可重复执行。
set -uo pipefail
cd "$(dirname "$0")"

VERSION="1.5.7"
TAG="v${VERSION}"
REPO="xbiceberg/XSpace"
APP="build/XSpace.app"
DMG="dist/XSpace-${VERSION}-macos-arm64.dmg"
STAGE="$(mktemp -d)/stage"
API="https://api.github.com/repos/${REPO}"
REL_JSON="/tmp/xspace-release.json"
UP_JSON="/tmp/xspace-upload.json"

[ -d "$APP" ] || { echo "缺少 $APP，请先执行 ./build.sh"; exit 1; }
BUILT_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
if [ "$BUILT_VER" != "$VERSION" ]; then
  echo "版本不一致：产物 $BUILT_VER，期望 $VERSION"; exit 1
fi

echo "==> 1/3 打包 DMG"
mkdir -p dist "$STAGE"
cp -R "$APP" "$STAGE/"
ln -sfn /Applications "$STAGE/Applications"
rm -f "$DMG"
# diskutil 在部分环境下会以 13 退出但镜像已生成，因此以文件是否出现为准
diskutil image create from "$STAGE" --format UDZO --volumeName "XSpace $VERSION" "$DMG" >/dev/null 2>&1
[ -f "$DMG" ] || { echo "DMG 创建失败"; exit 1; }
if ! hdiutil verify "$DMG" >/dev/null 2>&1; then
  echo "DMG 校验失败，已中止（不要上传损坏的镜像）"; exit 1
fi
echo "    $(basename "$DMG")  $(stat -f "%z" "$DMG") 字节，校验通过"

echo "==> 2/3 创建/覆盖 Release"
TOKEN=$(printf "protocol=https\nhost=github.com\n\n" | git credential-osxkeychain get 2>/dev/null | sed -n 's/^password=//p')
[ -n "$TOKEN" ] || { echo "取不到 GitHub token（git credential-osxkeychain）"; exit 1; }
CURL=(curl -sS -H "Authorization: token ${TOKEN}" -H "Accept: application/vnd.github+json")

"${CURL[@]}" "${API}/releases/tags/${TAG}?t=$(date +%s)" -o "$REL_JSON"
if python3 -c "import json,sys; d=json.load(open('$REL_JSON')); sys.exit(0 if 'id' in d else 1)"; then
  RID=$(python3 -c "import json;print(json.load(open('$REL_JSON'))['id'])")
  echo "    Release ${TAG} 已存在 (id ${RID})，覆盖资产"
  for AID in $(python3 -c "import json;[print(a['id']) for a in json.load(open('$REL_JSON'))['assets']]"); do
    CODE=$("${CURL[@]}" -o /dev/null -w "%{http_code}" -X DELETE "${API}/releases/assets/${AID}")
    echo "    删除旧资产 ${AID} -> HTTP ${CODE}"
  done
else
  echo "    Release ${TAG} 不存在，新建"
  python3 - > /tmp/xspace-new-release.json <<'PY'
import json
body = (
    "### 网络 NAS\n"
    "- 偏好设置「布局」页新增「网络 NAS」区块：添加 NAS 向导（IPv4 地址 → 账号密码 → 多选共享文件夹）\n"
    "- 添加后挂载点出现在侧边栏「位置」，可重命名显示名称、可移除；密码保存在系统钥匙串\n"
    "- 每 5 秒静默重连，删除连接后自动清理残留挂载，成功与失败都不打扰\n\n"
    "### 修正\n"
    "- 修复删除 NAS 连接后侧边栏仍显示旧挂载的问题（卸载路径错误）\n"
    "- 修复添加 NAS 向导按钮无响应、窗口无法关闭的问题\n"
    "- 移除布局页无用的「新窗口」说明卡片\n"
)
print(json.dumps({"tag_name": "v1.5.7", "name": "XSpace 1.5.7", "body": body, "draft": False, "prerelease": False}))
PY
  "${CURL[@]}" -X POST -H "Content-Type: application/json" --data-binary @/tmp/xspace-new-release.json \
    "${API}/releases" -o "$REL_JSON" || { echo "创建 Release 失败"; cat "$REL_JSON"; exit 1; }
  RID=$(python3 -c "import json;print(json.load(open('$REL_JSON'))['id'])") || { echo "解析 Release id 失败"; cat "$REL_JSON"; exit 1; }
  echo "    新建 Release ${TAG} (id ${RID})"
fi

CODE=$("${CURL[@]}" -o "$UP_JSON" -w "%{http_code}" -X POST \
  -H "Content-Type: application/octet-stream" --data-binary @"$DMG" \
  "https://uploads.github.com/repos/${REPO}/releases/${RID}/assets?name=$(basename "$DMG")")
echo "    上传 -> HTTP ${CODE}"
python3 -c "
import json
d=json.load(open('$UP_JSON'))
print('    新资产', d.get('id'), d.get('size'), '字节')
" || { echo "上传失败："; cat "$UP_JSON"; exit 1; }

echo "==> 3/3 更新说明"
python3 - > /tmp/xspace-patch.json <<'PY'
import json
d = json.load(open('/tmp/xspace-release.json'))
body = d.get('body') or ''
if '网络 NAS' not in body:
    body = (
        "### 网络 NAS\n"
        "- 偏好设置「布局」页新增「网络 NAS」区块：添加 NAS 向导（IPv4 地址 → 账号密码 → 多选共享文件夹）\n"
        "- 添加后挂载点出现在侧边栏「位置」，可重命名显示名称、可移除；密码保存在系统钥匙串\n"
        "- 每 5 秒静默重连，删除连接后自动清理残留挂载，成功与失败都不打扰\n\n"
        "### 修正\n"
        "- 修复删除 NAS 连接后侧边栏仍显示旧挂载的问题（卸载路径错误）\n"
        "- 修复添加 NAS 向导按钮无响应、窗口无法关闭的问题\n"
        "- 移除布局页无用的「新窗口」说明卡片\n"
    ) + ("\n\n" + body if body else "")
print(json.dumps({"body": body}))
PY
CODE=$("${CURL[@]}" -o /dev/null -w "%{http_code}" -X PATCH "${API}/releases/${RID}" \
  -H "Content-Type: application/json" --data-binary @/tmp/xspace-patch.json)
echo "    说明 -> HTTP ${CODE}"

rm -rf "$(dirname "$STAGE")"
echo "完成：https://github.com/${REPO}/releases/tag/${TAG}"
