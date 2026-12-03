# 绅士漫画网页登录

状态：5a-2 已随 `v4.3.119+4422` 发布，CI、Release 元数据、资产摘要及完整 arm64 包校验通过；`.118` 的失败 tag 保留，未发布安装包。后续按[整合方案](fork-integration.md)推进评论及工具批次，已完成的网页登录没有实际缺陷不重复开发。

## 入口与会话

- 账号管理保留原“登录”密码入口，增加独立“网页登录”。网页登录不串行打开密码表单，已登录时也可重新打开网页。
- 网页使用绅士漫画设置中的站点地址，滑块等验证由站点页面完成。页面加载、标题变化及定时检查读取 Cookie；移动端保留菜单中的“Cookie 登录”手动检查。
- 候选 Cookie 在内存 SQLite 中验证，使用已有收藏夹接口 `/users-addfav-id-210814.html`。响应必须为 200，包含有选项的 `favc_id` 收藏选择器，且没有登录表单或“需要登录”提示。空页、错误页、挑战页及重定向均不能确认登录。
- 验证成功后使用原 Cookie 库及源数据保存流程，账号记为 `web`，账号页显示登录方式。网页会话到期需重新网页登录，不用旧密码自动重登；原密码会话继续使用原重登。
- 密码请求仍使用原表单、成功判定和 www 403 回退，仅改为隔离候选 Cookie 后保存。密码失败不能覆盖已有网页账号，未提交的成功结果不显示登录成功。

## 保存与取消

- 同一来源的发布串行执行，登录窗口关闭、较新的登录、站点切换或源移除使旧尝试失效。关闭后迟到的提取和验证结果不提交，也不弹出旧错误。
- 保存期间暂停该源精确域的响应 Cookie 写入，成功换号后旧请求的 Cookie 代次失效。保护共用于普通请求及图片请求，不阻断其他源的 Cookie。
- Cookie 替换在 SQLite 事务中执行，删除或插入失败不留下半批数据。源文件保存失败或取消时恢复账号字段，并排队保存纠正后的快照，不回滚无关源设置。
- 默认 WNACG 的替换范围仅为 `wnacg.com`、`www.wnacg.com` 及其显式域 Cookie；其他子域和其他源记录保留。自定义站点仅使用其 host 和显式域，不获取上级域账号。
- 域、路径、过期时间、Secure 和 HttpOnly 保留；同名不同路径不折叠，host-only Cookie 不扩大到 apex。响应 `Max-Age` 转为过期时间，删除响应不能变成永久登录。
- 源文件与 Cookie 库不是同一个持久化事务；不宣称突然断电及多个连续存储故障可原子恢复。补偿保存也失败时仅记录错误类型，不记录账号密码、Cookie 或页面内容，恢复存储后需重新确认登录。

## 平台边界

移动端复用 `AppWebview.getCookieList()`。Android 必须支持 `GET_COOKIE_INFO`，否则无法可靠读取 Cookie 属性，提示能力不足并保留原密码入口，不伪造缺失的域和过期属性。iOS 使用平台 Cookie 列表。

桌面复用现有 WebView 插件的 Cookie 列表，转换为 `dart:io.Cookie` 时保留属性。Linux 插件实际提取当前网页 URI 的 Cookie，并非整个浏览器库；不得据方法名假设所有域都可提取。窗口关闭后的迟到列表丢弃。桌面加载期间返回的空消息不送入 JSON 解析。

未新增依赖、模型、权限或原生库。实际支持仍以设备 WebView 和站点响应为准。

## 验证记录

2026-12-03 本地相关 12 文件共 138 项通过，包括新会话、账号页、桌面窗口桥接、Cookie 迁移/导入、EH 验证、源数据与请求生命周期及原密码域名回退。桌面桥接为模拟平台接口，不是设备实测。

重点覆盖：候选隔离、正向验证、失败与重试、两次登录竞争、关闭/源移除迟到、真实 SQLite DELETE/INSERT 触发器故障、真实源文件替换失败、保存中关闭/退出与设置变更、密码失败保护网页账号、共享图片请求旧 Cookie、域/路径/安全属性及 `Max-Age=0`。

静态基线 0 errors/0 warnings，格式、异步边界和 diff 检查通过。本轮 www/apex 直连均超时，未使用真实账号，站点登录及移动端 WebView 行为未实测；设备/ADB 检测不作为常规验收。

## 发行检查点

`v4.3.118` 已推送，固定提交 `1d9cc0ec58851a2084ae8fbb6bb0f4ce9f241404` 的[工作流](https://github.com/liyw0205/PicaComic/actions/runs/47094759417)在全量 Flutter 回归中失败，823 项通过、1 项失败、1 项跳过，发布任务跳过。失败点为 `nhentai_auth_refresh_test.dart` 的内存 Cookie 替身未实现新增 `responseCookieGuard`，本地同用例已复现 `NoSuchMethodError`；这不是实际站点登录失败，不改 NH 登录逻辑或降低原断言，也不移动旧 tag。

替身仅使用内存 Map，没有 Cookie 域发布或响应暂停，补齐对应的稳定 guard 后，相关 19 文件共 242 项通过，覆盖原 NH 登录、令牌刷新、换号和读图，以及本批账号与真实 SQLite Cookie 保护。`.119` 沿用已验收的网页登录实现，补丁号和 build 同步递增；真实 Cookie 的代次、事务和暂停行为仍由原专项验证，不由 NH 替身替代。

### 4.3.119 发行核验

- 固定提交 `6f9e3466ef94b2d6041def009aca86af568a4d25`，[自动 tag 工作流](https://github.com/liyw0205/PicaComic/actions/runs/47098566845)的构建与发布均成功，CI 全量 1804 项通过、1 项真实 OCR 模型测试跳过，native curl 7 项通过，静态基线 0 errors/0 warnings。
- 本地发行代码全量 tracked 测试为 1801 项通过、4 项跳过；另 3 项为 Termux 宿主不支持 255-byte 文件名测试，不与 CI 计数混写。
- [Release](https://github.com/liyw0205/PicaComic/releases/tag/v4.3.119)的四种 APK、版本及 build、固定提交、资产大小、GitHub SHA-256 摘要、`SHA256SUMS`、同批签名和 tag 间中文提交日志一致。日志从 `.118` 起生成，包含 `.119` 的网页登录交付及 NH 测试契约修正，没有固定通用一句话。
- arm64 APK 28,232,236 字节，约 26.92 MiB，较 `.117` 增加 14,728 字节（约 0.052%）；未新增依赖、模型或原生库。其余为 armeabi-v7a 17,616,683 字节、x86_64 17,969,033 字节及通用包 55,703,070 字节。
- 首次下载与续传遇到中断和超时，改用同一 Release 的 asset API 后已取得完整 arm64 包。长度 28,232,236 字节，文件 SHA-256 为 `11261cde2df4cee46d2a2a252cd09996fae09f894bed2ce27f112f2dd23d66cc`，与发行摘要一致；ZIP CRC 校验通过，解压后 ONNX 库摘要为 `fd3d7cfc1f22183537d59e96312a112b6ea90b2893ad3c999fe2ea65bae313b2`，运行库未变。没有重跑已成功的 CI。

发行核验只补文档，不另升版本或发 tag；章节评论接口基础不在 `.119` 发行中。真实站点账号和设备验证边界保持不变。

## 采用依据

- Et3rW 固定 `06ff90f6` 的 `lib/network/htmanga_network/web_login.dart` 及内建源账号入口；[滑块报告 #5](https://github.com/Et3rW/PicaComic/issues/5) 已关闭。仅采用网页登录交互，不沿用先替换全局 Cookie 或“没有错误文字即成功”的判定。
- 本项目 `lib/network/htmanga_network/account_session.dart`、`web_login.dart`、`htmanga_main_network.dart`、`lib/network/cookie_jar.dart`、`lib/pages/accounts_page.dart` 及 `lib/pages/webview.dart`。
- 新专项为 `test/htmanga_account_session_test.dart`、`test/htmanga_web_login_test.dart`、`test/htmanga_web_login_page_test.dart`；账号页回归扩展于 `test/accounts_page_async_test.dart`。
