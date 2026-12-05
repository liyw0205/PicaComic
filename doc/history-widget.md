# 最近阅读桌面小组件

6a 按[整合方案](fork-integration.md#6a最近阅读桌面小组件)独立开发，仅支持 Android。采用固定 CCBKV `f656aa86dd4c90232e99172361e0f88d8a29c62c` 的最近六条、封面占位及冷/热启动桥接；不复制其拒绝内建源的续读 helper，也不引入 Compose/Glance。已有快照、原生展示/平台通道、运行刷新/缓存封面和点击协议继续沿用；工作区已接入 MyApp 消费、原鉴权后导航与全来源原阅读器续读，正在完成相关回归及独立发行，不能把本地实现记为已发布。

## 完整交付条件

| 场景 | 必须达到的行为 | 验证方式 |
| --- | --- | --- |
| 最近记录 | 原 `HistoryManager` 为权威，读取最多六条阅读记录；浏览记录不参与，不后台扫描全库 | 真实 SQLite：浏览不混入、排序/数量、阅读保存、删除、清空和恢复 |
| 原生展示 | `AppWidgetProvider`/`RemoteViews` 展示同一份私有快照；多个组件、空记录、小尺寸、长标题及大字可用 | 原生编译、资源/Manifest 检查；实际桌面结果另列，不运行 ADB |
| 封面 | 仅用本地或已有缓存，生成有尺寸/总量上限的缩略图；缺图占位，不携带 Cookie 或请求网络 | 文件/图片资源边界、真实解码及像素、缺图和失败；快照提交后清理不再引用的衍生图，不删除原图 |
| 数据变化 | 监听 `readingChanges`，有界合并更新，过时构建不能盖过新快照；失败保留上一完整版本 | 删除/恢复期间迟到、连续刷新、写入失败、真实落盘和重启读取 |
| 点击续读 | Intent 仅携带来源/作品身份，不携带旧页码；初始化及原访问校验后重新读取当前历史，进入原阅读器 | 冷/热启动只消费一次；内建、自定义和本地来源；异源同 ID、缺源、已删除及进度变化 |
| 平台降级 | iOS/桌面不暴露不支持入口；平台桥接失败不改变历史或影响普通阅读 | 取消/关闭、平台缺失；完整 tag CI/Release 及同架构 APK 体积对比 |

## 分步接入

1. 类型化身份、六条历史投影、串行原子快照及真实 SQLite/文件回归。
2. 原生私有目录/快照读取、RemoteViews 及封面预算；接历史变更与启动/恢复更新，单一快照不另建历史表。
3. 冷/热启动点击桥接及全来源续读，复用原鉴权和来源访问校验；覆盖安全回退及迟到结果。
4. 完整用户流程、静态、原生编译、资源和相关回归通过后合理递增 `4.3.x`/build，中文提交推送及 annotated tag，核验同一发行。

已有入口依据：`lib/foundation/history.dart` 的 `getPage(browsing: false)`、`readingChanges`、`findSync`，`lib/pages/history_page.dart` 的原详情跳转，`lib/pages/reader/reading_data.dart` 的来源适配，`lib/pages/local_library_page.dart` 的稳定本地续读。历史目前以 target 为主键，点击必须同时核对类型和当前 source key，不为此重构整个历史库。

## 点击续读方案

以下细化步骤 3，不增加一个发布批次。事件协议已推检查点，导航与全来源续读已在工作区接入，具体验证范围见下方验收记录。开工基线 `e02ace3a` 的原生列表行没有点击、`HistoryWidgetBridge` 只有目录/刷新方法、`MainActivity` 没有 `onNewIntent` 接入，现已补齐这三处。原 `toComicPageWithHistory` 仍只进入详情，不能代替续读；`ComicReadingPage` 构造即注册单例逻辑，旧实例退出会释放图片并移除该单例，不能直接叠加两个阅读器。

| 环节 | 确定接入方式 | 失败与竞态边界 |
| --- | --- | --- |
| 原生行点击 | `RemoteViews` 列表使用显式 MainActivity 的 PendingIntent 模板，行 fill-in 只提供 `type`、`sourceKey`、`target`；标题仍只打开应用 | 仅列表模板按 Android 要求可变，普通打开保持不可变；身份复用现有校验，不携带页码、封面 URL 或凭据，不提供任意跳转目标 |
| 冷/热事件桥接 | 初始 Intent 与 `onNewIntent` 共用捕获入口；捕获后移除 extra，生成进程内事件 ID，只保留最新待消费点击。平台提供一次性取出及轻量可用通知 | 通知不是点击队列；无效输入拒绝，消息使用有界解析，身份 JSON 预算 8 KiB，兼容合法 target 转义后的长度。重注册不重放已消费事件，不落盘事件或旧进度 |
| 初始化与鉴权 | MyApp 启动成功、应用 resumed、主 Navigator 已挂载且首次引导完成后才消费；原 AuthPage 解锁并退出后再导航。消费控制器绑定实际平台通知，一活动/一最新等待，以事件会话及序号去重 | 不新建鉴权流程，不绕过锁屏；鉴权取消保留最新待消费事件，新的点击替换旧事件。复用原导航观察与生命周期，后台或关闭后不再启动消费，迟到响应不得导航；不能只做未接主入口的通用队列 |
| 准备阅读数据 | 按类型和当前 source key 重新查原历史；内建源复用各自详情/章节接口，自定义源核对唯一启用来源，本地库复用稳定章节/页定位 | 每次异步返回后核对最新事件、来源、账号会话与历史；只准备 ReadingData，不提前构造阅读器。身份核对同时包含类型及 source key，不能只凭历史 target 主键；已删除记录不重建，来源缺失/歧义不猜测，无可靠位置不改成第一页 |
| 已有阅读器切换 | 检查 root 与 MainPage 内层两个导航栈；同书已在当前阅读器时保留当前会话，不同书先完成可用性检查，再通过原导航退出旧阅读器。确认实际退出、dispose 完成及保存结果后重读当前进度，再构造新实例 | `didPop`、固定 300ms 或单独的 `logic.isDisposed` 均不能作为完整释放/保存证明；`DataMaintenance.waitForIdle()` 不传播任务错误，不能据此宣称保存成功。不能旧 dispose 清掉新单例，不无条件清空整套导航；准备失败保留原阅读器，保存失败保留可恢复位置并反馈，不打开过时事件 |
| 安全回退 | 记录/来源有效但阅读位置不可用时回原详情并给出反馈；本地目录需重新关联时回本地详情，保留原进度 | 删除、缺源、身份歧义只提示或返回已有入口；故障只记录错误类型，不把失败写成新的历史或清缓存。启动请求只消费一次，显式重试产生新的用户操作 |

来源适配先核对以下差异，不把快照 key 或 target 机械传入所有阅读器：

- 哔咔、JM、绅士漫画及自定义源需要当前有效章节数据，使用各自现有 ReadingData 和章节身份；绅士漫画快照 key `htmanga` 与阅读器 key `htManga` 显式映射。
- EH 使用当前 Gallery 并核对作品链接及有效页数；Hitomi 当前 `HitomiComic.target == id`，历史通常是 numeric ID，也兼容旧 URL，使用已有 `hitomiGalleryIdFromTarget()` 后再经 `HiNetwork.getComicInfo` 核对作品；NH 复用原 `NhentaiReadingData` 和图片加载，不改下载器或 API 登录。
- 本地库使用 `LocalFolderReadingData.resume()` 的稳定章节/页 ID；`needsReattach`、缺书或缺页明确回退，不能覆盖原进度。自定义源被替换、移除或 hash 歧义时拒绝迟到结果。

实现采用 root 导航观察与 MainPage 既有 `NaviObserver` 配合，沿用 `AuthPage.lock/initial`；旧阅读器退出确认同时覆盖 route 实际移除、组件完整 dispose 和本次保存的成功/失败结果，不仅检查单例已移除。会话校验仅内存比较，账号、token 或 Cookie 不写入小组件、事件及日志。

当前代码依据：`lib/main.dart`、`lib/pages/main_page.dart`、`lib/pages/auth_page.dart`、`lib/components/navigation_bar.dart`；保存及释放依据为 `lib/pages/reader/comic_reading_page.dart`、`lib/foundation/state_controller.dart` 和 `lib/foundation/data_maintenance.dart`；Hitomi 身份依据为 `lib/network/hitomi_network/hitomi_models.dart`。以上是接续约束，不将现有普通阅读或保存流程泛化为新修复批次。

实施及验证按三个检查点推进，均由本代理执行，不派子代理：

1. **事件协议已完成本地检查。** 接行点击、冷/热捕获及一次消费协议；补 Dart/原生协议、非法/超限输入、重注册和多实例边界检查，中文提交推送，不发 tag。
2. 接原鉴权及全来源准备、当前历史重读、旧阅读器实际退出屏障；验证首页进入、同书/异书热点击、准备途中换书、取消鉴权后解锁、删除/恢复、缺源及本地失效。覆盖真实 SQLite 与有界 1000 次点击，不能只测试从首页跳入。
3. 完整用户流程及相关回归通过后按步骤 4 独立升版发布；补完整 MainActivity/Gradle/Manifest 的对应 CI 验证和同架构 APK 增量。主机模块编译、模拟平台或一次消费测试不代表实际 Android 桌面验收，未实测如实记录，不运行 ADB。

## 基础阶段设计

`lib/foundation/history_widget.dart` 只负责类型化快照、现有历史投影和私有目录中的元数据保存，不在本阶段接运行入口或引入权限/依赖。快照最多六条，JSON 上限 64 KiB，标题最多 256 个 Unicode 码点，来源名最多 64 个码点；身份不截断，非法或过长身份拒绝保存。原封面 URL、Cookie、Key、字幕、章节列表及完整阅读集合不落快照；后续衍生封面仅用受限文件名引用。

快照来源类型、作品 target 和当前 source key 组成身份；内建与本地使用稳定 key，自定义源只接受唯一匹配，移除或重复匹配时显示未知来源，不能因此猜另一来源。阅读位置仅作展示，不作为点击恢复的权威。所有集合不可变，构建后修改 History 不能改写已排队内容。

同一 store 始终只有一个活动构建/写入和一个最新等待项；被替换的等待项立即以 false 完成，不因慢 IO 保留无界 Future/构建链。构建代次过时就跳过；已经开始的原子写入允许安全收尾，但不能晚于后续新版本提交。构建/写入失败保留上一完整文件，后续刷新仍能运行；关闭或失效阻止未开始的写入。元数据复用 `writeTextFileAtomically`，固定文件名，不删除外部文件。原生通道提供应用私有目录及所有组件刷新接口，不使用可配置的共享数据目录；运行订阅的当前实现见下方验收记录。

### 规划门禁

- A1–A10：需求映射见完整交付表；四阶段各有出口。影响限新基础模块/测试/专项及整合文档，原有无关改动不覆盖；源码、固定上游及接口已核对。失败回到本阶段，上一完整文件保留，基础阶段不冒充完整交付。
- B1/B2/B8：无数据库迁移、新依赖、权限或不可逆用户数据操作；只更新自己的衍生快照。B3/B4/B5/B6：代次加串行、有界输入/输出、不新增网络，选用真实 SQLite/文件与竞态测试。B7/B10：非批量机械改写，无新命令脚本。B9/B11：项目无图谱脚本，局部 `rg` 调用链及代表性源已回读确认。
- C1/C2：按上述阶段落检查点，不将基础模块当成完成。TDD 与完整自审由当前代理执行，不派子代理；按现有 Dart/Future/原子文件风格，源码 ASCII 注释，中文文档与提交。

## 验收记录

### 全来源续读本地接入

2026-12-06：MyApp 已实际安装消费控制器与 root observer，启动成功后首帧启动消费，前后台及原鉴权状态变化重新检查就绪，销毁关闭监听。原生保留最新未取点击，Dart 一活动/一最新等待；在正在退出旧阅读器但鉴权仍允许时继续接收新点击，导航前等待已开始的 take，防止过时目标抢先打开。

ReadingData 准备复用原来源详情/章节接口与本地库稳定位置，不提前构造单例阅读器。异步返回及导航前重新核对事件、历史 owner/存在/type、唯一来源实例、内存账号/Cookie fingerprint 和 JM 会话。正常进度变化最后重读；删除后恢复、来源替换及账号变化会使旧准备结果失效。缺源/歧义只反馈，可靠身份但未知位置回原详情，不默认 1/1。

同书保留当前阅读器；异书先准备并成功预保存原进度，再通过实际 route 的 `maybePop`、`completed`、下一帧及 reader `exited` 确认保存和完整释放，重读当前进度后才构造新实例。预保存失败保留原阅读器。保存使用不可变 History 快照并返回本次成功/失败，不把维护队列空闲当作成功证明。

四文件续读专项共 38 项通过：消费控制器 9、来源/真实 SQLite/local 准备 20、实际导航 7、MyApp/StartupGate 生命周期 2。导航包括原 AuthPage 冷启动解锁挂载 MainPage、热鉴权取消/成功、root/inner 异书切换、同书保留、保存失败及退出动画期间更新点击。鉴权平台为测试替身，非设备验证。主机原生 22 项通过；本轮四模块 API 36 编译和 API 34 资源链接再次通过，完整 MainActivity/应用 Kotlin 编译沿用点击检查点，完整 Gradle/API 36 资源/APK 由 tag CI 核验。analyzer baseline 0 errors/0 warnings。

最终 32 文件相关组合 406 项通过（包含专项，不累加），覆盖历史/浏览/进度、本地库/恢复、追更及阅读器相关流程。发布前源码核对并用 Red/Green 验证两处接入缺口：JM 空 series 是合法单章，沿用原阅读器 album ID 回退；待重新关联的本地目录可准备身份但位置不可用，回原详情而非拒绝准备或默认第一页。未修改原网络下载器。

第一轮在图片增强真实 shader 测试处缺少 `--no-test-assets` 所需编译资产，保留日志并结束该会话；只为本地测试生成当前 shader 的真实 ImpellerC 资产，不改生产增强逻辑或测试跳过条件。最终组合日志为 `.ai-memory/20261206/history-widget-resume-delivery-related.log`，最终静态日志为 `history-widget-resume-delivery-analyzer.log`。版本同步为 `4.3.129+4432`，本地完整功能验收后独立中文提交/tag并核验同一 CI/Release，不以本记录代替已发布或真实桌面结果。

### 点击桥接检查点

2026-12-06：列表模板和行 fill-in 已接显式 MainActivity；模板按 SDK 使用可变标志，标题仍不可变，多实例以组件 ID 区分。`onCreate` 在注册插件前捕获冷启动，`onNewIntent` 捕获热启动；仅识别私有 action，捕获时清除 action/data，finally 清理自己的 extra。已核对当前 AppLinks 插件会读取任何 action 的 data，因此私有组件 URI 必须在交给 Flutter 前清除，不能误触发普通链接处理或“Unknown Link”。普通链接与标题打开保持原行为。

原生进程内队列仅保留最新一条、跨 Activity 重建保留未消费事件，`takeLaunch` 原子取出后清空；注册/关闭通道不重放已消费事件。消息只含事件 ID 和三项身份，UUID 会话加单调序号用于后续迟到/重复隔离。身份 JSON 上限 8 KiB，复用原快照身份校验，拒绝多余字段、旧页码、凭据、错误类型及超限；非法点击不丢弃上一合法待消费事件。Dart 平台已有 typed take 与无 payload 可用通知，监听替换/停止不保留旧回调；此历史检查点当时尚未安装 MyApp 消费，后续接入见上方当前验收记录。

17 项协议/平台专项、七文件 86 项小组件组合及二十一文件 248 项相关回归通过，后者包含专项，不累加。主机原生原十三项加九项点击协议/队列测试共 22 项通过，覆盖一次取出、1000 次有界替换、无效输入保留及独立队列会话。真实 Kotlin 2.2.20/API 36/Flutter JAR 的四个小组件模块编译通过；补齐缓存中的 AndroidX、Lifecycle、Google Play 真实库后，MainActivity 与其余应用 Kotlin 源码编译通过，并解析实际 Java 源码声明，没有使用伪造 Activity/R/API stub。资源链接仍为 API 34；这不是 Java 插件全编译、完整 Gradle/API 36 资源、APK 或实际桌面验收。

静态基线 0 errors/0 warnings，专项仅有原 `path` 间接依赖 info；格式、脚本语法、async-boundary 和差异检查通过。相关日志为 `.ai-memory/20261206/history-widget-click-related.log`。`compile.sh` 可通过 `ANDROID_APP_CLASSPATH` 补充实际 Android 依赖检查 MainActivity，否则仅编译小组件模块；此检查点保持 `4.3.128+4431`，不发 tag。接续原鉴权后一次消费、全来源当前记录读取与旧阅读器实际退出屏障，再做完整发行。

### 运行刷新与封面接入边界

本次按步骤 2 接入实际应用生命周期：MyApp 初始化后启动 updater，阅读变更立即使旧构建失效，固定短窗口合并更新；恢复前台补一次刷新，销毁停止监听/等待已经开始的私有写入。平台失败只记录脱敏错误，不阻塞普通阅读或改变历史。历史查询仍仅六条；读取前等待原维护操作完成，不持有维护锁等待图片 IO。

封面读取顺序为已完成且身份匹配的下载封面、本地目录封面页或文档已有页缓存、当前来源缩略图缓存（内建源兼容原 URL 缓存）。不调用 ImageManager、CachedImageProvider、源 JS 或文档 provider 读取；未知自定义源不猜测。原输入文件上限 8 MiB，先限制编码最大边 32768 及总量 3200 万像素，再按比例缩至 120×168 内的第一帧，不放大小图；输出 PNG 上限 96 KiB，文件名仅为衍生内容 SHA-256。

缩略图构建、快照原子提交及提交后的清理/原生通知全部在同一有界 store drain 内串行执行；过时或失败构建也清理未引用衍生图。构建前清理崩溃残留，保留当前有效快照引用，最多上一六张加本次六张和一个写入临时项。仅操作内部目录中受限 PNG/原子写入临时目录，不删除原图、其他文件或符号链接目标。验证覆盖真实图片解码/像素、缓存和本地身份、SQLite 变化/恢复、关闭/慢 IO/写失败/清理竞态、主入口接入及静态回归，完整点击和真实桌面仍留步骤 3/4。

2026-12-06 运行检查点：`HistoryWidgetUpdater` 已在 `MyApp` 就绪后首帧启动，返回前台合并刷新，销毁取消订阅并等待活动写入/清理。六文件专项 76 项通过；与历史显示/删除、浏览隔离、进度过滤、本地库索引/图片/阅读/备份、分类恢复、启动及图片取消/缓存的二十文件组合 233 项通过（包含专项，不累加）。Store 五项新回归覆盖回调串行、失败/过时构建清理、关闭等待及失败恢复；updater 十八项覆盖真实 SQLite 保存/删除/清空/恢复、写失败保留 PNG、1000 次更新有界、平台失败/重试和脱敏日志。十三项封面测试使用真实解码/像素及本地索引，包含文档页缓存零 provider 调用；两项实际 `MyApp`/StartupGate 组件测试验证启动失败不运行、重试启动一次、前台刷新及销毁。

主机原生十三项解析/文件测试再次通过；analyzer baseline 0 errors/0 warnings，async-boundary、格式及差异检查通过。`path` 是项目已有间接依赖，专项分析仅有相应 info，不夹带依赖治理。组件测试的平台/资产使用测试替身，不能宣称真实 Android 桌面、完整 Gradle/API 36/整包或点击续读已验收。此检查点不属于 `v4.3.128`；保持 `4.3.128+4431`，完整步骤 3/4 后才发 tag。

### 原生展示接入边界

本原生检查点新增 Kotlin 快照读取/RemoteViews、原生平台通道、Dart 平台适配和资源/Manifest；沿用现有 MainActivity 注册/关闭方式，不改签名或权限。`HistoryWidgetSnapshot.directory(Context.filesDir)` 固定内部目录并拒绝组件目录符号链接；使用系统 `org.json` 并复核与 Dart 的整数、身份、数量、Unicode 和文件边界。坏快照保留已显示内容，平台刷新返回失败而不是伪成功。原生只读衍生文件，不读取历史库或请求网络。

封面解码先检查 PNG、96 KiB 及 120×168 像素上限；最多六张的像素数据为 483,840 字节（约 472.5 KiB），缺图使用原应用图标占位。六条用可滚动原生列表，小尺寸不挤成不可读网格；标题两行、来源一行，行高随系统字级增长，日夜颜色分别定义。多个组件使用不同 adapter URI，不混用列表 factory。原展示检查点当时只有标题打开应用，不能作为自动续读；后续行点击和完整续读接入见上方当前记录。

验收采用 Kotlin/真实 Android SDK 编译、aapt2 编译及资源链接、主机原生解析/文件回归和 Dart 跨端快照 fixture/资源检查。不新增运行依赖，不使用虚构 R stub 代替资源链接，不将主机编译等同于真实桌面测试。MainActivity 和 Manifest 原无未提交修改，`rg` 已核对注册/销毁入口及无现有组件；失败回到本原生检查点，不影响阅读历史。运行订阅和封面生成/清理现已由后续检查点接通，点击续读及完整验收后才发 tag。

基础模块 `lib/foundation/history_widget.dart` 和 `test/history_widget_test.dart` 已完成本地验收：25 项专项及上述历史展示/删除、浏览记录、进度过滤、本地库及分类恢复的九文件组合共 148 项通过。真实 SQLite → 投影 → 原子落盘 → 进度变化/清空 → 历史恢复链路已测试；读取坏 JSON、超限、符号链接和真实文件系统失败，以及同实例失败后恢复均有回归。

实际 Red/Green 修正新解析器的浮点版本号、最小整数时间戳边界及自定义来源重复匹配误取首项；1000 个刷新请求的测试证明原 Future 链会等待慢 IO，改成一活动/一等待且过时等待立即完成。文本 Unicode 码点上限、内建/本地及自定义源身份、未知来源不猜测、不可变快照和已开始写入安全收尾已覆盖。没有修改原历史、下载、缓存或阅读器。analyzer baseline 0 errors/0 warnings、async-boundary、格式及差异检查通过。

原生读取/展示/平台代码的本地检查已通过：7 项 MethodChannel、6 项跨端 fixture/资源契约和原快照 25 项共 38 项；与历史、浏览、本地库及恢复的 11 文件最终组合 161 项通过。主机 Kotlin/`org.json` 的 13 项解析与文件测试通过，包含实际目录、符号链接、UTF-8、JSON/缩略图字节上限、整数及 Unicode 边界。测试-only `org.json` 不进入安装包，不能代替 Android 系统 JSON 或真实桌面结果。

`test/history_widget_native/compile.sh` 使用真实 aapt2 编译全部资源、结构化处理实际 Manifest 的 Gradle 占位符、链接并生成 R，再编译三个新增 Kotlin 模块；没有伪造 R 或自建 Android API stub。Kotlin 2.2.20、Android API 36 与实际 Flutter JAR 编译通过（`-Werror`）；Termux aapt2 2.19 不识别 API 35/36 的资源表，资源链接实际使用 API 34。API 36 完整资源/Gradle/MainActivity 编译、真实封面像素/桌面、设备及完整 APK 尚未验证，后续完整 CI 另行核对，不把本地模块编译说成整包成功。编译器的 Jansi 主机 libc 警告不影响退出码或源代码检查。

复现原生检查时设置 `JSON_JAR`（主机测试库）、`ANDROID_JAR`（编译 SDK）、`FLUTTER_JAR`，按需设置 `ANDROID_RESOURCE_JAR`，分别运行 `sh test/history_widget_native/run.sh` 和 `sh test/history_widget_native/compile.sh`。Kotlin 可用 `KOTLINC`，或 `KOTLIN_COMPILER_CLASSPATH` 配合 `KOTLIN_STDLIB`；目录由脚本动态定位。Dart fixture/资源测试随原 Flutter 回归运行，不新增发行依赖。analyzer baseline 0 errors/0 warnings、async-boundary、格式/脚本语法、文档链接及差异检查通过。

基础检查点 `489f32a4`、原生检查点 `d371de63`、刷新检查点 `e02ace3a` 与点击协议 `3e196f6f` 已中文提交推送；以上历史检查点不属于 `v4.3.128`，不发半成品 tag。步骤 3 原鉴权后消费及全来源当前进度续读现已接入工作区，相关回归见当前记录；步骤 4 仍需独立提交发行及对应 CI/Release 核验。真实桌面和设备未测，不能将平台替身等同设备结果；6b 前台服务随后按[实施方案](download-foreground-service.md)推进，不缩小整体目标。
