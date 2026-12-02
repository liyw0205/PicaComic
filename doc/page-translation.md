# 阅读器图片翻译

Android arm64 阅读器顶部的翻译菜单提供「翻译当前页」「显示原图」「重新翻译当前页」。第一次使用时填写 OpenAI 兼容服务的地址、模型名称、API Key 和目标语言。本机服务也支持回环地址。服务配置保存在系统安全存储中。

首次识别时下载检测模型、识别模型及字典，共 21,450,835 字节。应用按文件校验 SHA-256，识别在本机完成，翻译请求仅包含文字。切回原图或翻动页面后，用户仍可继续阅读。再次翻译相同内容时复用已有结果，切换服务后可点「重新翻译当前页」更新译文。清理图片缓存后可用已存译文重绘，清除全部用户数据会移除译文和服务配置。

OCR 与排版代码及测试样页来自 [Et3rW/PicaComic](https://github.com/Et3rW/PicaComic/tree/06ff90f69d85c4492e99770b91c5f4fe3977cb17/lib/foundation/page_translation)，采用项目的 [MIT 许可证](../LICENSE)。推理运行库采用 [ONNX Runtime 1.23.0](https://github.com/microsoft/onnxruntime/tree/v1.23.0)，模型采用 [RapidOCR](https://www.modelscope.cn/models/RapidAI/RapidOCR) 发布的 PaddleOCR PP-OCRv4 mobile 检测与 PP-OCRv5 mobile 识别模型。

开发时用以下命令对真实模型运行中英日文固定样页。模型目录包含 `det.onnx`、`rec.onnx` 和 `dict.txt`。

```sh
dart tool/verify_page_ocr.dart /path/to/libonnxruntime.so /path/to/models
```
