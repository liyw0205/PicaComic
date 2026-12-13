# Pica Comic

简体中文 | [English](README.en.md)

[![Flutter](https://img.shields.io/badge/flutter-3.44.0-blue)](https://flutter.dev/)
[![许可证](https://img.shields.io/github/license/liyw0205/PicaComic)](https://github.com/liyw0205/PicaComic/blob/master/LICENSE)
[![最新版本](https://img.shields.io/github/v/release/liyw0205/PicaComic)](https://github.com/liyw0205/PicaComic/releases)
[![构建状态](https://github.com/liyw0205/PicaComic/actions/workflows/android.yml/badge.svg)](https://github.com/liyw0205/PicaComic/actions/workflows/android.yml)

Pica Comic 是一款基于 Flutter 的多源漫画阅读与下载应用。本仓库为持续维护的
`github.com/liyw0205/PicaComic` 分支。

## 下载与安装

使用与配置说明：[Obtainium 安装](docs/INSTALL.md)、[hosts 配置](docs/hosts.md)、
[自定义漫画源](docs/comic_source.md)。

在 [GitHub Releases](https://github.com/liyw0205/PicaComic/releases) 下载 Android 安装包。
也可以在 [Obtainium](https://github.com/ImranR98/Obtainium) 中添加以下仓库地址获取更新：

```text
https://github.com/liyw0205/PicaComic
```

[AUR 软件包](https://aur.archlinux.org/packages/pica-comic-bin) 由 Lilinzta 维护。

## 漫画源

内置漫画源：

- 哔咔漫画 (`picacg`)
- E-Hentai / ExHentai (`ehentai`)
- JMComic (`jm`)
- Hitomi (`hitomi`)
- HTManga (`htmanga`)
- nhentai (`nhentai`)

内置视频源：MissAV、Rule34Video、Hanime (`hanime1.me`)，在设置中单独启用。

以下远程 JavaScript 漫画源由配套的
[pica_configs 仓库](https://github.com/liyw0205/pica_configs) 提供：

- 包子漫画 (`baozi`)
- Komiic (`Komiic`)
- 图库漫画 (`tuku`)
- 漫画搬运 (`antbyw`)
- 开心看漫画 (`kxmanhua`)
- 大人漫画 (`drmh`)
- 肉肉漫画 (`rourou`)
- W漫画 (`wmanhua`)
- 阿吧漫画 (`abamh`，当前站点搜索为单页)

当前远程推荐源共9个。再漫画、新人漫画、笔趣漫画、快看漫画、漫客栈、咚漫已按要求移除，不再提供脚本安装或更新；用户已安装的源、收藏、历史及下载不会自动删除。

## 功能

- 多源漫画浏览与搜索
- 在线阅读、章节历史与跨章节导航
- 图片翻译、整章预翻译与暂停恢复，支持 Android arm64 和 Linux x64
- 后台下载、断点续传、失败重试与完整性校验
- Android 下载前台服务与实时进度通知
- 本地收藏与漫画源收藏
- WebDAV 数据同步
- 归档导出与本地漫画库管理
- CBZ 导出，包含 ComicInfo 元数据、原始图片与章节书签

## 致谢

项目源自 [wgh136/PicaComic](https://github.com/wgh136/PicaComic)。
JM 图片重组算法参考 [JMComic-qt](https://github.com/tonquer/JMComic-qt)。
标签翻译使用 [EhTagTranslation 数据库](https://github.com/EhTagTranslation/Database)。
视频源协议参考 [HaRu](https://github.com/Hanestl/HaRu)，按本项目的网络、播放器与本地记录结构独立实现，见 [视频源参考记录](docs/video-sources.md)。
