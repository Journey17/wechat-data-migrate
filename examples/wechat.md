# 完整迁移实例

以下是一个真实迁移的脱敏记录，展示工具输出和判断过程。

## 环境

- MacBook（Apple Silicon），macOS 26
- 主微信 `WeChat.app`（`com.tencent.xinWeChat`）— 未迁移，22.5 GB
- 多开副本 `小微信1.app`（`com.tencent.xinWeChat.dual.11dc26cc`）— 已迁移
- 外置盘 `/Volumes/WeixinData`（APFS，可用 45 GB）

## 1. 预演

```console
$ ./migrate.sh plan --app "WeChat.app" --to /Volumes/WeixinData
→ App:       WeChat.app（com.tencent.xinWeChat）
→ 数据目录:  /Users/me/Library/Containers/com.tencent.xinWeChat/Data/Documents
→ 目标位置:  /Volumes/WeixinData/WeChatData/WeChat.app/Documents
→ 数据量:    80787 个文件，22584 MB
→ 目标盘可用: 45519 MB
✓ 空间足够（需要约 23714 MB）
✓ 微信未运行

将执行：
  1. mkdir -p /Volumes/WeixinData/WeChatData/WeChat.app
  2. ditto ".../Documents" ".../Documents"          # 复制（不是移动）
  3. 校验：文件数一致 + db 指纹一致
  4. mv ".../Documents" ".../Documents_backup_<时间戳>"   # 原始数据改名保留
  5. ln -s ".../Documents" ".../Documents"           # 切换为软链接
```

确认数据量（22.5 GB）和空间都符合预期，继续。

## 2. 执行

```console
$ ./migrate.sh apply --app "WeChat.app" --to /Volumes/WeixinData
→ 步骤 1/5 创建目标目录
→ 步骤 2/5 复制数据（大目录可能需要几分钟，请勿中断）
→ 步骤 3/5 校验
✓ 校验通过：80787 个文件，db 指纹一致
→ 步骤 4/5 原名保留备份
✓ 备份: .../Data/Documents_backup_20261205_143022
→ 步骤 5/5 创建软链接
✓ 软链接已创建: .../Data/Documents -> /Volumes/WeixinData/WeChatData/WeChat.app/Documents

✓ 迁移完成。请启动 WeChat.app 验证登录/看历史消息/收一条新消息。
! 确认一切正常、稳定观察几天后，再删除备份目录释放本机空间：
    rm -rf ".../Data/Documents_backup_20261205_143022"
! 外置盘未挂载时启动微信会异常——启动前先插盘。
```

## 3. 验证

启动微信 → 能登录、历史消息完整、收发正常。

```console
$ ./migrate.sh verify --app "WeChat.app"
✓ Documents 是软链接 → /Volumes/WeixinData/WeChatData/WeChat.app/Documents
✓ 目标可达
→ 数据量: 80787 个文件
! 存在本地备份，可随时 rollback: .../Documents_backup_20261205_143022
```

## 4. 清理

稳定运行几天后：

```console
$ rm -rf ~/Library/Containers/com.tencent.xinWeChat/Data/Documents_backup_20261205_143022
```

本机空间释放 22.5 GB。

## 遇到过的坑

### 外置盘没插就启动

微信启动后界面异常（数据目录解析失败）。解决：插盘后重启微信。
配套 [wechat-multi-pro](https://github.com/Journey17/wechat-multi-pro) 的启动脚本
会先检查容器 `Documents` 是否存在。

### Time Machine 重复备份

本机 Time Machine 备份了容器里的软链（很小），外置盘上的数据如果也开 TM
会被备份两次。建议在 Time Machine 设置里排除外置盘的 `WeChatData` 目录。

### 文件数对不上

如果 `apply` 在校验时中止，通常是复制期间微信被意外启动、或磁盘有坏块。
原数据未动，直接重试即可；重复失败就换根 USB 线或检查磁盘健康。