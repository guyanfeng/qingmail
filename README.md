# 轻邮

一个轻量的原生 macOS 收件箱客户端。没有写信、回复、通知、日历或云同步，只专注于收信与阅读；IMAP 支持同步已读状态和安全移入服务器废纸篓，POP3 保持只读。

## 功能

- 通过 IMAP 或 POP3 over TLS 连接一个或多个邮箱
- 统一收件箱与账户切换；IMAP 保留未读/旗标状态
- 支持 ⌘ 点击、⇧ 点击和 ⌘A 多选，可批量标为已读/未读或删除
- 主动打开邮件且正文成功显示后，才把该邮件同步标为已读；自动选中和自动刷新不会误标
- IMAP 删除会把邮件移入服务器 `\Trash` 邮箱，并同步到其他邮件客户端；POP3 不执行不可撤销的服务器删除
- 邮件列表与打开过的正文持久化到本机；启动时先显示本地内容，再联网刷新
- 每个账户首次读取收件箱最新 120 封；“加载更早的邮件”每次再取 50 封
- 按发件人和主题本地搜索
- HTML 与纯文本正文，内嵌 `cid:` 图片
- 远程图片默认阻止，可按邮件临时显示
- 附件可“打开”或“保存…”到本机；危险类型只允许保存
- 全局自动刷新，可设为手动或 5 / 15 / 30 分钟
- Dock 图标显示所有账户的总未读角标，角标随刷新和已读状态实时更新；应用退出后不再显示
- 原生“设置”窗口（`⌘,`），包含通用、账户与本地缓存管理
- Microsoft 个人邮箱支持 OAuth 2.0 登录；密码账户继续使用原有密码或授权码
- 密码与 OAuth 刷新令牌仅保存在 macOS 钥匙串
- IMAP 读取收件箱使用 `EXAMINE`，正文使用 `BODY.PEEK[]`；仅在用户主动阅读或手动修改状态时切换到可写 `SELECT` 并发送 `UID STORE`
- IMAP 删除仅在服务器声明 `MOVE` 且存在 `\Trash` 邮箱时启用，不发送 `EXPUNGE` 或 `CLOSE`
- POP3 密码账户使用 `USER` / `PASS`，Microsoft OAuth 账户使用 `CAPA` / `AUTH XOAUTH2`，并配合 `STAT` / `UIDL` / `LIST` / `TOP` / `RETR` / `QUIT`，不会发送 `DELE`

## 构建与运行

```bash
./scripts/build_app.sh release
open "dist/轻邮.app"
```

开发调试：

```bash
swift build
./scripts/build_app.sh debug
open "dist/轻邮.app"
```

仅调试包支持演示数据：

```bash
open "dist/轻邮.app" --args --demo
```

## 测试

```bash
./scripts/test.sh
```

共 77 项测试。除 MIME、中文邮件头、旧缓存一次性地址迁移、同步规划和附件策略外，还包括 OAuth 表单编码、令牌缓存与轮换、连接恢复、本地自签名 TLS 假 IMAP / POP3 服务器上的 XOAUTH2 登录、批量头部抓取、正文抓取、分页、批量修改已读、移入 `\Trash`、只读邮箱拒绝写入、`UIDVALIDITY` 变化拒绝写入、Dock 未读角标及重连后 `UIDVALIDITY` 或 POP3 序号变化等场景。

## 本地缓存

- 数据库：`~/Library/Application Support/QingMail/mail.sqlite`，使用系统 SQLite、WAL 和增量回收。
- 收件箱列表按“账户 UUID + 连接代次 + 服务器 ID”隔离；IMAP 代次包含 `UIDVALIDITY`，POP3 使用 `UIDL`。
- 正文首次打开时下载并落库，之后可离线查看。正文与附件共享 512 MiB 上限，超出时按最久未访问顺序淘汰正文；普通列表行保留。
- “设置 → 通用 → 本地缓存”可查看占用、清除缓存或在访达中显示数据库目录。清除只影响本机，服务器上的邮件不受影响。
- POP3 服务器不再提供、但正文已缓存的邮件会保留为“仅本地副本”；如果没有正文缓存，则随服务器删除。本地副本不计未读数，清除缓存或删除账户后无法恢复。

附件“打开”会先写入 `$TMPDIR/QingMail-Open/<账户 UUID>/<随机 UUID>/<安全文件名>`，目录权限 `0700`、文件 `0400`，并添加 `com.apple.quarantine` 隔离标记。临时副本保留 24 小时，启动和下次打开时清理过期目录。“保存…”的目标文件同样补隔离标记。

危险附件按扩展名、系统 UTType 和 MIME 类型任一命中判断，包括应用包、脚本、可执行文件、安装包、磁盘镜像等；此类附件禁用“打开”，只能保存。

## 账户配置

- IMAP 使用隐式 TLS，默认端口 `993`。
- POP3 使用隐式 TLS，默认端口 `995`。
- 邮箱地址与协议创建后不可修改；显示名、服务器和端口可在“设置 → 账户”中修改。
- 修改连接信息或密码时会先验证连接，验证通过后才保存；密码留空表示保留钥匙串中的原密码。
- Gmail：开启两步验证后生成应用专用密码。
- QQ / 163 / 126：先开启 IMAP 或 POP3 服务，再使用授权码。
- iCloud / Yahoo / Fastmail：使用应用专用密码。
- 自动识别仅覆盖 `msn.com`、`outlook.com`、`hotmail.com`、`live.com` 四个个人邮箱域名，并切换到 Microsoft OAuth；其他 Microsoft 365 自定义域名本轮不会自动走 OAuth。
- 其他账户可使用密码或邮箱授权码；认证方式创建后不可修改。
- 自定义邮箱需确认服务商提供对应协议的 TLS 服务。

## Microsoft OAuth

轻邮使用 OAuth 2.0 授权码流程，并启用 PKCE（S256）、`state` 与 `nonce`。仅支持个人 Microsoft 账户，固定 authority 为：

```text
https://login.microsoftonline.com/consumers/oauth2/v2.0
```

固定回调地址：

```text
msauth.com.michael.qingmail://auth
```

在 Microsoft Entra 管理中心注册公共客户端：

1. 打开“应用注册”并新建注册。
2. 支持的账户类型选择“仅个人 Microsoft 账户”。
3. 在“身份验证”中添加“移动和桌面应用程序”平台，并加入上面的回调地址。
4. 为应用配置委托权限：
   - IMAP：`https://outlook.office.com/IMAP.AccessAsUser.All`
   - POP3：`https://outlook.office.com/POP.AccessAsUser.All`
   - 通用：`openid`、`profile`、`email`、`offline_access`
5. 公共客户端不要创建 client secret。
6. 将应用（客户端）ID 注入构建：

```bash
QINGMAIL_MICROSOFT_CLIENT_ID=<your-client-id> ./scripts/build_app.sh release
```

脚本会写入应用包 `Info.plist` 的 `QingMailMicrosoftClientID`。启动时环境变量 `QINGMAIL_MICROSOFT_CLIENT_ID` 优先于该键。未配置 client ID 时应用仍可构建和启动，密码账户不受影响，但无法完成 Microsoft 登录，只会明确提示缺少配置。

还需在 Outlook 网页版的邮件设置中启用 IMAP 或 POP。刷新令牌和 scope 存在独立的钥匙串服务 `com.michael.qingmail.oauth`，access token 仅在进程内缓存，不会写入磁盘；缺失或过期的 access token 会在连接前刷新，并处理 refresh token 轮换。

## POP3 边界

- 服务器必须支持 `UIDL` 与 `TOP`，否则账户会明确报错。
- 邮件身份使用 `UIDL`；正文读取前会在当前会话重新映射序号，避免服务器序号变化时串信。
- 刷新使用上一轮完整服务器清单做差集，序号重排不会漏新信。
- POP3 不提供可靠的未读、旗标或已回复信息，因此这些状态统一显示为否。
- 轻邮不发送 `DELE`，但服务商的账户策略或其他客户端仍可能改变服务器上的邮件状态。

## 自动刷新

- 自动刷新只在应用运行时生效，不会注册后台任务或常驻进程。
- 到期会刷新全部账户；手动刷新与定时刷新会合并到同一账户的在途请求。
- 刷新失败时保留该账户原有列表；刷新成功时只清理服务器上已不存在的正文缓存。
- 唤醒或重新激活应用时，如果刷新已过期，会补刷一次。

## 明确不做

- 写信、回复、转发
- 收取收件箱以外的文件夹
- 通知、后台常驻

轻邮每个账户首屏读取收件箱最新 120 封邮件，之后分页加载；单封正文超过 30 MB 时不会加载。危险附件不会自动打开，也不会提供“打开”入口。
