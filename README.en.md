# Pica Comic

[简体中文](README.md) | English

[![Flutter](https://img.shields.io/badge/flutter-3.44.0-blue)](https://flutter.dev/)
[![License](https://img.shields.io/github/license/liyw0205/PicaComic)](https://github.com/liyw0205/PicaComic/blob/master/LICENSE)
[![Latest release](https://img.shields.io/github/v/release/liyw0205/PicaComic)](https://github.com/liyw0205/PicaComic/releases)
[![Build](https://github.com/liyw0205/PicaComic/actions/workflows/android.yml/badge.svg)](https://github.com/liyw0205/PicaComic/actions/workflows/android.yml)

Pica Comic is a Flutter comic reader and downloader with multiple source
adapters. This repository is the maintained fork at
`github.com/liyw0205/PicaComic`.

## Downloads

See [Obtainium setup](docs/INSTALL.en.md), [hosts configuration](docs/hosts.en.md),
and [custom source APIs](docs/comic_source.en.md) for usage and configuration.

Download Android packages from the [GitHub releases](https://github.com/liyw0205/PicaComic/releases)
page. The project can also be added to [Obtainium](https://github.com/ImranR98/Obtainium)
with this repository URL:

```text
https://github.com/liyw0205/PicaComic
```

An [AUR package](https://aur.archlinux.org/packages/pica-comic-bin) is maintained
by Lilinzta.

## Sources

Built-in sources:

- Pica Comic (`picacg`)
- E-Hentai / ExHentai (`ehentai`)
- JMComic (`jm`)
- Hitomi (`hitomi`)
- HTManga (`htmanga`)
- nhentai (`nhentai`)

Remote JavaScript sources are loaded from the companion
[pica_configs repository](https://github.com/liyw0205/pica_configs):

- Baozi Manga (`baozi`)
- Komiic (`Komiic`)
- Zaimanhua (`zaimanhua`)
- ManKeZhan (`mkzhan`)
- Dongman (`dongman`)
- Xinmanhua (`xinmanhua`)
- Tuku Manga (`tuku`)
- Biqu Manga (`biqumh`)
- Ant Manga (`antbyw`)
- Kuaikan Manga (`kuaikan`, public chapters only; paid/VIP restrictions retained)
- Kaixinkan Manga (`kxmanhua`)
- Daren Manga (`drmh`)
- Rourou Manga (`rourou`)

## Features

- Browse and search comics across configured sources
- Online reading with chapter history and boundary navigation
- Page translation, chapter pre-translation, and pause/resume on Android arm64 and Linux x64
- Background downloads with resume, retry, and integrity checks
- Android foreground download service with live progress notifications
- Local and source-backed favorites
- WebDAV data synchronization
- Archive export and local library management
- CBZ export with ComicInfo metadata, original pages, and chapter bookmarks

## Credits

The project originated from [wgh136/PicaComic](https://github.com/wgh136/PicaComic).
The JM image restructuring algorithm is adapted from
[JMComic-qt](https://github.com/tonquer/JMComic-qt). Tag translations use the
[EhTagTranslation database](https://github.com/EhTagTranslation/Database).
