#!/bin/bash
# =============================================================================
# WeChat Data Migrate - 把无沙盒微信多开副本的数据目录软链迁移到外置磁盘
#
# 原理：把 ~/Library/Containers/<bundle-id>/Data/Documents 软链到外置盘，
#       微信仍按原路径读写，实际数据落在外置盘。
# 注意：仅适用于无沙盒的 ad-hoc 重签多开副本（如小微信1.app）。
#       官方沙盒版主微信（WeChat.app）不支持软链，请改用 APFS 独立宗卷挂载方案
#       （详见 docs/sandbox-apfs-volume.md）。
#
# 用法：
#   ./migrate.sh plan     --app "小微信1.app" --to /Volumes/ExternalDisk   # 预演，不改任何东西
#   ./migrate.sh apply    --app "小微信1.app" --to /Volumes/ExternalDisk   # 执行迁移
#   ./migrate.sh verify   --app "小微信1.app"                              # 校验迁移状态
#   ./migrate.sh rollback --app "小微信1.app"                              # 回滚到本机目录
#
# 建议：目标磁盘使用 APFS；执行前退出对应微信。
# 不需要 sudo（微信容器在用户主目录下）。
# =============================================================================
set -euo pipefail

readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly NC='\033[0m'

readonly APP_DIR="/Applications"
readonly SUBDIR="WeChatData"   # 外置盘上的子目录名，避免和盘内其他文件混放

info()  { echo -e "${BLUE}→ $*${NC}"; }
ok()    { echo -e "${GREEN}✓ $*${NC}"; }
warn()  { echo -e "${YELLOW}! $*${NC}"; }
die()   { echo -e "${RED}✗ $*${NC}" >&2; exit 1; }

usage() {
    cat <<'EOF'
用法:
  ./migrate.sh <命令> --app <App名称> [--to <磁盘挂载点>]

命令:
  plan      预演迁移步骤（只读，不修改任何东西）
  apply     执行迁移（复制 → 校验 → 切换软链，保留原始数据备份）
  verify    校验迁移状态（软链是否有效、目标是否可达、是否有进程占用）
  rollback  回滚（删除软链，恢复本机数据；优先用备份，否则从外置盘拷回）

参数:
  --app     位于 /Applications 的无沙盒微信副本名，如 "小微信1.app"
            （官方沙盒版 WeChat.app 不支持软链，详见 docs/sandbox-apfs-volume.md）
  --to      外置盘挂载点，如 /Volumes/ExternalDisk（apply/plan 需要）

示例:
  ./migrate.sh plan     --app "小微信1.app" --to /Volumes/ExternalDisk
  ./migrate.sh apply    --app "小微信1.app" --to /Volumes/ExternalDisk
  ./migrate.sh verify   --app "小微信1.app"
  ./migrate.sh rollback --app "小微信1.app"
EOF
}

# ---------- 参数解析 ----------------------------------------------------------
ACTION=""; APP=""; TO=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        plan|apply|verify|rollback) ACTION="$1"; shift ;;
        --app) APP="${2:-}"; shift 2 ;;
        --to)  TO="${2:-}";  shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "未知参数: $1（用 --help 查看用法）" ;;
    esac
done

[[ -n "$ACTION" ]] || { usage; exit 1; }
[[ -n "$APP" ]]    || die "--app 必填"

# ---------- 定位微信容器 ------------------------------------------------------
[[ -d "$APP_DIR/$APP" ]] || die "找不到 ${APP}（须位于 /Applications）"

PLIST="$APP_DIR/$APP/Contents/Info.plist"
[[ -f "$PLIST" ]] || die "找不到 $PLIST"

BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$PLIST" 2>/dev/null) \
    || die "无法读取 $APP 的 Bundle ID"

case "$BUNDLE_ID" in
    com.tencent.xinWeChat|com.tencent.xinWeChat.*) ;;
    *) die "$APP 不是微信（Bundle ID: ${BUNDLE_ID}）——本工具只处理微信" ;;
esac

DATA="$HOME/Library/Containers/$BUNDLE_ID/Data"
DOCS="$DATA/Documents"
TARGET_BASE="$TO/$SUBDIR/$APP"          # 外置盘上的落点
TARGET="$TARGET_BASE/Documents"

is_running() {
    pgrep -f "$APP_DIR/$APP/Contents/MacOS/WeChat" >/dev/null 2>&1
}

# 检测目标 App 是否开启了 macOS App Sandbox（官方主微信开启沙盒，软链会导致崩溃或被静默忽略）
is_sandboxed() {
    codesign -d --entitlements :- "$APP_DIR/$APP" 2>/dev/null \
        | grep -A1 "com.apple.security.app-sandbox" \
        | grep -q "<true/>"
}

count_files() {
    # -L：若 $1 是软链则跟随；失败不中断
    find -L "$1" -type f 2>/dev/null | wc -l | tr -d ' '
}

bytes_kb() {
    du -sk "$1" 2>/dev/null | awk '{print $1}'
}

# 关键数据库目录的整体指纹（SHA-256）：优先覆盖 db_storage 全部文件，回退匹配 *.db*，且禁止空集假通过
db_fingerprint() {
    local files
    files=$( cd "$1" && {
        find . -path '*/db_storage/*' -type f 2>/dev/null
        find . \( -name "*.db" -o -name "*.db-wal" -o -name "*.db-shm" \) -type f 2>/dev/null
    } | LC_ALL=C sort -u )
    [[ -n "$files" ]] || return 1
    ( cd "$1" && printf '%s\n' "$files" | tr '\n' '\0' | xargs -0 shasum -a 256 2>/dev/null \
        | shasum -a 256 | awk '{print $1}' )
}

latest_backup() {
    ls -dt "$DATA"/Documents_backup_* 2>/dev/null | head -1
}

# ---------- 各命令 ------------------------------------------------------------
cmd_plan() {
    [[ -n "$TO" ]] || die "plan 需要 --to"
    info "App:       ${APP}（${BUNDLE_ID}）"
    info "数据目录:  $DOCS"
    info "目标位置:  $TARGET"

    if is_sandboxed; then
        die "${APP} 开启了 macOS App Sandbox（官方签名版），不支持软链接迁移。请改用 APFS 独立宗卷挂载方案（见 docs/sandbox-apfs-volume.md）"
    fi

    [[ -d "$DATA" ]] || die "容器不存在：${DATA}（启动过微信吗？）"
    [[ -d "$DOCS" ]] || { warn "Documents 不存在（微信可能从未登录过）"; }

    if [[ -L "$DOCS" ]]; then
        local cur_dest
        cur_dest=$(readlink "$DOCS")
        warn "Documents 已是软链接 → 当前指向 $cur_dest"
        if [[ -d "$cur_dest" ]]; then
            ok "目标可达（这是已迁移状态，无需再 apply）"
        else
            warn "目标不可达（外置盘未挂载？）"
        fi
        return 0
    fi

    if [[ -d "$DOCS" ]]; then
        local n kb
        n=$(count_files "$DOCS"); kb=$(bytes_kb "$DOCS")
        info "数据量:    $n 个文件，$((kb / 1024)) MB"
    fi

    [[ -d "$TO" ]] || { warn "目标盘未挂载：$TO"; return 0; }
    local avail
    avail=$(df -k "$TO" | awk 'NR==2{print $4}')
    info "目标盘可用: $((avail / 1024)) MB"

    if [[ -d "$DOCS" ]]; then
        local need
        need=$(( $(bytes_kb "$DOCS") * 105 / 100 ))
        (( avail > need )) && ok "空间足够（需要约 $((need / 1024)) MB）" \
            || die "空间不足：需要约 $((need / 1024)) MB，可用 $((avail / 1024)) MB"
    fi

    is_running && warn "微信正在运行——apply 前请先退出" || ok "微信未运行"
    echo
    echo "将执行："
    echo "  1. mkdir -p $TARGET_BASE"
    echo "  2. ditto \"$DOCS\" \"$TARGET\"          # 复制（不是移动）"
    echo "  3. 校验：文件数一致 + db 指纹一致"
    echo "  4. mv \"$DOCS\" \"$DATA/Documents_backup_<时间戳>\"   # 原始数据改名保留"
    echo "  5. ln -s \"$TARGET\" \"$DOCS\"           # 切换为软链接"
}

cmd_apply() {
    [[ -n "$TO" ]] || die "apply 需要 --to"
    if is_sandboxed; then
        die "${APP} 开启了 macOS App Sandbox（官方签名版），不支持软链接迁移。请改用 APFS 独立宗卷挂载方案（见 docs/sandbox-apfs-volume.md）"
    fi
    [[ -d "$DATA" ]] || die "容器不存在：${DATA}（启动过微信吗？）"
    [[ -d "$DOCS" ]] || die "数据目录不存在：$DOCS"
    if [[ -L "$DOCS" ]]; then
        die "Documents 已是软链接，无需重复迁移"
    fi
    if is_running; then
        die "$APP 正在运行，请先退出（⌘Q）再执行"
    fi

    [[ -d "$TO" ]] || die "目标盘未挂载：${TO}（请插入移动硬盘）"
    local fs_type avail need
    fs_type=$(diskutil info "$TO" 2>/dev/null | awk -F: '/Type \(Bundle\)/{gsub(/^ +/,"",$2); print $2}')
    if [[ -n "$fs_type" && "$fs_type" != "apfs" ]]; then
        warn "目标盘文件系统是 ${fs_type}（不是 APFS）——强烈建议 APFS"
    fi
    avail=$(df -k "$TO" | awk 'NR==2{print $4}')
    need=$(( $(bytes_kb "$DOCS") * 105 / 100 ))
    (( avail > need )) || die "空间不足：需要约 $((need / 1024)) MB，可用 $((avail / 1024)) MB"

    if [[ -d "$TARGET" ]] && [[ -n "$(ls -A "$TARGET" 2>/dev/null)" ]]; then
        die "目标已存在非空数据：${TARGET}（上次迁移残留？先确认再手动清理）"
    fi

    info "步骤 1/5 创建目标目录"
    mkdir -p "$TARGET_BASE"

    info "步骤 2/5 复制数据（大目录可能需要几分钟，请勿中断）"
    caffeinate -dimsu ditto "$DOCS" "$TARGET"

    info "步骤 3/5 校验"
    local src_n dst_n src_fp dst_fp
    src_n=$(count_files "$DOCS");       dst_n=$(count_files "$TARGET")
    [[ "$src_n" == "$dst_n" ]] || die "文件数不一致（源 $src_n vs 目标 ${dst_n}），已中止，原数据未动"
    src_fp=$(db_fingerprint "$DOCS") || die "源目录未找到任何数据库文件（db_storage / *.db*），拒绝继续"
    dst_fp=$(db_fingerprint "$TARGET") || die "目标目录未找到任何数据库文件（db_storage / *.db*），已中止，原数据未动"
    [[ "$src_fp" == "$dst_fp" ]] || die "数据库指纹不一致（源 $src_fp vs 目标 ${dst_fp}），已中止，原数据未动"
    ok "校验通过：$dst_n 个文件，db 指纹一致"

    info "步骤 4/5 原名保留备份"
    local backup="$DATA/Documents_backup_$(date +%Y%m%d_%H%M%S)"
    mv "$DOCS" "$backup"
    ok "备份: $backup"

    info "步骤 5/5 创建软链接"
    if ln -s "$TARGET" "$DOCS"; then
        ok "软链接已创建: $DOCS -> $TARGET"
    else
        warn "创建软链接失败，正在恢复原始目录…"
        mv "$backup" "$DOCS"
        die "软链接创建失败，已回滚（外置盘副本保留，可手动删除）"
    fi

    echo
    ok "迁移完成。请启动 $APP 验证登录/看历史消息/收一条新消息。"
    warn "确认一切正常、稳定观察几天后，再删除备份目录释放本机空间："
    echo "    rm -rf \"$backup\""
    warn "外置盘未挂载时启动微信会异常——启动前先插盘。"
}

cmd_verify() {
    [[ -d "$DATA" ]] || die "容器不存在：$DATA"

    if [[ -L "$DOCS" ]]; then
        local dest; dest=$(readlink "$DOCS")
        ok "Documents 是软链接 → $dest"
        [[ -d "$dest" ]] && ok "目标可达" || die "目标不可达（外置盘未挂载？）"
        info "数据量: $(count_files "$dest") 个文件"
    elif [[ -d "$DOCS" ]]; then
        warn "Documents 是普通目录（未迁移）"
        return 0
    else
        die "Documents 既不存在也不是软链接"
    fi

    if [[ -n "$(latest_backup)" ]]; then
        warn "存在本地备份，可随时 rollback: $(latest_backup)"
    fi
    if is_running; then
        local n; n=$(lsof -n 2>/dev/null | grep -F "$dest" | wc -l | tr -d ' ')
        info "微信运行中，当前打开 $n 个外置盘相关文件"
    fi
}

cmd_rollback() {
    [[ -d "$DATA" ]] || die "容器不存在：$DATA"
    if is_running; then
        die "$APP 正在运行，请先退出再回滚"
    fi
    if [[ ! -L "$DOCS" ]]; then
        die "Documents 不是软链接，无需回滚"
    fi

    local dest backup
    dest=$(readlink "$DOCS")
    backup=$(latest_backup)

    # 先验证回退路径可用，再删除软链接（避免无备份且盘未插时把软链删掉导致路径消失）
    if [[ -z "$backup" && ! -d "$dest" ]]; then
        die "无本地备份且外置盘不可达（${dest}），已中止回滚（软链未动）；请先插盘后重试"
    fi

    info "删除软链接 $DOCS"
    rm "$DOCS"

    if [[ -n "$backup" ]]; then
        info "从备份恢复: $backup"
        mv "$backup" "$DOCS"
    else
        info "无本地备份，从外置盘复制回本机（${dest}）"
        ditto "$dest" "$DOCS"
    fi

    ok "回滚完成：$DOCS 已恢复为本机普通目录"
    warn "外置盘上的副本仍在（${dest}），确认无误后可手动删除"
}

case "$ACTION" in
    plan)     cmd_plan ;;
    apply)    cmd_apply ;;
    verify)   cmd_verify ;;
    rollback) cmd_rollback ;;
esac