# 视频源参考与接入记录

## HaRu

- 仓库：<https://github.com/Hanestl/HaRu>
- 核查版本：`2065beb7ae61742013039d5d07a37e5653604c2c`，2026-12-13。
- 许可：MIT，Copyright (c) 2026 Hanestl。
- 参考范围：`site_parser.dart`、`hanime1_parser.dart`、`hanime1_api.dart` 和站点端点文档中的请求路径、页面字段、媒体请求头和分区参数。
- 本项目独立实现源适配；使用既有 Dio、CookieJar、原生播放器、本地收藏、HistoryManager 和续播存储，不复制 Riverpod/GoRouter、UI、账号系统和整套后台预取。
- 未搬运其来源于其他仓库的翻译或筛选资产。分类与排序使用站点参数值，不把显示译文发给接口。

## Rule34Video 播放修复

现场最小 Range 对照：同一个新详情页中的播放地址，带该页返回的 Cookie 时返回 `206` 和 1024 字节媒体数据，不带 Cookie 返回 `403`、空正文。`r34cPlayerVars` 仅过滤广告配置，不改变媒体地址。

播放器中转现在对每个请求与重定向目标按域名、路径、有效期选择 Cookie，保留 User-Agent、Referer、Range 和 If-Range；CDN 不接收不匹配域的账号 Cookie。本地中转 URL 不包含源地址或凭据。下载复用同一中转，避免再次丢失 Cookie。

## Hanime

这里的 Hanime 为 HaRu 对应的 `https://hanime1.me`。

| 功能 | 端点 / 实现 |
| --- | --- |
| 首页 | `GET /`，同一正文提取各区卡片 |
| 搜索、分类、排序 | `GET /search?query=...&genre=...&sort=...&page=...` |
| 标签 | 搜索参数 `tags[]`，由详情标签触发 |
| 详情、播放源 | `GET /watch?v=数字ID`，解析 HTML 内 MP4 源，按清晰度选择 |
| 系列、推荐 | 同一详情正文的系列与 `#related-tabcontent`，不额外拉随机列表 |
| 收藏、记录 | 复用本地收藏；浏览访问和实际播放历史分开，独立续播文件 |
| Cloudflare | 复用公共验证入口、持久 Cookie 与验证时的 UA，关闭源立即取消请求 |

默认关闭新源，旧版本设置升级不会改变已有源的开关。需要在“内置漫画源”启用 Hanime。

本轮不提供 Hanime 站点账号、在线收藏同步、评论写入和下载队列入口。尚未核验这些业务，不显示无效按钮。没有播放源时仍可查看详情，不把缺源报成验证失败。

现场直连 Hanime 首页返回 Cloudflare `403`。离线结构和模拟播放测试不能代替通过验证后的真机播放验收。

## 本轮验证

- Rule34Video 使用本项目解析器和流式中转实测最小 Range：`206`、1024 字节、`video/mp4`；不下载全片。
- HaRu 搜索、分类、详情快照在本地去除归档 URL 前缀后核对：搜索 59 条、分类 41 条，详情 3 个 MP4 清晰度、3 集其他系列、60 条推荐。归档前缀兼容逻辑仅用于核查脚本，不放宽 App 的站点身份判断。
- 回归覆盖 Cookie 域/路径和 CDN 跳转隔离、验证入口、代理下载、Hanime 设置迁移与请求取消、本地收藏入口、浏览/播放历史和独立续播；详情沿用本子布局。
