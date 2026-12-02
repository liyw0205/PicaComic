# 阅读器图片翻译

Android arm64 阅读器顶部的翻译菜单提供「翻译当前页」「显示原图」「重新翻译当前页」。第一次使用时填写 OpenAI 兼容服务的地址、模型名称、API Key 和目标语言。本机服务也支持回环地址。服务配置保存在系统安全存储中。

首次识别时下载检测模型、识别模型及字典，共 21,450,835 字节。应用按文件校验 SHA-256，识别在本机完成，翻译请求仅包含文字。切回原图或翻动页面后，用户仍可继续阅读。再次翻译相同内容时复用已有结果，切换服务后可点「重新翻译当前页」更新译文。清理图片缓存后可用已存译文重绘，清除全部用户数据会移除译文和服务配置。

OCR 与排版代码及测试样页来自 [Et3rW/PicaComic](https://github.com/Et3rW/PicaComic/tree/06ff90f69d85c4492e99770b91c5f4fe3977cb17/lib/foundation/page_translation)，采用项目的 [MIT 许可证](../LICENSE)。推理运行库采用 [ONNX Runtime 1.23.0](https://github.com/microsoft/onnxruntime/tree/v1.23.0)，模型采用 [RapidOCR](https://www.modelscope.cn/models/RapidAI/RapidOCR) 发布的 PaddleOCR PP-OCRv4 mobile 检测与 PP-OCRv5 mobile 识别模型。

## 整章任务

在详情页点「预翻译」选择章节，或在阅读器的翻译菜单点「预翻译本章」。开启「按书自动翻译」后，进入本书章节会自动排队，阅读时先显示原图，当前页译图就绪后自动显示。退出阅读器后已启动的任务继续执行。「阅读设置 → 翻译任务」可查看进度、暂停、取消和重试。

应用重启时从本机任务库恢复待处理页。任务在发送翻译请求前记录页码。遇到结果未知的页，可从任务菜单选择页码手动重试。连续三页失败会暂停该章节。翻译配置和译文从 `4.3.91` 起可跨启动保留。

## Android 发行体积

下表记录相邻发行版本四种 APK 的实际下载大小，单位为 MiB。

| APK | 4.3.89 | 4.3.90 | 增量 |
| --- | ---: | ---: | ---: |
| arm64-v8a | 19.68 | 26.34 | 6.663 |
| armeabi-v7a | 16.12 | 16.16 | 0.039 |
| x86_64 | 16.51 | 16.54 | 0.030 |
| 通用 | 44.60 | 51.33 | 6.730 |

arm64 和通用包中的 OCR 运行库压缩后占 6,934,295 字节，安装解压后占 19,242,472 字节。两项数值来自[发布构建](https://github.com/liyw0205/PicaComic/actions/runs/46811296680)。

开发时用以下命令对真实模型运行中英日文固定样页。模型目录包含 `det.onnx`、`rec.onnx` 和 `dict.txt`。

```sh
dart tool/verify_page_ocr.dart /path/to/libonnxruntime.so /path/to/models
```
