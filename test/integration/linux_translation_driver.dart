import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver(
    timeout: const Duration(minutes: 5),
    responseDataCallback: (data) async {
      if (data == null) throw StateError('Missing Linux translation report');
      final directory = Directory('build/linux/translation-integration');
      await directory.create(recursive: true);
      for (final name in ['original', 'translated']) {
        final image = data.remove('${name}Screenshot') as String;
        await File('${directory.path}/$name.png')
            .writeAsBytes(base64Decode(image));
      }
      await File('${directory.path}/report.json')
          .writeAsString(const JsonEncoder.withIndent('  ').convert(data));
    });
