# 翻译性能评估与实施

日期：2026-12-02。对应整合方案 2c，基线代码为 `v4.3.104`。本轮先测 OCR 会话复用和并发，不修改应用默认性能设置。

## 当前路径与复现

`page_translation.dart` 在文字缓存未命中时调用 `recognizePage`。`ocr_engine.dart` 每页启动 isolate，读取字典、加载检测/识别会话，处理后释放；会话内部各用 2 个推理线程。`chapter_tasks.dart` 每次处理一页，但阅读器和其他任务也能同时调用 OCR，单章节串行不能证明全局只有一个 OCR 请求。

工具 `tool/benchmark_translation_ocr.dart` 用当前检测、识别、分组和过滤逻辑对比每页重新加载、单 worker 复用会话、双 worker。每种方案启动独立子进程，避免前一方案污染累计峰值；所有页面校验固定中英日文结果。复用分支按当前算法组合检测/识别与分组，并非应用已接入的新 worker。

准备与应用一致的三个模型文件（路径与 SHA-256 见 `translation_models.dart`），以及可在宿主加载的 ONNX Runtime 1.23.0。然后在仓库根目录运行：

```sh
dart tool/verify_page_ocr.dart /path/to/libonnxruntime.so /path/to/models
dart tool/benchmark_translation_ocr.dart /path/to/libonnxruntime.so /path/to/models
dart compile exe tool/benchmark_translation_ocr.dart -o build/ocr-benchmark
chmod u+x build/ocr-benchmark
build/ocr-benchmark /path/to/libonnxruntime.so /path/to/models build/ocr-aot.json 6
```

最后一个参数为页数，范围 2 至 20，默认 4；输出路径默认为 `build/translation-performance/ocr-report.json`。模型和运行库不由评估工具下载，不打包进工具；Android 与桌面宿主必须使用各自可加载的运行库。

## 实测与限制

本次 Termux Android arm64、Dart 3.12.2，先用 `v4.3.103` arm64 APK 中的运行库验证 OCR，再运行工具。APK SHA-256 与 GitHub Release digest 一致，三个模型 SHA-256 与应用清单一致；报告保留运行库和模型摘要。AOT 工具独立编译，使用同一 800 × 1100 人工样页重复 6 次，每次识别 7 行、组合为 4 块。下表两次运行均为各自独立进程。

| 方案 | 第一轮 6 页耗时 | 第二轮 6 页耗时 | 第一轮进程峰值 | 第二轮进程峰值 |
| --- | ---: | ---: | ---: | ---: |
| 当前每页加载，2 个推理线程 | 3108 ms | 3132 ms | 299.6 MiB | 229.6 MiB |
| 单 worker 复用，1 个推理线程 | 3124 ms | 3301 ms | 330.5 MiB | 330.2 MiB |
| 单 worker 复用，2 个推理线程 | 2294 ms | 2254 ms | 330.6 MiB | 330.9 MiB |
| 双 worker，各 1 个推理线程 | 1959 ms | 1931 ms | 614.9 MiB | 618.6 MiB |

固定原始结果：[第一轮](fixtures/ocr-performance-aot-20261202.json)、[第二轮](fixtures/ocr-performance-aot-repeat-20261202.json)。单 worker 双线程复用在这两个小样本中快约 26% 至 28%；双 worker 相比它只再快约 14% 至 15%，进程峰值增加约 86% 至 87%。复用方案模型初始化约 124 至 169 ms；改为单线程不能按名称当作低内存模式，它的峰值与双线程复用相近。

RSS 包含 VM、图片解码、ONNX 会话和原生分配器，且受回收时机影响；每页加载两次运行的峰值差别明显，不把差值写成模块独立增量。单 worker 复用在每个子进程完成后释放，实验没有覆盖长时间保留会话。AOT 工具没有 Flutter 引擎、GPU、网络原图、译图渲染和真实翻译 API，不代表 Flutter release 总内存或端到端阅读速度，也不能据单机固定页保证所有漫画的收益。

工具没有清空系统文件缓存。会话初始化数据表示本轮文件缓存条件下的加载开销，不能称为安装后首次使用或冷盘启动耗时。

## 实施取舍与验收

交付拆为三个批次：2c-1 完成 OCR 会话复用与生命周期，2c-2 完成图片准备与排队调度，2c-3 完成 API 请求并发及性能选项。当前 worker 仅有未验收草稿，不将下方基准工具结果记为应用接入已通过；批次状态和完成门槛统一见[主方案](fork-integration.md)。

1. **先交付一个有界 OCR worker。** 复用检测、识别会话时先保持一个 worker、每会话两个推理线程；建立显式释放和失败后重建路径。连续任务结束或空闲后释放会话，不能把评估中的短时复用改成永久驻留。是否默认启用复用由接入后的长页和生命周期验证决定，当前每页释放模式继续可用。
2. **分开限制各阶段。** 图片读取、OCR、原文消除、翻译请求分别管理，避免以“章节串行”代替全局并发限制。排队前后核对任务代次；当前页优先，取消或暂停后不再发送新请求。快滑返回可重新订阅；缓存和同页在途复用继续生效。
3. **先不开放双 OCR worker 的快速档。** 本次峰值增加明显；需要包含长条页、模型冷启动、原图/译图同时显示的 release 容量证据，再决定支持的平台、预算与上限。不能直接复制上游按桌面/手机区分的默认值。
4. **翻译请求并发单独交付。** 用可控本地接口验证并发计数、429/超时、暂停和取消、迟到响应、连续失败自动暂停。没有真实服务限流证据时保持保守默认，不把模拟服务的吞吐或计费行为当作服务商承诺。结果未知的请求继续手动重试，不自动重发。
5. **完成后按功能批次发布。** 覆盖同页重复请求、缓存命中不占 OCR 额度、worker 失败/释放/重建、配置快照、备份恢复等待任务，以及快滑原图回退。另记录冷/热耗时、峰值、实际页效果和同架构包大小；按开发约定中文提交并发布下一补丁 tag。

本轮只形成证据与下一批边界。单书阅读设置、图片增强、历史、收藏、聚合搜索和后续阶段继续保留在[主方案](fork-integration.md)。
