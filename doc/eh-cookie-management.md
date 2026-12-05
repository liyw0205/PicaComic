# EH Cookie 管理

状态：5b-4 独立页面、共享控件与事务保存已接通，本地及发行核验通过；`4.3.127+4430` 的 [tag CI](https://github.com/liyw0205/PicaComic/actions/runs/47520881205)构建/发布成功，[Release](https://github.com/liyw0205/PicaComic/releases/tag/v4.3.127)已生成并完成元数据核验。本批关闭，不重做已交付的多格式 Cookie 登录；下一项为 SauceNAO。

## 开工依据

比较固定到 CCBKV `f656aa86dd4c90232e99172361e0f88d8a29c62c` 的 `lib/pages/ehentai/accounts.dart`：保留账号页内嵌查看，增加独立 `CookieManagementPage`，进入时刷新 Cookie 值；提供 `ipb_member_id`、`ipb_pass_hash`、`igneous` 查看/复制，编辑仅开放 `igneous`。不把上游功能名理解为任意 Cookie 编辑器。

本项目已有以下真实流程：

- `lib/comic_source/built_in/ehentai.dart` 的账号信息 builder 接到 `CookieManagementView`，登录后可展开查看和复制三项 Cookie，已能编辑 `igneous`。
- `lib/pages/ehentai/eh_login_page.dart` 和 `eh_user_cookie_parser.dart` 共用 `lib/network/cookie_input.dart`，已支持一行、多行、键值文本及浏览器 JSON。相关依据为 `test/cookie_input_test.dart` 与 `test/eh_cookie_input_test.dart`，继续沿用。
- `lib/network/eh_network/eh_main_network.dart` 从同一 `SingleInstanceCookieJar` 构造请求头与缓存账号字段；`lib/network/cookie_jar.dart` 已有按精确域读取、事务替换及响应代次保护，不新增第二套 Cookie 库。

开工时原管理页直接读取内存字段，编辑先改 `network.igneous`，再独立保存两个域。`test/eh_cookie_management_test.dart` 使用真实 SQLite 触发器阻止第二站点写入，原实现留下部分更新；改为共享事务服务后，同一失败回归验证两站点、内存和请求头都保持原值，并检查可见失败反馈。这是管理保存缺陷，不是外部登录或图片加载问题。

`lib/network/eh_network/account_cookies.dart` 共用库快照读取、输入校验及一次事务替换四个精确域，`eh_main_network.dart` 工厂绑定账号、来源、数据和 Cookie 库；快照还检查站点、根记录和响应代次，恢复相同值也拒绝旧编辑。独立管理页与原账号内嵌共用 `_CookieControls`，进入、重进和刷新都从库取值，不发额外网络请求；保存成功后再更新网络内存字段和图片请求头。

## 确定范围

| 用户流程 | 采用与接入方式 | 完成条件 |
| --- | --- | --- |
| 进入管理页 | 保留原账号入口，接可独立打开的管理页；沿用本项目导航和 Material 控件，不保留两套编辑逻辑 | 从已登录账号可进入/返回；重新进入或主动刷新取当前 Cookie 库，不靠额外网络请求更新旧内存字段 |
| 查看与复制 | 查看三项已有字段，按当前 EH/EX 站点读取；默认遮蔽凭据，显式显示和复制使用工具图标及 tooltip | 空值、失效值和长值可显示；复制等待平台结果，失败不报成功；凭据不写入普通日志或错误信息 |
| 编辑 `igneous` | 采用上游已有权限范围；身份 ID/hash 保持只读，更换账号仍走原登录。预览当前值，取消不写入 | 确认后在同一 SQLite 事务更新 EH/EX 的相关根路径值，保留身份、其他 Cookie 及属性；失败不改内存、请求头或任一站点已存值 |
| 账号与页面变化 | 对保存排队期间的数据恢复、退出账号、换账号、来源停用/替换及 Cookie 库替换做当前性校验 | 旧编辑不能写回新会话或已失效来源；迟到列表/复制/保存结果不更新关闭后的页面，重复确认不并发写入 |
| 多格式登录 | 直接复用原解析器和登录页 | 原一行、多行、JSON 测试继续通过；不另写正则，不把管理刷新当作登录成功，不绕过原登录验证 |

空的 `igneous` 表示移除本批管理的根路径值，不删除账号身份和无关 Cookie。有效记录保留原属性，已过期的受管根项视为缺失并补安全根 Cookie，避免另一站点的过期记录让新值立即失效；此场景已取得失败测试并转为通过。成功后从库重建显示及请求值。EH/EX 的域、路径及响应代次继续沿用原 Cookie 库，不做整库删除。

本批不开放任意域编辑，不修改站点选择设置、账号密码流程、网页登录验证或代理，不引入新依赖、权限和数据库表。原登录失败保护若有当前可复现缺陷，另按证据开修复批，不夹带到管理页功能。

## 实施与验证

1. 将已取得的第二站点写入失败测试转为通过；复用 Cookie 库事务及数据维护边界，补成功保存、空值删除、原属性/子路径/无关域保留，以及旧账号/页面/来源在排队时失效、存储关闭或恢复测试。检查两个站点和无关域的真实 SQLite 记录，失败时内存及请求头同样不变。
2. 接独立管理页与原账号入口，共用一组控件及同一服务，不复制两套读取、复制和编辑逻辑。编辑对话框持有并释放输入控制器，排队确认检查页面仍有效。页面测试覆盖确认/取消、保存与复制失败、重新进入取新值、空记录、关闭后的迟到结果、窄屏与大字；不加入关于功能或快捷键的说明文字。
3. 组合运行 Cookie 库、EH 验证、多格式解析、登录页面和账号异步回归；静态基线、格式、async-boundary 与 diff 检查通过后，完成当前功能并递增 `4.3.x` 和 build number，中文提交推送、发 tag，核验对应 CI、Release 和中文更新日志。

存储或页面集成未完成时，允许及时提交已验证的基础改动，但不为半成品发 tag。真实账号与设备结果单独记录，不运行 ADB；不在测试、文档、提交或日志中放入用户实际凭据。

## 本地验收

事务服务 14 项、页面及网络工厂 22 项专项通过；包含 Cookie 迁移、EH 验证、多格式解析、账号页面和绅士漫画网页登录的十文件组合共 124 项通过。覆盖真实 SQLite 第二站点失败、属性/子路径/无关域保留、空值及过期值、旧快照/来源/账号/库替换、恢复排队、复制失败与迟到结果、独立入口/重进刷新及 320px 窄屏 2.5 倍文字。

页面保存在 `tester.runAsync` 中执行并等待维护队列，避免只排队未执行却因旧值不变误报通过。原失败回归也检查可见错误；保存和复制日志只记录错误类型，不含凭据。功能与测试文件格式、analyzer baseline（0 errors/0 warnings）、async-boundary 与差异检查通过。真实账号和设备未实测，当前本地通过不替代 tag CI 或 Release 核验。

## 发行核验

2026-12-05，annotated `v4.3.127` 指向功能提交 `dbc7d2b954f09734a2fee6619f40a743b30e050d`，由 tag push 自动触发的 CI `47520881205` 构建及发布成功。全量 Flutter 回归 2039 项通过、1 项真实模型 widget 跳过，native curl 7 项通过；原文消除样例、原生库压缩及 APK 签名检查通过。

按该功能提交核验四种 APK 的版本 `4.3.127+4430`、GitHub asset digest/size、SHA256SUMS 和同批签名一致，Release 正文与 `.126` 到 `.127` 间四条中文提交一致。arm64 包为 28,386,908 字节，较 `.126` 增加 7,232 字节；未下载完整 APK 做本地全包校验，不把元数据核验写成完整包校验或真实账号/设备实测。

## Issue 取舍

2026-12-05 核对 CCBKV [#164](https://github.com/ccbkv/PicaComic/issues/164) 与 [#121](https://github.com/ccbkv/PicaComic/issues/121)：前者为 HarmonyOS 上网页登录/Cloudflare 循环，上游未统一复现，不能据此宣称本 fork 存在同样根因；后者询问 EX 入口，本项目已有第 20 项站点切换，不把入口问题扩成新的登录系统。当前仓库关闭了 GitHub Issues，无本仓库 issue 可供直接复现。

如后续发现适用的新 issue，先比对当前代码与复现条件；已解决的问题不重新处理。Issue 核对不等于真实站点或设备验收。
