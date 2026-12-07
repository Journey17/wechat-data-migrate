# 迁移示例（无沙盒多开副本）

下面是一次完整软链迁移的流程示意（数据与路径均为示例，请以实际为准）。

> 注意：本示例适用于无沙盒的多开副本（如 `小微信1.app`）。官方沙盒版主微信（`WeChat.app`）不支持软链接，请改看 [docs/sandbox-apfs-volume.md](../docs/sandbox-apfs-volume.md)。

## 1. 预演

```console
$ ./migrate.sh plan --app "小微信1.app" --to /Volumes/ExternalDisk
→ App:       小微信1.app（com.tencent.xinWeChat.dual.xxxxxxxx）
→ 数据目录:  ~/Library/Containers/com.tencent.xinWeChat.dual.xxxxxxxx/Data/Documents
→ 目标位置:  /Volumes/ExternalDisk/WeChatData/小微信1.app/Documents
→ 数据量:    约 12 GB（约 5 万个文件）
→ 目标盘可用: 约 30 GB
✓ 空间足够
✓ 微信未运行

将执行：
  1. 创建目标目录
  2. 复制数据（不是移动）
  3. 校验：文件数一致 + db 指纹一致
  4. 原始数据改名保留为备份
  5. 切换为软链接
```

确认数据量和可用空间符合预期后继续。

## 2. 执行

```console
$ ./migrate.sh apply --app "小微信1.app" --to /Volumes/ExternalDisk
→ 步骤 1/5 创建目标目录
→ 步骤 2/5 复制数据（大目录可能需要几分钟，请勿中断）
→ 步骤 3/5 校验
✓ 校验通过：文件数一致，db 指纹一致
→ 步骤 4/5 原名保留备份
✓ 备份: .../Data/Documents_backup_<时间戳>
→ 步骤 5/5 创建软链接
✓ 软链接已创建

✓ 迁移完成。请启动小微信1.app 验证登录/看历史消息/收一条新消息。
```

## 3. 验证

启动副本微信，确认能登录、历史消息完整、收发正常：

```console
$ ./migrate.sh verify --app "小微信1.app"
✓ Documents 是软链接 → /Volumes/ExternalDisk/WeChatData/小微信1.app/Documents
✓ 目标可达
→ 数据量: 约 5 万个文件
! 存在本地备份，可随时 rollback
```

## 4. 清理

稳定运行几天后，再删除本机备份目录释放空间。

## 几个注意点

- 外置盘未挂载时启动微信会异常——先插盘，再启动
- 外置盘上的数据如果也开 Time Machine，会被备份两次，建议排除 `WeChatData` 目录
- `apply` 校验失败时原数据不会被改动，排查（如磁盘、连线）后重试即可