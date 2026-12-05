import 'dart:io';

import 'package:xml/xml.dart';

void main(List<String> args) {
  if (args.length != 3) {
    throw ArgumentError(
        'Expected source manifest, package and output manifest');
  }
  final document = XmlDocument.parse(File(args[0]).readAsStringSync());
  document.rootElement.setAttribute('package', args[1]);
  final application = document.rootElement.getElement('application')!;
  if (application.getAttribute('android:name') == r'${applicationName}') {
    application.setAttribute('android:name', 'android.app.Application');
  }
  for (final provider in application.findElements('provider')) {
    final authority = provider.getAttribute('android:authorities');
    if (authority != null) {
      provider.setAttribute('android:authorities',
          authority.replaceAll(r'${applicationId}', args[1]));
    }
  }
  File(args[2]).writeAsStringSync(document.toXmlString());
}
