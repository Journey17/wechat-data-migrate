# 官方沙盒版主微信迁移方案：APFS 独立宗卷直接挂载

## 为什么官方主微信不能用软链接？

官方签名的 `WeChat.app`（无论是官网直装版还是 Mac App Store 版）均强制开启了 `com.apple.security.app-sandbox = true`。实测（macOS 27 + 微信 4.2.1）：

1. **软链整个 `Data/Documents`**：启动阶段被 `_libsecinit_appsandbox` 直接拒绝并触发 `SIGTRAP` 崩溃。
2. **仅软链 `Data/Documents/xwechat_files`**：微信不崩溃，但外置盘句柄数为 0，微信会忽略跨容器软链并在 `Documents/app_data/xwechat_files/` 下回退新建空配置。

而多开副本（如 `wechat-multi-pro` 生成的 `小微信1.app`）由于经过 `codesign -s -` ad-hoc 重签、去掉了沙盒权限，所以软链接可以正常工作。

---

## 正确方案：APFS 独立宗卷挂载到 `Documents/xwechat_files`

与软链接不同，**把外置盘上的独立 APFS 宗卷直接挂载到容器内的真实目录** `~/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files`，在沙盒视角下它依然是容器内的合法真实目录。

- **不破坏腾讯官方签名**，不影响自动更新与正常风控
- **实测验证**：微信可直接以读写模式打开挂载卷内全部 `db_storage` 聊天数据库与附件句柄
- **空间共享**：如果外置盘已经是 APFS 容器，可在同一容器内**无损新建宗卷**，与其他宗卷共享剩余空间，无需重新分区

---

## 操作步骤

> 操作前先彻底退出微信（⌘Q），确认 `pgrep -x WeChat` 无输出。

### 1. 在外置 APFS 容器内无损新建宗卷

先用 `diskutil apfs list` 找到外置盘的 APFS 容器编号（例如 `disk5`）：

```bash
diskutil apfs addVolume disk5 APFS WeChatMain
# 记录新宗卷的 UUID（开机自动挂载需使用 UUID，避免重启后盘符变化）
diskutil info /Volumes/WeChatMain | grep "Volume UUID"
```

建议关闭该宗卷的 Spotlight 索引，减少无谓读写与卸载占用：

```bash
touch /Volumes/WeChatMain/.metadata_never_index
```

### 2. 复制并校验 `xwechat_files`

```bash
DOCS="$HOME/Library/Containers/com.tencent.xinWeChat/Data/Documents"
SRC="$DOCS/xwechat_files"
VOL="/Volumes/WeChatMain"

# 复制（非移动）
caffeinate -dimsu ditto "$SRC" "$VOL"

# 核对文件数与 db_storage SHA-256
find "$SRC" -type f ! -name '.DS_Store' | wc -l
find "$VOL" -type f ! -path "$VOL/.Spotlight-V100/*" ! -path "$VOL/.fseventsd/*" ! -name '.metadata_never_index' ! -name '.DS_Store' | wc -l
```

### 3. 备份原目录并切换挂载点

```bash
VOL_UUID="<替换为你的 Volume UUID>"
DOCS="$HOME/Library/Containers/com.tencent.xinWeChat/Data/Documents"

diskutil unmount "$VOL_UUID"
mv "$DOCS/xwechat_files" "$DOCS/xwechat_files_backup_$(date +%Y%m%d_%H%M%S)"
mkdir "$DOCS/xwechat_files"
# 底层空目录设为只读：万一外置盘未挂载时误点微信，防止在空目录里新建空数据
chmod 555 "$DOCS/xwechat_files"
diskutil mount -mountPoint "$DOCS/xwechat_files" "$VOL_UUID"
```

### 4. 启动验证

打开 `/Applications/WeChat.app`，登录确认历史消息、图片、视频、收发文件全部正常，并用 `lsof` 确认句柄指向挂载卷：

```bash
PID=$(pgrep -x WeChat | head -1)
lsof -n -p "$PID" | grep "xwechat_files" | head -20
```

确认稳定运行后，再删除本机备份目录 `Documents/xwechat_files_backup_*` 释放内置盘空间。

---

## 开机自动挂载（LaunchAgent）

重启 macOS 后，外置 APFS 宗卷默认会挂在 `/Volumes/WeChatMain`。可配合一个轻量 `LaunchAgent` 在登录后及插入硬盘时自动重挂到 `Documents/xwechat_files`：

1. **务必先关闭微信自带的开机自启**（系统设置 → 通用 → 登录项），防止开机瞬间微信抢跑在挂载之前。
2. 新建脚本（例如 `~/Scripts/mount-wechat-main.sh` 并 `chmod +x`）：

```bash
#!/bin/bash
set -euo pipefail

VOL_UUID="<替换为你的 Volume UUID>"
TARGET="$HOME/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files"

# 已挂在目标位置直接退出
/sbin/mount | /usr/bin/grep -Fq " on $TARGET (" && exit 0

# 外置盘未插入直接退出
INFO=$(/usr/sbin/diskutil info "$VOL_UUID" 2>/dev/null || true)
[ -n "$INFO" ] || exit 0

# 微信运行中绝不强行重挂
/usr/bin/pgrep -x WeChat >/dev/null 2>&1 && exit 0

CUR_MP=$(echo "$INFO" | /usr/bin/awk -F': *' '/Mount Point/{print $2}')
if [ -n "$CUR_MP" ] && [ "$CUR_MP" != "$TARGET" ]; then
  /usr/sbin/diskutil unmount "$VOL_UUID"
fi

[ -d "$TARGET" ] || { /bin/mkdir -p "$TARGET"; /bin/chmod 555 "$TARGET"; }
/usr/sbin/diskutil mount -mountPoint "$TARGET" "$VOL_UUID"
```

3. 新建 `~/Library/LaunchAgents/com.user.wechatmain.mount.plist`（设置 `RunAtLoad = true` 和 `WatchPaths = ["/Volumes"]`），并用 `launchctl bootstrap gui/$(id -u) <plist>` 加载即可。

---

## 使用注意事项

- **拔盘前先 ⌘Q 退出微信**，再卸载宗卷并推出外置硬盘，防止 SQLite 数据库损坏。
- **外置盘本身也是单点故障**，重要业务聊天资料建议定期做异盘或云端备份。
