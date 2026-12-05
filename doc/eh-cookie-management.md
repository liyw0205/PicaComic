# EH Cookie 管理

状态：5b-4 已完成上游与本项目入口核对，尚未修改功能代码或占用发行版本。本批接续界面字体发行，不重做已交付的多格式 Cookie 登录。

## 开工依据

比较固定到 CCBKV `f656aa86dd4c90232e99172361e0f88d8a29c62c` 的 `lib/pages/ehentai/accounts.dart`：保留账号页内嵌查看，增加独立 `CookieManagementPage`，进入时刷新 Cookie 值；提供 `ipb_member_id`、`ipb_pass_hash`、`igneous` 查看/复制，编辑仅开放 `igneous`。不把上游功能名理解为任意 Cookie 编辑器。

本项目已有以下真实流程：

- `lib/comic_source/built_in/ehentai.dart` 的账号信息 builder 接到 `CookieManagementView`，登录后可展开查看和复制三项 Cookie，已能编辑 `igneous`。
- `lib/pages/ehentai/eh_login_page.dart` 和 `eh_user_cookie_parser.dart` 共用 `lib/network/cookie_input.dart`，已支持一行、多行、键值文本及浏览器 JSON。相关依据为 `test/cookie_input_test.dart` 与 `test/eh_cookie_input_test.dart`，继续沿用。
- `lib/network/eh_network/eh_main_network.dart` 从同一 `SingleInstanceCookieJar` 构造请求头与缓存账号字段；`lib/network/cookie_jar.dart` 已有按精确域读取、事务替换及响应代次保护，不新增第二套 Cookie 库。

当前管理页直接读取内存字段。编辑时先改 `network.igneous`，再分别写两个域，不等待/处理保存失败，也没有统一事务；这是本批需验证并补齐的保存契约，不能把尚未运行的故障测试记为已复现。独立页面和重新进入后的最新值也要分别验证。

## 确定范围

| 用户流程 | 采用与接入方式 | 完成条件 |
| --- | --- | --- |
| 进入管理页 | 保留原账号入口，接可独立打开的管理页；沿用本项目导航和 Material 控件，不保留两套编辑逻辑 | 从已登录账号可进入/返回；重新进入或主动刷新取当前 Cookie 库，不靠额外网络请求更新旧内存字段 |
| 查看与复制 | 查看三项已有字段，按当前 EH/EX 站点读取；默认遮蔽凭据，显式显示和复制使用工具图标及 tooltip | 空值、失效值和长值可显示；复制等待平台结果，失败不报成功；凭据不写入普通日志或错误信息 |
| 编辑 `igneous` | 采用上游已有权限范围；身份 ID/hash 保持只读，更换账号仍走原登录。预览当前值，取消不写入 | 确认后在同一 SQLite 事务更新 EH/EX 的相关根路径值，保留身份、其他 Cookie 及属性；失败不改内存、请求头或任一站点已存值 |
| 账号与页面变化 | 对保存排队期间的数据恢复、退出账号、换账号及 Cookie 库替换做当前性校验 | 旧编辑不能写回新会话；迟到列表/复制/保存结果不更新关闭后的页面，重复确认不并发写入 |
| 多格式登录 | 直接复用原解析器和登录页 | 原一行、多行、JSON 测试继续通过；不另写正则，不把管理刷新当作登录成功，不绕过原登录验证 |

空的 `igneous` 表示移除本批管理的根路径值，不删除账号身份和无关 Cookie。成功更新后从库重建当前显示及请求 Cookie 值，不能只更新一个字段后声称全流程完成。EH/EX 的域、路径及响应代次继续按原 Cookie 库规则处理，不做整库删除。

本批不开放任意域编辑，不修改站点选择设置、账号密码流程、网页登录验证或代理，不引入新依赖、权限和数据库表。原登录失败保护若有当前可复现缺陷，另按证据开修复批，不夹带到管理页功能。

## 实施与验证

1. 先补失败注入测试：第二站点写入失败、旧账号/页面在排队时失效、存储关闭或恢复。取得原实现失败证据后，复用 Cookie 库事务及数据维护边界实现保存；检查两个站点和无关域的真实 SQLite 记录。
2. 接管理页与原账号入口，统一读取、复制和编辑流程。页面测试覆盖确认/取消、保存与复制失败、重新进入取新值、空记录、关闭后的迟到结果、窄屏与大字；不加入关于功能或快捷键的说明文字。
3. 组合运行 Cookie 库、EH 验证、多格式解析、登录页面和账号异步回归；静态基线、格式、async-boundary 与 diff 检查通过后，完成当前功能并递增 `4.3.x` 和 build number，中文提交推送、发 tag，核验对应 CI、Release 和中文更新日志。

存储或页面集成未完成时，允许及时提交已验证的基础改动，但不为半成品发 tag。真实账号与设备结果单独记录，不运行 ADB；不在测试、文档、提交或日志中放入用户实际凭据。

## Issue 取舍

2026-12-05 核对 CCBKV [#164](https://github.com/ccbkv/PicaComic/issues/164) 与 [#121](https://github.com/ccbkv/PicaComic/issues/121)：前者为 HarmonyOS 上网页登录/Cloudflare 循环，上游未统一复现，不能据此宣称本 fork 存在同样根因；后者询问 EX 入口，本项目已有第 20 项站点切换，不把入口问题扩成新的登录系统。当前仓库关闭了 GitHub Issues，无本仓库 issue 可供直接复现。

如后续发现适用的新 issue，先比对当前代码与复现条件；已解决的问题不重新处理。Issue 核对不等于真实站点或设备验收。
