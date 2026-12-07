# wechat-data-migrate

**macOS 专用**：把微信数据目录迁移到外置磁盘——按是否开启沙盒提供两套经实测验证的方案，**不改程序签名、可随时回滚**：

- **无沙盒多开副本**（如 [wechat-multi-pro](https://github.com/Journey17/wechat-multi-pro) 生成的 `小微信1.app`）：使用本仓库 `migrate.sh` **软链接方案**。
- **官方沙盒版主微信**（`WeChat.app`，开启 `com.apple.security.app-sandbox`）：软链接会被沙盒拦截（整目录软链崩溃、子目录软链静默忽略），请使用 **APFS 独立宗卷直接挂载方案**，详见 [docs/sandbox-apfs-volume.md](docs/sandbox-apfs-volume.md)。

> `migrate.sh` 已内置沙盒检测：若误对官方沙盒版 `WeChat.app` 执行 `plan/apply`，会自动拦截并提示改用 APFS 独立宗卷方案。

微信数据动辄十几到几十 GB（一个多开副本常有 10~30 GB），而 App 本体只有几百 MB。
对无沙盒多开副本，本工具把数据目录 `Documents` 软链到外置盘，微信仍按原路径读写，实际数据落在外置盘，本机只留一个链接。

## 为什么是软链接？

微信的数据在沙盒容器里：

```
~/Library/Containers/<Bundle ID>/Data/Documents/
```

macOS 沙盒应用通过容器路径访问数据。把 `Documents` 换成指向外置盘的符号链接后：

- 微信读写行为不变（它不感知软链）
- 数据实际存放在外置盘
- App 更新、重建（重新生成副本）不受影响——容器按 Bundle ID 复用，软链一直在
- 删掉 App 再装回来，数据还在（前提是容器没被删）

## 前提

- macOS（Intel / Apple Silicon 均可）
- 外置盘已格式化，**推荐 APFS**（微信数据有大量小文件，APFS 明显更适合）
- 执行前退出对应微信
- 不需要 `sudo`——微信容器在用户主目录下

## 快速开始

```bash
# 1. 预演：看数据量、目标空间、将要执行的步骤（只读，不改任何东西）
./migrate.sh plan --app "小微信1.app" --to /Volumes/ExternalDisk

# 2. 执行迁移（复制 → 校验 → 切换软链，原始数据保留为本机备份）
./migrate.sh apply --app "小微信1.app" --to /Volumes/ExternalDisk

# 3. 启动微信验证：能登录、历史消息在、能收发新消息
open "/Applications/小微信1.app"

# 4. 校验状态
./migrate.sh verify --app "小微信1.app"

# 5. 稳定观察几天后，删除本机备份释放空间
rm -rf ~/Library/Containers/<BundleID>/Data/Documents_backup_<时间戳>
```

回滚（任何时候，先退出微信）：

```bash
./migrate.sh rollback --app "小微信1.app"
```

## 命令

| 命令 | 作用 | 是否修改数据 |
|------|------|--------------|
| `plan` | 预演：显示数据量、空间检查、执行步骤 | ❌ 只读 |
| `apply` | 复制 → 校验 → 改名备份 → 创建软链 | ✅ |
| `verify` | 检查软链有效性、目标可达、进程占用 | ❌ 只读 |
| `rollback` | 删除软链，恢复本机目录（优先用备份） | ✅ |

`--app` 必须是位于 `/Applications` 的微信 App（Bundle ID 为 `com.tencent.xinWeChat`
或 `com.tencent.xinWeChat.*`），本工具只处理微信。

## 安全设计

- **复制而非移动**：先 `ditto` 复制并校验，确认一致后才动原目录
- **校验两道**：文件数量一致 + 所有 `.db` 数据库文件 SHA-256 指纹一致
- **失败自动回滚**：软链创建失败会把备份改回原名
- **原始数据保留**：迁移后本机仍有一份 `Documents_backup_<时间戳>`
- **只删软链**：`rollback` 的删除操作有 `-L` 校验，绝不会误删真实目录

## 注意事项

- ⚠️ **外置盘未挂载时启动微信会异常**（报错或卡住）。启动前先插盘。
  如果你用 [wechat-multi-pro](https://github.com/Journey17/wechat-multi-pro) 启动微信，
  它的启动脚本会检查数据目录是否存在。
- ⚠️ 迁移后**先验证再删备份**，删除备份等于放弃回滚路径。
- ⚠️ **外置盘本身也是单点故障**：若没有 Time Machine，请定期对重要聊天数据做异盘或云端备份。
- 🟡 微信数据是明文缓存（图片、文件、数据库），外置盘请妥善保管。
- 🟡 如果用 Time Machine 备份外置盘，数据会被备份两次（本机 + 外置盘），
  可在 Time Machine 设置里排除外置盘上的 `WeChatData` 目录。

## 与 wechat-multi-pro 的关系

本工具**不创建多开**，只负责数据迁移。

- 创建/管理多开副本：[wechat-multi-pro](https://github.com/Journey17/wechat-multi-pro)
- 多开副本 + 数据外置：两个工具配合使用，副本的 Bundle ID 由 wechat-multi-pro 固定，
  迁移后重建副本也不会断链

## ⚠️ 免责声明

本项目仅供**个人使用、参考和学习**，开源免费，不产生任何盈利。

- 使用本项目涉及数据目录、软链接、App 副本等操作，**作者不对数据安全负责**。请在操作前自行备份原始数据（Time Machine 或手动拷贝）。
- 如遇到任何以本项目名义**收费、售卖、代安装、付费支持**等行为，**均与作者无关**，请注意甄别、谨防上当。

完整声明：[DISCLAIMER.md](DISCLAIMER.md)

## License

[MIT](LICENSE)