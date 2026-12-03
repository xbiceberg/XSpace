#!/bin/bash
# 用当前 build/XSpace.app 发布 GitHub Release：打包 DMG -> 创建/覆盖 Release -> 上传附件 -> 写说明。
# 若 Release 已存在则覆盖资产并更新说明；不存在则新建。可重复执行。
set -uo pipefail
cd "$(dirname "$0")"

# 可传入版本号覆盖默认值：./release-dmg.sh 1.5.6
VERSION="${1:-1.5.7}"
TAG="v${VERSION}"
REPO="xbiceberg/XSpace"
APP="build/XSpace.app"
DMG="dist/XSpace-${VERSION}-macos-arm64.dmg"
STAGE="$(mktemp -d)/stage"
API="https://api.github.com/repos/${REPO}"
REL_JSON="/tmp/xspace-release.json"
UP_JSON="/tmp/xspace-upload.json"
BODY_JSON="/tmp/xspace-body.json"

[ -d "$APP" ] || { echo "缺少 $APP，请先执行 ./build.sh"; exit 1; }
BUILT_VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
[ -n "$BUILT_VER" ] || { echo "无法读取产物版本号"; exit 1; }
if [ "$BUILT_VER" != "$VERSION" ]; then
  echo "产物版本 ${BUILT_VER}，发布版本 ${VERSION}（打包时改写 DMG 内的 Info.plist，不改源码）"
fi

# Release 说明（新建/覆盖都用同一份，保证覆盖后说明也是最新的）
VERSION="$VERSION" python3 - > "$BODY_JSON" <<'PY'
import json, os
body = (
    "## " + os.environ["VERSION"] + "\n\n"
    "### 网络 NAS\n"
    "- 偏好设置「布局」页新增「网络 NAS」区块：添加 NAS 向导（IPv4 地址 → 账号密码 → 多选共享文件夹）\n"
    "- 添加后挂载点出现在侧边栏「位置」，可重命名显示名称、可移除；密码保存在系统钥匙串\n"
    "- 每 5 秒静默重连，删除连接后自动清理残留挂载，成功与失败都不打扰\n\n"
    "### 复制 / 移动\n"
    "- 新增 Windows 风格进度窗口：百分比、进度条、速度、剩余时间、当前文件与项目计数，支持暂停/继续与取消\n"
    "- 重新排版界面；完成时显示绿色完成状态与平均速度，完成或取消后自动关闭\n"
    "- 修复大文件复制/移动完成后进度窗口卡在 99% 不消失、点「取消」也无效的问题\n"
    "- 同一磁盘内移动文件改用目录项 rename，瞬间完成，不再退化成逐字节复制\n"
    "- 同卷、非 SMB 的文件移动（单个或多个、任意大小）不弹进度窗；文件夹移动及跨卷/SMB 照常显示\n"
    "- 单个非文件夹文件 ≤50MB 的复制/移动静默完成，不弹进度窗\n\n"
    "### 界面\n"
    "- 图标模式状态栏：选中单个文件时在右侧显示该文件大小，未选中时显示当前目录内所有文件的总大小（不含文件夹）\n\n"
    "### 修正\n"
    "- 修复进出全屏后图标区顶部出现空白、文件整体下移且点不中的问题\n"
    "- 修复隐藏常用后缀名后列表「类型」列 mp4 / mkv 等显示为「文件」的问题（动态 UTI 无描述时按后缀回退）\n"
    "- 修复删除 NAS 连接后侧边栏仍显示旧挂载的问题（卸载路径错误）\n"
    "- 修复添加 NAS 向导按钮无响应、窗口无法关闭的问题\n"
    "- 修复向 NAS（SMB 挂载）移动/复制文件失败的问题（macOS 27 兼容性）\n"
    "- NAS / U 盘等无废纸篓的卷不再显示「移到废纸篓」，避免弹出「宗卷没有废纸篓」错误\n"
    "- 移除布局页无用的「新窗口」说明卡片\n\n"
    "### 光标\n"
    "- 「VNC 兼容」改为「鼠标光标静态（仅首帧）」，勾选后所有光标都只取首帧，不再播放动画\n"
)
print(json.dumps({"body": body}))
PY

echo "==> 1/3 打包 DMG"
mkdir -p dist "$STAGE"
cp -R "$APP" "$STAGE/"
STAGED_APP="$STAGE/$(basename "$APP")"
if [ "$BUILT_VER" != "$VERSION" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$STAGED_APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$STAGED_APP/Contents/Info.plist"
  codesign --force --sign - "$STAGED_APP" >/dev/null 2>&1 || true
fi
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
# 不同网络环境下代理对 HTTP 版本的兼容性会变：先探测默认的 HTTP/2，失败再退回 HTTP/1.1
CURL_AUTH=(-H "Authorization: token ${TOKEN}" -H "Accept: application/vnd.github+json" -H "Cache-Control: no-cache")
if curl -sS -o /dev/null --max-time 12 -I https://api.github.com >/dev/null 2>&1; then
  CURL=(curl -sS "${CURL_AUTH[@]}")
else
  CURL=(curl -sS --http1.1 "${CURL_AUTH[@]}")
fi

# 代理可能缓存 /releases/tags/<tag> 的响应并返回别的 tag，导致资产传错 Release。
# 改为拉列表后按 tag_name 精确匹配，并二次校验。
REL_LIST="/tmp/xspace-release-list.json"
"${CURL[@]}" "${API}/releases?per_page=100&t=$(date +%s)" -o "$REL_LIST"
python3 - "$REL_LIST" "$TAG" > "$REL_JSON" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
tag = sys.argv[2]
print(json.dumps(next((r for r in data if r.get("tag_name") == tag), {})))
PY
if python3 -c "import json,sys; d=json.load(open('$REL_JSON')); sys.exit(0 if d.get('tag_name')=='$TAG' and 'id' in d else 1)"; then
  RID=$(python3 -c "import json;print(json.load(open('$REL_JSON'))['id'])")
  echo "    Release ${TAG} 已存在 (id ${RID})，覆盖资产"
  for AID in $(python3 -c "import json;[print(a['id']) for a in json.load(open('$REL_JSON'))['assets']]"); do
    CODE=$("${CURL[@]}" -o /dev/null -w "%{http_code}" -X DELETE "${API}/releases/assets/${AID}")
    echo "    删除旧资产 ${AID} -> HTTP ${CODE}"
  done
else
  echo "    Release ${TAG} 不存在，新建"
  VERSION="$VERSION" python3 - "$BODY_JSON" > /tmp/xspace-new-release.json <<'PY'
import json, sys, os
body = json.load(open(sys.argv[1]))["body"]
print(json.dumps({"tag_name": "v" + os.environ["VERSION"], "name": "XSpace " + os.environ["VERSION"], "body": body, "draft": False, "prerelease": False}))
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
CODE=$("${CURL[@]}" -o /dev/null -w "%{http_code}" -X PATCH "${API}/releases/${RID}" \
  -H "Content-Type: application/json" --data-binary @"$BODY_JSON")
echo "    说明 -> HTTP ${CODE}"

rm -rf "$(dirname "$STAGE")"
echo "完成：https://github.com/${REPO}/releases/tag/${TAG}"
