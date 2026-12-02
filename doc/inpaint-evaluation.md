# 原文消除评估

日期：2026-12-02。对应整合方案的 2b 批次，评估 CCBKV 固定提交 `f656aa86dd4c90232e99172361e0f88d8a29c62c`。这是采用方案的依据，当前应用尚未提供智能消除开关。

## 实际实现

CCBKV 的 `translation_pipeline.dart` 在重绘前调用 `TextInpainter.erase`，再由 `page_renderer.dart` 绘制译文。`inpaint.dart` 使用亮度阈值、笔画区域扩张、附近像素填充和两次平滑；这条已接通的路径是纯 Dart 算法，没有额外运行库、模型下载或翻译请求。源码中提到的 AI 回退不能作为神经网络修复已接入的证据。

沿用这个算法不增加模型体积，但会增加像素处理和临时缓冲。实际 APK 增量需要接入后对比同架构发行产物，不能提前记为零。算法授权沿用上游 MIT；正式采用时保留出处。

## 可复现验证

在仓库根目录运行：

```sh
bash tool/evaluate_fork_inpaint.sh
```

前提是已执行 `flutter pub get`，本地 Git 包含上述固定提交，且 PATH 中有 Dart、Bash、Git、tar 和 sed。脚本在临时目录提取固定源码与许可证，仅调整导入路径；评估脚本不进入应用包。默认结果写入 `build/inpaint-evaluation/report.json` 和 `comparison.png`，可通过第一个参数指定输出目录。图中从左至右是含字样本、消除结果和无字基准；从上至下是纯色、渐变、网点和穿过文字的线稿。

新克隆的仓库可先获取该固定提交：

```sh
git fetch https://github.com/CCBKV/PicaComic.git f656aa86dd4c90232e99172361e0f88d8a29c62c
```

样本使用人工构造的已知背景与笔画，直接提供文字区域，隔离 OCR 和翻译误差。每类样本 512 × 256，原文字形像素 7,320 个。下表的还原率指原文字形所在位置的灰度误差不超过 12，不代表真实漫画的整体识别率或修复质量。

| 背景 | 字形区域还原率 | 字形区域平均灰度误差 | 非文字像素误差超过 12 的数量 | 10 次运行的中位耗时 |
| --- | ---: | ---: | ---: | ---: |
| 纯色 | 100% | 0.00 | 0 | 2.59 ms |
| 渐变 | 100% | 0.34 | 0 | 2.24 ms |
| 网点 | 59.75% | 25.61 | 1,690 | 1.95 ms |
| 文字穿过线稿 | 88.52% | 24.84 | 1,289 | 1.96 ms |

实测环境为当前 Termux 主机的 Dart 3.12.2、Android arm64，未使用 ADB。额外构造 2000 × 5000、45 个文字区域的图片，消除步骤耗时 99.91 ms。该进程采样 RSS 为 331.86 MiB，进程累计峰值 554.28 MiB；进程还包括 JIT、样本生成、拼图和 PNG 编码，这些数值不能当作消除模块的独立内存增量，也不能代表 Flutter release 阅读器峰值。纯色样本的一次运行出现约 38 ms 的耗时，后续性能比较应区分冷启动和预热。固定的[原始结果](fixtures/inpaint-evaluation-20261202.json)保留完整精度；后续重跑时耗时与内存会变化。

## 采用结论与下一步

采用无模型的本地消除作为后续可选项，默认继续使用色块遮盖。纯色和简单渐变可以受益，网点和线稿样本已证明不能无条件替换当前渲染方式。后续批次按以下边界实施：

1. 优先按 OCR 保存的逐行区域消除，缺少行区域时使用对话块范围。原图与工作副本分开，原图始终可切换；只处理有译文的区域。
2. 像素分析与填充放在工作 isolate 中，限制同时处理的页数和工作区域。复杂背景或不可信的遮罩回退该区域的色块；异常回退整页原有色块重绘。
3. 新模式加入已有样式缓存标识，复用 OCR 和文字。切换模式不请求翻译，失败不清除文字和已保存译图。
4. 用本文四类样本、页面边缘、粗体、竖排及固定实际页验证，专门检查误擦线稿和字形残留；记录失败回退。真实页视觉检查和 Flutter release 内存/帧耗时验证完成前，不称为完整的复杂背景修复。
5. 在此基础上再评估 OCR、图片读取和翻译请求的独立并发上限；按实测开放参数，继续保持连续失败暂停及结果未知请求手动重试。

参考源码：[消除算法](https://github.com/CCBKV/PicaComic/blob/f656aa86dd4c90232e99172361e0f88d8a29c62c/lib/foundation/image_translation/inpaint.dart)、[实际调用](https://github.com/CCBKV/PicaComic/blob/f656aa86dd4c90232e99172361e0f88d8a29c62c/lib/foundation/image_translation/translation_pipeline.dart)、[渲染器](https://github.com/CCBKV/PicaComic/blob/f656aa86dd4c90232e99172361e0f88d8a29c62c/lib/foundation/image_translation/page_renderer.dart)。
