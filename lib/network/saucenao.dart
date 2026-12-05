import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../foundation/def.dart';
import 'app_dio.dart';
import 'source_network_policy.dart';

part 'saucenao_parser.dart';
part 'saucenao_databases.dart';

enum SauceNaoFailure {
  invalidInput,
  invalidImage,
  imageTooLarge,
  rateLimited,
  verification,
  invalidKey,
  network,
  service,
  invalidResponse,
  cancelled,
  settings,
}

class SauceNaoError implements Exception {
  const SauceNaoError(this.failure, {this.statusCode});
  final SauceNaoFailure failure;
  final int? statusCode;

  String get message => switch (failure) {
        SauceNaoFailure.invalidInput => '请输入有效的 HTTP(S) 图片地址',
        SauceNaoFailure.invalidImage => '图片无法读取或格式不支持',
        SauceNaoFailure.imageTooLarge => '图片大小或尺寸超过限制',
        SauceNaoFailure.rateLimited => '搜图额度已用完，请稍后重试',
        SauceNaoFailure.verification => '搜图服务需要网页验证',
        SauceNaoFailure.invalidKey => '搜图 API Key 无效',
        SauceNaoFailure.network => '搜图网络请求失败，请重试',
        SauceNaoFailure.service => '搜图服务无法处理本次请求',
        SauceNaoFailure.invalidResponse => '搜图响应无法识别',
        SauceNaoFailure.cancelled => '已停止搜索',
        SauceNaoFailure.settings => '搜图配置读取或保存失败',
      };

  @override
  String toString() => 'SauceNAO ${failure.name}, status:$statusCode';
}

class SauceNaoConfig {
  SauceNaoConfig({String apiKey = '', Iterable<int> databases = const []})
      : apiKey = apiKey.trim(),
        databases = Set.unmodifiable(databases);
  final String apiKey;
  final Set<int> databases;
  static const storageKey = 'tools.saucenao.configuration.v1';

  bool get valid =>
      (apiKey.isEmpty || RegExp(r'^[\x21-\x7e]{1,256}$').hasMatch(apiKey)) &&
      databases.every(sauceNaoDatabases.containsKey);

  List<int> get sortedDatabases => databases.toList()..sort();

  String encode() {
    if (!valid) throw const SauceNaoError(SauceNaoFailure.settings);
    return jsonEncode(
        {'version': 1, 'apiKey': apiKey, 'databases': sortedDatabases});
  }

  static SauceNaoConfig decode(String encoded) {
    try {
      if (encoded.length > 4096) throw const FormatException();
      final data = jsonDecode(encoded);
      if (data is! Map ||
          data['version'] != 1 ||
          data['apiKey'] is! String ||
          data['databases'] is! List ||
          !(data['databases'] as List).every((e) => e is int)) {
        throw const FormatException();
      }
      final config = SauceNaoConfig(
          apiKey: data['apiKey'],
          databases: (data['databases'] as List).cast<int>());
      if (!config.valid) throw const FormatException();
      return config;
    } catch (_) {
      throw const SauceNaoError(SauceNaoFailure.settings);
    }
  }
}

sealed class SauceNaoInput {
  const SauceNaoInput();
}

class SauceNaoUrl extends SauceNaoInput {
  const SauceNaoUrl._(this.uri);
  final Uri uri;

  static SauceNaoUrl parse(String input) {
    final uri = input.length <= 8192 ? _safeSauceNaoUri(input.trim()) : null;
    if (uri == null) throw const SauceNaoError(SauceNaoFailure.invalidInput);
    return SauceNaoUrl._(uri);
  }
}

class SauceNaoImage extends SauceNaoInput {
  const SauceNaoImage._(this.name, this.bytes, this.preview, this.extension);
  final String name;
  final Uint8List bytes, preview;
  final String extension;
  static const maxBytes = 25 * 1024 * 1024;
  static const maxPixels = 20000000;
  static const maxDimension = 12000;

  static Future<SauceNaoImage> fromFile(XFile file) async {
    try {
      if (await file.length() > maxBytes) {
        throw const SauceNaoError(SauceNaoFailure.imageTooLarge);
      }
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in file.openRead()) {
        if (buffer.length + chunk.length > maxBytes) {
          throw const SauceNaoError(SauceNaoFailure.imageTooLarge);
        }
        buffer.add(chunk);
      }
      return await prepare(file.name, buffer.takeBytes());
    } on SauceNaoError {
      rethrow;
    } catch (_) {
      throw const SauceNaoError(SauceNaoFailure.invalidImage);
    }
  }

  static Future<SauceNaoImage> prepare(String name, Uint8List data) async {
    if (data.length > maxBytes) {
      throw const SauceNaoError(SauceNaoFailure.imageTooLarge);
    }
    final extension = _imageExtension(data);
    if (extension == null)
      throw const SauceNaoError(SauceNaoFailure.invalidImage);
    final bytes = Uint8List.fromList(data).asUnmodifiableView();
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final width = descriptor.width, height = descriptor.height;
      if (width <= 0 ||
          height <= 0 ||
          width > maxDimension ||
          height > maxDimension ||
          width * height > maxPixels) {
        throw const SauceNaoError(SauceNaoFailure.imageTooLarge);
      }
      final scale = math.min(1.0, 512 / math.max(width, height));
      codec = await descriptor.instantiateCodec(
          targetWidth: math.max(1, (width * scale).round()),
          targetHeight: math.max(1, (height * scale).round()));
      image = (await codec.getNextFrame()).image;
      final preview = await image.toByteData(format: ui.ImageByteFormat.png);
      if (preview == null)
        throw const SauceNaoError(SauceNaoFailure.invalidImage);
      return SauceNaoImage._(name, bytes,
          preview.buffer.asUint8List().asUnmodifiableView(), extension);
    } on SauceNaoError {
      rethrow;
    } catch (_) {
      throw const SauceNaoError(SauceNaoFailure.invalidImage);
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  static String? _imageExtension(Uint8List b) {
    if (b.length < 12) return null;
    if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4e && b[3] == 0x47)
      return 'png';
    if (b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff) return 'jpg';
    if (ascii.decode(b.sublist(0, 3), allowInvalid: true) == 'GIF')
      return 'gif';
    if (ascii.decode(b.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
        ascii.decode(b.sublist(8, 12), allowInvalid: true) == 'WEBP')
      return 'webp';
    return null;
  }
}

class SauceNaoResult {
  SauceNaoResult(
      {required this.title,
      required this.details,
      this.similarity,
      this.thumbnail,
      required Iterable<Uri> links})
      : links = List.unmodifiable(links);
  final String title, details;
  final double? similarity;
  final Uri? thumbnail;
  final List<Uri> links;
}

class SauceNaoClient {
  SauceNaoClient({Dio? dio})
      : _dio = dio ?? (Dio()..httpClientAdapter = AppHttpAdapter(false)) {
    _dio.options.connectTimeout = const Duration(seconds: 15);
    _dio.options.headers['user-agent'] = webUA;
    _dio.options.extra['sourceKey'] = searchPolicyKey;
    for (final key in [searchPolicyKey, thumbnailPolicyKey]) {
      SourceNetworkPolicy.instance.configure(
          key,
          const SourceNetworkConfig(
              maxConcurrent: 2, maxRetries: 0, maxResponseBytes: maxHtmlBytes));
    }
  }
  final Dio _dio;
  static const maxHtmlBytes = 2 * 1024 * 1024;
  static const maxThumbnailBytes = 2 * 1024 * 1024;
  static const searchPolicyKey = 'tool:saucenao-search';
  static const thumbnailPolicyKey = 'tool:saucenao-thumbnails';
  static final endpoint = Uri.parse('https://saucenao.com/search.php');

  Future<List<SauceNaoResult>> search(
      SauceNaoInput input, SauceNaoConfig config, CancelToken cancelToken,
      {ProgressCallback? onSendProgress}) async {
    if (!config.valid) throw const SauceNaoError(SauceNaoFailure.settings);
    if (cancelToken.isCancelled)
      throw const SauceNaoError(SauceNaoFailure.cancelled);
    final query = <String, Object>{
      'output_type': 0,
      'numres': 10,
      'hide': 0,
      if (config.apiKey.isNotEmpty) 'api_key': config.apiKey,
      if (config.databases.isEmpty)
        'db': 999
      else
        'dbs[]': config.sortedDatabases
    };
    final form = FormData.fromMap(switch (input) {
      SauceNaoUrl() => {'url': input.uri.toString()},
      SauceNaoImage() => {
          'file': MultipartFile.fromBytes(input.bytes,
              filename: 'image.${input.extension}')
        },
    });
    try {
      final response = await _dio.post<ResponseBody>(endpoint.toString(),
          queryParameters: query,
          data: form,
          cancelToken: cancelToken,
          onSendProgress: onSendProgress,
          options: Options(
              responseType: ResponseType.stream,
              followRedirects: false,
              listFormat: ListFormat.multi,
              sendTimeout: const Duration(seconds: 30),
              receiveTimeout: const Duration(seconds: 30),
              validateStatus: (_) => true));
      final status = response.statusCode ?? 0;
      final body = response.data;
      if (body == null)
        throw const SauceNaoError(SauceNaoFailure.invalidResponse);
      final content = utf8.decode(
          await _readBytes(body, cancelToken, maxHtmlBytes),
          allowMalformed: true);
      if (cancelToken.isCancelled)
        throw const SauceNaoError(SauceNaoFailure.cancelled);
      if (status == 429)
        throw SauceNaoError(SauceNaoFailure.rateLimited, statusCode: status);
      if (status == 401)
        throw SauceNaoError(SauceNaoFailure.invalidKey, statusCode: status);
      if (status == 403)
        throw SauceNaoError(SauceNaoFailure.verification, statusCode: status);
      if (status >= 500)
        throw SauceNaoError(SauceNaoFailure.service, statusCode: status);
      if (status != 200)
        throw SauceNaoError(SauceNaoFailure.invalidResponse,
            statusCode: status);
      return parseSauceNaoHtml(content);
    } on SauceNaoError {
      rethrow;
    } on SourceNetworkException catch (error) {
      throw _sourceFailure(error);
    } on DioException catch (e) {
      throw SauceNaoError(
          e.type == DioExceptionType.cancel
              ? SauceNaoFailure.cancelled
              : SauceNaoFailure.network,
          statusCode: e.response?.statusCode);
    } on TimeoutException {
      throw const SauceNaoError(SauceNaoFailure.network);
    } on Exception {
      throw const SauceNaoError(SauceNaoFailure.network);
    }
  }

  Future<Uint8List> thumbnail(Uri uri, CancelToken token) async {
    if (token.isCancelled) {
      throw const SauceNaoError(SauceNaoFailure.cancelled);
    }
    final url = SauceNaoUrl.parse(uri.toString()).uri;
    try {
      final response = await _dio.get<ResponseBody>(url.toString(),
          cancelToken: token,
          options: Options(
              extra: const {'sourceKey': thumbnailPolicyKey},
              responseType: ResponseType.stream,
              followRedirects: false,
              receiveTimeout: const Duration(seconds: 30),
              validateStatus: (_) => true));
      final body = response.data;
      if (body == null) {
        throw const SauceNaoError(SauceNaoFailure.invalidResponse);
      }
      final bytes = await _readBytes(body, token, maxThumbnailBytes);
      if (response.statusCode != 200) {
        throw SauceNaoError(SauceNaoFailure.invalidResponse,
            statusCode: response.statusCode);
      }
      final image = await SauceNaoImage.prepare('thumbnail', bytes);
      if (token.isCancelled) {
        throw const SauceNaoError(SauceNaoFailure.cancelled);
      }
      return image.preview;
    } on SauceNaoError {
      rethrow;
    } on SourceNetworkException catch (error) {
      throw _sourceFailure(error);
    } on DioException catch (error) {
      throw SauceNaoError(
          CancelToken.isCancel(error)
              ? SauceNaoFailure.cancelled
              : SauceNaoFailure.network,
          statusCode: error.response?.statusCode);
    } on Exception {
      throw const SauceNaoError(SauceNaoFailure.network);
    }
  }

  SauceNaoError _sourceFailure(SourceNetworkException error) => SauceNaoError(
      switch (error.kind) {
        SourceNetworkErrorKind.cancelled => SauceNaoFailure.cancelled,
        SourceNetworkErrorKind.responseTooLarge =>
          SauceNaoFailure.invalidResponse,
        _ => SauceNaoFailure.network,
      },
      statusCode: error.statusCode);

  Future<Uint8List> _readBytes(
      ResponseBody body, CancelToken token, int limit) async {
    final done = Completer<Uint8List>();
    final bytes = BytesBuilder(copy: false);
    void fail(Object error, [StackTrace? stack]) {
      if (!done.isCompleted) done.completeError(error, stack);
    }

    final subscription =
        body.stream.timeout(const Duration(seconds: 30)).listen(
            (chunk) {
              if (done.isCompleted) return;
              if (bytes.length + chunk.length > limit) {
                fail(const SauceNaoError(SauceNaoFailure.invalidResponse));
              } else {
                bytes.add(chunk);
              }
            },
            onError: fail,
            onDone: () {
              if (!done.isCompleted) {
                done.complete(bytes.takeBytes());
              }
            });
    token.whenCancel
        .then((_) => fail(const SauceNaoError(SauceNaoFailure.cancelled)));
    try {
      if (token.isCancelled)
        fail(const SauceNaoError(SauceNaoFailure.cancelled));
      return await done.future;
    } finally {
      await subscription.cancel();
    }
  }

  void close() => _dio.close(force: true);
}
