import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:packing_proof_mobile/platform/adapters/pigeon_backup_platform.dart';
import 'package:packing_proof_mobile/services/lan_backup_service.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('native upload identity', (tester) async {
    expect(
      (await PackageInfo.fromPlatform()).packageName,
      'app.packingproof.mobile.integration_test',
    );
    final p = PigeonBackupNativePlatform();
    await p.disconnect();
    final s = await p.initialize({'autoEnabled': true});
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    const key =
        'ab1234567890ab1234567890ab1234567890ab1234567890ab1234567890abcd';
    final service = LanBackupService(
      platform: p,
      wifiConnected: () async => true,
    );
    final bytes = List.filled(4096, 1);
    final hash = sha256.convert(bytes).toString();
    final mac = Hmac(
      sha256,
      List.generate(
        32,
        (i) => int.parse(key.substring(i * 2, i * 2 + 2), radix: 16),
      ),
    );
    String sign(List<Object> fields) =>
        mac.convert(utf8.encode(fields.join('\n'))).toString();
    final accepted = <String>{};
    server.listen((r) async {
      final body = await r.fold<List<int>>([], (a, b) => a..addAll(b));
      String h(String n) => r.headers.value('X-EPM-$n') ?? '';
      final action = r.uri.pathSegments.last;
      Map<String, Object> result = {
        'protocol': 'packingproof',
        'protocolVersion': 1,
        'nodeName': 'test host',
        'backupCompatibility': {
          'hostVersion': '0.0.120',
          'protocol': 'mobile-backup-v2',
          'enrollmentVersion': 2,
          'authVersion': 3,
          'minimumMobileVersion': '0.5.23',
          'minimumMobileBuildNumber': 11036,
        },
        'nodeId': 'host',
        'capabilities': ['host', 'mobile-backup'],
      };
      if (action == 'enroll') {
        result = {
          'protocol': 'mobile-backup-v2',
          'version': 2,
          'authVersion': 3,
          'computerId': 'host',
          'computerName': 'test host',
          'deviceId': jsonDecode(utf8.decode(body))['deviceId'] as String,
          'deviceToken': key,
          'deviceName': 'test phone',
        };
      } else if (action != 'node-info') {
        final digest = sha256.convert(body).toString();
        final sig = sign([
          r.method,
          r.uri.path,
          h('Timestamp'),
          h('Nonce'),
          digest,
          s.deviceId.toLowerCase(),
        ]);
        if (h('Device-Id') != s.deviceId ||
            h('Content-SHA256') != digest ||
            h('Signature') != sig) {
          r.response.statusCode = 403;
          result = {'errorCode': 'device_token_invalid'};
        } else {
          accepted.add(action);
          final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
          result = switch (action) {
            'uploads' => {'uploadId': hash, 'offset': 0, 'chunkSize': 4096},
            'chunks' => {'offset': body.length},
            'complete' => {
              'status': 'verified',
              'recordId': 1,
              'fileSha256': hash,
              'authVersion': 3,
              'hostNodeId': 'host',
              'sourceDeviceId': s.deviceId,
              'sourceSessionId': 'test',
              'fileSizeBytes': bytes.length,
              'verifiedAtUnixSeconds': now,
              'receiptSignature': sign([
                'packingproof-verified-receipt-v3',
                'host',
                s.deviceId,
                'test',
                hash,
                bytes.length,
                1,
                now,
              ]),
            },
            _ => {'ok': true},
          };
        }
      }
      r.response.write(jsonEncode(result));
      await r.response.close();
    });
    final f = File(
      '${Directory.systemTemp.path}/auth-${DateTime.now().millisecondsSinceEpoch}.mp4',
    );
    try {
      await f.writeAsBytes(bytes);
      final connection = {
        'baseUrl': 'http://127.0.0.1:${server.port}',
        'computerId': 'host',
      };
      final oldKey = 'cd' * 32;
      await p.saveConnection({
        ...connection,
        'accessKey': oldKey,
        'replaceCredential': true,
      });
      service.debugApplyNativeSummaryForTesting(await p.summary());
      service.debugSetAccessKeyForTesting(oldKey);
      await service.connectToHost(Uri.parse(connection['baseUrl']!));
      // A heartbeat queued with the previous credential finishes after enrollment.
      await p.saveConnection({
        ...connection,
        'accessKey': oldKey,
        'deviceName': 'stale',
      });
      final retained = await p.loadAccessKey() == key;
      expect((await p.summary()).deviceName, 'test phone');
      final timestamp = DateTime.now().toUtc().toIso8601String();
      await p.enqueueJob({
        'filePath': f.path,
        'sessions': [
          {
            'id': 'test',
            'startedAt': timestamp,
            'endedAt': timestamp,
            'mediaStartMs': 0,
            'mediaEndMs': 1,
          },
        ],
      });
      for (var i = 0; i < 200; i++) {
        final job = (await p.jobsForPaths([f.path])).jobs.single;
        if (job.state == 'completed' || job.state == 'failed') break;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      expect((await p.jobsForPaths([f.path])).jobs.single.state, 'completed');
      expect(
        accepted,
        containsAll([
          'capabilities',
          'heartbeat',
          'uploads',
          'chunks',
          'complete',
        ]),
      );
      expect(retained, isTrue);
    } finally {
      await service.dispose();
      await p.disconnect();
      await server.close(force: true);
      await f.delete();
    }
  }, skip: !Platform.isAndroid);
}
