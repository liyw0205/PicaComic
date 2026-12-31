import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/source_network_policy.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('changing the configured proxy clears open source circuits', () async {
    final oldSettings = List<String>.from(appdata.settings);
    final oldOverrides = HttpOverrides.current;
    final oldProxyOverrides = proxyHttpOverrides;
    addTearDown(() {
      appdata.settings = oldSettings;
      proxyHttpOverrides = oldProxyOverrides;
      HttpOverrides.global = oldOverrides;
      SourceNetworkPolicy.instance.reset();
    });
    appdata.settings[8] = '';
    appdata.settings[91] = '0';
    appdata.settings[58] = '0';
    proxyHttpOverrides = null;
    await setNetworkProxy();

    final policy = SourceNetworkPolicy.instance;
    policy.configure(
      'proxy-switch-test',
      const SourceNetworkConfig(
        minInterval: Duration.zero,
        failureThreshold: 1,
        circuitCooldown: Duration(minutes: 1),
      ),
    );
    final request = RequestOptions(
      path: 'https://fixture.test',
      extra: {'sourceKey': 'proxy-switch-test'},
    );
    final lease = await policy.beforeRequest(request);
    policy.reportFailure(lease, const SocketException('offline'));
    expect(
      (policy.diagnosticSummary()['proxy-switch-test'] as Map)['state'],
      'open',
    );

    appdata.settings[8] = 'http://127.0.0.1:8080';
    await setNetworkProxy();
    final health = policy.diagnosticSummary()['proxy-switch-test'] as Map;
    expect(health['state'], isNot('open'));
    expect(health['cooldownRemainingMs'], 0);
    expect(health['consecutiveFailures'], 0);
  });
}
