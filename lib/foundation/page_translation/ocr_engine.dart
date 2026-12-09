import 'dart:io';
import 'dart:isolate';

import 'ocr_types.dart';
import 'ort.dart';
import 'text_blocks.dart';
import 'text_detector.dart';
import 'text_recognizer.dart';

/// The model files one OCR run needs.
class OcrModelPaths {
  const OcrModelPaths({
    required this.detector,
    required this.recognizer,
    required this.dictionary,
  });

  final String detector;
  final String recognizer;
  final String dictionary;

  List<String> toList() => [detector, recognizer, dictionary];

  static OcrModelPaths fromList(List<dynamic> list) => OcrModelPaths(
        detector: list[0] as String,
        recognizer: list[1] as String,
        dictionary: list[2] as String,
      );
}

/// Detection, recognition and grouping for one page. Blocking: runs inside
/// an isolate (or directly in a test).
class OcrEngine {
  OcrEngine._(
      this._detectorSession, this._recognizerSession, List<String> dictionary)
      : _detector = TextDetector(_detectorSession),
        _recognizer = TextRecognizer(_recognizerSession, dictionary);

  static OcrEngine open(OcrModelPaths paths) {
    final dictionary = File(paths.dictionary).readAsLinesSync();
    final runtime = OrtRuntime.open();
    final detector = runtime.openSession(paths.detector);
    OrtSession? recognizer;
    try {
      recognizer = runtime.openSession(paths.recognizer);
      return OcrEngine._(detector, recognizer, dictionary);
    } catch (_) {
      try {
        recognizer?.close();
      } finally {
        detector.close();
      }
      rethrow;
    }
  }

  static List<TextBlock> recognize(RgbaImage image, OcrModelPaths paths) {
    final engine = open(paths);
    try {
      return engine.read(image);
    } finally {
      engine.close();
    }
  }

  final OrtSession _detectorSession, _recognizerSession;
  final TextDetector _detector;
  final TextRecognizer _recognizer;
  bool _closed = false;

  void close() {
    if (_closed) return;
    _closed = true;
    try {
      _recognizerSession.close();
    } finally {
      _detectorSession.close();
    }
  }

  /// Lines the recognizer is less sure of than this are noise more often than
  /// text: screentone, hair, speed lines.
  static const minConfidence = 0.6;

  List<TextBlock> read(RgbaImage image) {
    if (_closed) throw StateError('OCR engine is closed');
    var lines = <TextLine>[];
    for (var region in _detector.detectRegions(image)) {
      var line = _recognizer.read(image, region.rect, region: region);
      if (line.text.isNotEmpty && line.confidence >= minConfidence) {
        lines.add(line);
      }
    }
    return [
      for (var block in groupLines(image, lines))
        if (isWorthTranslating(block.text)) block,
    ];
  }
}

/// Page numbers, lone letters and runs of punctuation are not dialogue.
bool isWorthTranslating(String text) {
  var letters = 0;
  for (var rune in text.runes) {
    var isCjk = rune >= 0x2E80;
    var isLatinLetter = (rune >= 0x41 && rune <= 0x5A) ||
        (rune >= 0x61 && rune <= 0x7A) ||
        (rune >= 0xC0 && rune < 0x2E80 && rune != 0xD7 && rune != 0xF7);
    if (isCjk) return true;
    if (isLatinLetter) letters++;
  }
  return letters >= 2;
}

/// Isolates own their native sessions. A failed job releases them too.
Future<List<TextBlock>> recognizePage(RgbaImage image, OcrModelPaths paths,
    {String? runtimePath}) {
  return Isolate.run(() {
    OrtRuntime.libraryPath = runtimePath;
    try {
      return OcrEngine.recognize(image, paths);
    } finally {
      OrtRuntime.close();
    }
  });
}
