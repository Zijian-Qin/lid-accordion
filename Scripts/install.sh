#!/bin/bash
# 手风琴 (Lid Accordion) 安装脚本
#
# 功能：先执行 release 构建（Scripts/build_app.sh），再把 build/手风琴.app
# 安全地安装到用户的应用目录。默认安装到 ~/Applications/手风琴.app。
#
# 安全性：
#   - 不会自动使用 sudo；没有写权限时直接报错并给出提示。
#   - 不会删除无关文件；只操作目标目录下的「手风琴.app」及本脚本生成的备份/临时目录。
#   - 若目标位置已有旧版本，会先改名备份为「手风琴.app.backup-<时间戳>」并保留。
#   - 新版本先复制到目标目录内的临时位置并校验可执行文件，再移动到最终位置；
#     移动失败时会尝试把旧版本放回原位。

set -euo pipefail

APP_NAME="手风琴"
EXECUTABLE_NAME="LidAccordion"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILT_APP="$ROOT/build/$APP_NAME.app"

DEST_DIR=""
USE_SYSTEM=0
STAGE=""
BACKUP=""

usage() {
  cat <<'EOF'
用法：
  ./Scripts/install.sh                   构建并安装到 ~/Applications/手风琴.app（默认）
  ./Scripts/install.sh [目标目录]        构建并安装到指定目录下的 手风琴.app
  ./Scripts/install.sh --system          构建并安装到 /Applications/手风琴.app（需要写权限）
  ./Scripts/install.sh --help            显示本帮助

说明：
  - 安装前会先执行 Scripts/build_app.sh（release 构建）。
  - 若目标位置已有旧版本，会先备份为 手风琴.app.backup-YYYYMMDD-HHMMSS 并保留。
  - 不会自动使用 sudo，也不会修改/删除目标目录下的其它文件。
  - 安装到 /Applications 时若提示没有权限，可改用默认安装，或以管理员身份运行
    （sudo ./Scripts/install.sh --system；注意这会以 root 身份重新构建）。
EOF
}

die() {
  printf '安装失败：%s\n' "$*" >&2
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --system)
      USE_SYSTEM=1
      shift
      ;;
    --)
      shift
      while [ "$#" -gt 0 ]; do
        if [ -n "$DEST_DIR" ]; then
          die "只能指定一个目标目录。"
        fi
        DEST_DIR="$1"
        shift
      done
      ;;
    -*)
      printf '未知选项：%s\n\n' "$1" >&2
      usage >&2
      exit 2
      ;;
    *)
      if [ -n "$DEST_DIR" ]; then
        die "只能指定一个目标目录。"
      fi
      DEST_DIR="$1"
      shift
      ;;
  esac
done

if [ "$USE_SYSTEM" -eq 1 ] && [ -n "$DEST_DIR" ]; then
  die "不能同时指定 --system 和自定义目标目录。"
fi

if [ -n "$DEST_DIR" ]; then
  case "$DEST_DIR" in
    /*) ;;
    *) DEST_DIR="$PWD/$DEST_DIR" ;;
  esac
elif [ "$USE_SYSTEM" -eq 1 ]; then
  DEST_DIR="/Applications"
else
  [ -n "${HOME:-}" ] || die "无法确定用户主目录（HOME 未设置）；请显式指定目标目录。"
  DEST_DIR="$HOME/Applications"
fi

# 去掉末尾多余的斜杠（保留根目录 "/"）。
while [ "${#DEST_DIR}" -gt 1 ] && [ "${DEST_DIR%/}" != "$DEST_DIR" ]; do
  DEST_DIR="${DEST_DIR%/}"
done
[ -n "$DEST_DIR" ] || DEST_DIR="/"
DEST_APP="$DEST_DIR/$APP_NAME.app"

if [ "$DEST_APP" = "$BUILT_APP" ]; then
  die "目标位置就是构建产物本身（$BUILT_APP），请指定另一个目录。"
fi
if [ -e "$DEST_APP" ] && [ ! -d "$DEST_APP" ]; then
  die "$DEST_APP 已存在但不是应用包（目录），为避免覆盖无关文件已中止。"
fi

# 1. 准备目标目录并尽早检查写权限（避免构建完才发现无法安装）。
if ! mkdir -p "$DEST_DIR"; then
  die "无法创建目标目录：$DEST_DIR"
fi
if [ ! -w "$DEST_DIR" ]; then
  if [ "$USE_SYSTEM" -eq 1 ]; then
    die "没有写入 $DEST_DIR 的权限。请改用默认安装（./Scripts/install.sh），或以管理员身份运行（sudo ./Scripts/install.sh --system）。"
  fi
  die "没有写入 $DEST_DIR 的权限。请换一个有写权限的目标目录，或检查目录所有者。"
fi

# 2. 构建。
printf '▶ 构建 %s（release）…\n' "$APP_NAME"
if ! bash "$ROOT/Scripts/build_app.sh"; then
  die "构建失败，未对已安装版本做任何改动。"
fi

# 3. 校验构建产物。
[ -d "$BUILT_APP" ] || die "未找到构建产物：$BUILT_APP"
[ -f "$BUILT_APP/Contents/Info.plist" ] || die "构建产物缺少 Contents/Info.plist：$BUILT_APP"
[ -x "$BUILT_APP/Contents/MacOS/$EXECUTABLE_NAME" ] || die "构建产物缺少可执行文件 Contents/MacOS/$EXECUTABLE_NAME：$BUILT_APP"

# 4. 先复制到目标目录内的临时位置，再进行替换；任何失败都不会破坏旧版本。
STAMP="$(date +%Y%m%d-%H%M%S)"
STAGE="$DEST_DIR/.$APP_NAME.app.installing.$$"
BACKUP="$DEST_DIR/$APP_NAME.app.backup-$STAMP"

cleanup() {
  if [ -n "$STAGE" ] && [ -d "$STAGE" ]; then
    rm -rf "$STAGE" || true
  fi
}
trap cleanup EXIT

# 目标目录内若残留同名临时目录（极少数情况下 PID 复用），先清理它。
if [ -e "$STAGE" ]; then
  rm -rf "$STAGE" || die "无法清理临时目录：$STAGE"
fi

if ! ditto "$BUILT_APP" "$STAGE"; then
  die "复制新版本到 $DEST_DIR 失败（请检查磁盘空间与权限）。"
fi
if [ ! -x "$STAGE/Contents/MacOS/$EXECUTABLE_NAME" ] || [ ! -f "$STAGE/Contents/Info.plist" ]; then
  die "复制后的应用包不完整，已放弃安装（旧版本未改动）。"
fi

# 备份文件名避免同一秒内重复安装时冲突。
if [ -e "$BACKUP" ]; then
  suffix=2
  while [ -e "$BACKUP-$suffix" ]; do
    suffix=$((suffix + 1))
  done
  BACKUP="$BACKUP-$suffix"
fi

# 5. 备份旧版本（保留），再把新版本移动到最终位置。
if [ -e "$DEST_APP" ]; then
  if ! mv "$DEST_APP" "$BACKUP"; then
    die "无法备份旧版本：$DEST_APP"
  fi
fi

if ! mv "$STAGE" "$DEST_APP"; then
  # 尝试恢复旧版本，避免出现“旧版本被移走、新版本没装上”的空档。
  if [ -n "$BACKUP" ] && [ -e "$BACKUP" ] && [ ! -e "$DEST_APP" ]; then
    mv "$BACKUP" "$DEST_APP" || true
  fi
  die "无法写入新版本到 $DEST_APP；已尝试恢复旧版本。"
fi
STAGE=""

printf '✓ 已安装：%s\n' "$DEST_APP"
if [ -n "$BACKUP" ] && [ -e "$BACKUP" ]; then
  printf '  旧版本已备份为：%s\n' "$BACKUP"
fi
printf '  启动方式：open "%s"\n' "$DEST_APP"

if pgrep -x "$EXECUTABLE_NAME" >/dev/null 2>&1; then
  printf '  提示：检测到应用仍在运行；请退出后重新打开，以使用新安装的版本。\n'
fi
