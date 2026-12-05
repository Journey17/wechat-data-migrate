# 工作原理

## 微信的数据放在哪

macOS 应用如果是沙盒应用，数据放在自己的容器里：

```
~/Library/Containers/com.tencent.xinWeChat/Data/           # 主微信
~/Library/Containers/com.tencent.xinWeChat.dual.xxx/Data/  # 多开副本（各自独立）
```

`Data/Documents/` 下是微信的全部用户数据：

```
Documents/
├── xwechat_files/        # 账号数据：消息数据库、图片、视频、文件、语音
│   └── <wxid>/           # 按账号分目录
├── app_data/             # 应用运行数据、缓存
└── ...                   # 其他运行时文件
```

大文件基本都在 `xwechat_files/` 里：聊天记录数据库（`.db`）、图片视频缓存、
收到的文件。所以迁移的对象就是这个 `Documents` 目录。

## 软链接为什么有效

沙盒应用的读写路径由系统容器机制解析：应用访问 `Data/Documents/...` 时，
内核按路径逐级解析目录项。如果 `Documents` 是一个符号链接，内核会透明地
跳转到链接目标（外置盘上的目录）。

对微信来说：

- 路径没变 → 不需要改任何配置
- 读写透明 → 没有任何兼容性问题
- 链接目标是普通目录 → 文件系统语义完全一致（同一 APFS 卷内尤其干净）

微信本身不检查 `Documents` 是不是目录、是不是软链，所以这个方案对它完全透明。

## 为什么 App 更新/重建不受影响

多开副本由 [wechat-multi-pro](https://github.com/Journey17/wechat-multi-pro)
这类工具生成，关键点是 **Bundle ID 被固定**：

- 容器路径 = `~/Library/Containers/<Bundle ID>/Data`
- 副本重建时 Bundle ID 不变 → 路径不变 → 容器复用 → 软链仍在
- 如果 Bundle ID 每次随机（某些粗制滥造的多开工具会这样），容器路径会变，
  软链就丢了——但这是多开工具的问题，不是迁移方案的问题

主微信的 Bundle ID `com.tencent.xinWeChat` 由官方签名固定，永远不变。

## 为什么删 App 不删数据

macOS 删除 `/Applications` 里的 App 不会动 `~/Library/Containers` 里的容器。
所以"卸载重装"后数据通常还在。这也是为什么微信数据会越积越多——
很多人以为卸载 App 就清理干净了，其实几十 GB 数据还躺在容器里。

迁移到外置盘后，本机的容器里只剩一个几 KB 的软链接。

## 校验机制

`apply` 在切换前做两道校验：

1. **文件数一致**：`find -L <dir> -type f | wc -l` 两边相同
2. **数据库指纹一致**：所有 `*.db` / `*.db-wal` / `*.db-shm` 的 SHA-256
   排序后整体再哈希一次，两边相同

任何一道不一致就中止，原数据不动。这能挡住"复制到一半断电/拔盘"这类事故。

## 回滚路径

两种回滚方式，`rollback` 自动选择：

1. 有 `Documents_backup_<时间戳>` → 软链删掉，备份改回 `Documents`（秒回）
2. 没有备份（已被手动删除）→ 从外置盘 `ditto` 复制回本机

## 已知限制

- 外置盘未挂载时，微信启动会报错或异常（沙盒容器路径解析失败）。
  工具不接管启动检查，需要配套的启动脚本或手动确认。
- 不支持把数据迁移到 iCloud 云盘 / 网络卷（延迟和一致性不可控）。
- 迁移期间微信必须退出，工具会检查进程。