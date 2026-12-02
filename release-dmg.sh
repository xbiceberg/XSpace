#!/bin/bash
# 用当前 build/XSpace.app 覆盖 GitHub Release 的 DMG 附件与说明（版本号保持不变）。
# 三步：重打 DMG -> 删旧资产并上传 -> 追加 Release 说明。可直接重复执行。
set -uo pipefail
cd "$(dirname "$0")"

VERSION="1.5.6"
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

echo "==> 2/3 覆盖 Release 附件"
TOKEN=$(printf "protocol=https\nhost=github.com\n\n" | git credential-osxkeychain get 2>/dev/null | sed -n 's/^password=//p')
[ -n "$TOKEN" ] || { echo "取不到 GitHub token（git credential-osxkeychain）"; exit 1; }
CURL=(curl -sS -H "Authorization: token ${TOKEN}" -H "Accept: application/vnd.github+json")

"${CURL[@]}" "${API}/releases/tags/${TAG}?t=$(date +%s)" -o "$REL_JSON" || { echo "读取 Release 失败"; exit 1; }
RID=$(python3 -c "import json,sys;print(json.load(open('$REL_JSON'))['id'])") || { echo "解析 Release 失败"; exit 1; }
echo "    Release ${TAG} (id ${RID})"

for AID in $(python3 -c "import json;[print(a['id']) for a in json.load(open('$REL_JSON'))['assets']]"); do
  CODE=$("${CURL[@]}" -o /dev/null -w "%{http_code}" -X DELETE "${API}/releases/assets/${AID}")
  echo "    删除旧资产 ${AID} -> HTTP ${CODE}"
done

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
sections = [
    ("拖放目标高亮", (
        "### 拖放目标高亮\n"
        "- 把文件拖到文件夹上时，目标文件夹按「被选中」的样式亮起："
        "图标视图是灰底圆角 + 蓝色文件名标签，列表视图是整行强调色\n"
        "- 状态栏同时提示「松开即移入「x」」；松手、按 Esc 取消、移出窗格都会立即熄灭\n"
        "- 只做视觉反馈，不改变你已经选中的文件\n"
    )),
    ("图标视图拖放落点不再回弹", (
        "### 图标视图拖放落点不再回弹\n"
        "- 同窗格里把文件拖进文件夹，松手后文件直接落到目标文件夹，"
        "不再先播放拖动图片飞回原位的动画\n"
    )),
    ("列表视图「名称」列收窄 15pt", (
        "### 界面调整\n"
        "- 列表视图「名称」列收窄 15pt，与其他列之间留出间距\n"
        "- 偏好设置「常规」页重排：磁盘容量 / Language / 截图保存目录合并为一张卡片，"
        "文件操作改为两列两行，快速访问列表增高；所有卡片居中显示\n"
    )),
    ("常规页统一网格", (
        "### 常规页统一网格重排\n"
        "- 卡片内边距统一 20pt，标签右对齐成一条竖线，控件左对齐成一条竖线，"
        "提示文字改为与控件左对齐\n"
        "- 四个行标签字号统一为 13pt 常规，修正「截图保存目录」与其余标签字重不一致\n"
        "- 文件操作四个复选框按控件列宽度均分两列；卡片三上下留白居中\n"
    )),
    ("状态栏上方多余滚动条", (
        "### 状态栏上方多余滚动条\n"
        "- 修复窗口模式下窗格底部状态栏上方莫名出现浅灰横条的问题："
        "那是 NSScrollView 的横向滚动条，而列表列宽与图标网格本就按可见区自适应，不需要横向滚动\n"
        "- 同时修正切换视图时文档视图宽度取自 scrollView.bounds（含 15pt 垂直滚动条）、"
        "比可见区宽而误触发横向滚动的问题\n"
    )),
]
for marker, section in sections:
    if marker not in body:
        body = (body + "\n\n" + section).strip() + "\n"
print(json.dumps({"body": body}))
PY
CODE=$("${CURL[@]}" -o /dev/null -w "%{http_code}" -X PATCH "${API}/releases/${RID}" \
  -H "Content-Type: application/json" --data-binary @/tmp/xspace-patch.json)
echo "    说明 -> HTTP ${CODE}"

rm -rf "$(dirname "$STAGE")"
echo "完成：https://github.com/${REPO}/releases/tag/${TAG}"
