import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/services/remote_video_clip_service.dart';

void main() {
  test('取消停滞的下载会断开连接并清理半成品，下一次仍能下载', () async {
    final temp = await Directory.systemTemp.createTemp('clip-test');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      await server.close(force: true);
      await temp.delete(recursive: true);
    });
    final uri = Uri.parse('http://127.0.0.1:${server.port}/clip');
    final service = RemoteVideoClipService(
      baseUri: uri,
      accessHeaders: const {},
      temporaryDirectory: () async => temp,
    );
    server.listen((request) async {
      final response = request.response;
      response.bufferOutput = false;
      response.contentLength = request.uri.path == '/clip' ? 65536 : 4;
      if (request.uri.path == '/clip') response.add(List.filled(32768, 1));
      response.add([1, 2]);
      await response.flush();
      if (request.uri.path == '/clip') return;
      response.add([3, 4]);
      await response.close();
    });
    final cancel = ClipDownloadCancellation();
    var started = false;
    await expectLater(
      service
          .download(
            uri,
            cancellation: cancel,
            onProgress: (_) {
              if (started) return;
              started = true;
              Future<void>.delayed(
                const Duration(milliseconds: 50),
                cancel.cancel,
              );
            },
          )
          .timeout(const Duration(seconds: 5)),
      throwsA(isA<IOException>()),
    );
    expect(temp.listSync(recursive: true).whereType<File>(), isEmpty);
    expect(started, isTrue);
    final file = await service.download(
      uri.resolve('/retry'),
      cancellation: ClipDownloadCancellation(),
    );
    expect(await file.readAsBytes(), [1, 2, 3, 4]);
  });

  test('下载写入中途失败清理临时文件', () async {
    final temp = await Directory.systemTemp.createTemp('clip-error');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      await server.close(force: true);
      await temp.delete(recursive: true);
    });
    final uri = Uri.parse('http://127.0.0.1:${server.port}/clip');
    final service = RemoteVideoClipService(
      baseUri: uri,
      accessHeaders: const {},
      temporaryDirectory: () async => temp,
    );
    server.listen((request) async {
      request.response.contentLength = 2;
      request.response.add([1, 2]);
      await request.response.close();
    });
    await expectLater(
      service.download(uri, onProgress: (_) => throw StateError('interrupted')),
      throwsStateError,
    );
    expect(temp.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('设备剪辑使用专用路径并逐请求调用签名器', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final List<String> requests = <String>[];
    final Future<void> serving = server.forEach((HttpRequest request) async {
      requests.add(
        '${request.method} ${request.uri.path} ${request.headers.value('x-test-auth')}',
      );
      await utf8.decoder.bind(request).join();
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        request.uri.path.endsWith('/clip/timeline')
            ? '{"frames":[]}'
            : request.uri.path.endsWith('/clip')
            ? '{"taskId":"task-1"}'
            : '{"status":"completed","downloadUrl":"/api/mobile-backup/clips/result.mp4?ticket=ok"}',
      );
      await request.response.close();
    });
    final List<String> signed = <String>[];
    final RemoteVideoClipService service = RemoteVideoClipService(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      accessHeaders: const <String, String>{},
      deviceScoped: true,
      requestAuthorizer: (request, body, method, path) {
        signed.add('$method $path ${body.isNotEmpty}');
        request.headers.set('X-Test-Auth', 'signed');
      },
    );

    try {
      await service.loadTimeline(7);
      expect(await service.start(7, 0, 2), 'task-1');
      expect((await service.task('task-1'))['status'], 'completed');
      await service.cancel('task-1');
    } finally {
      await server.close(force: true);
      await serving;
    }

    expect(requests, <String>[
      'POST /api/mobile-backup/videos/7/clip/timeline signed',
      'POST /api/mobile-backup/videos/7/clip signed',
      'GET /api/mobile-backup/clip-tasks/task-1 signed',
      'POST /api/mobile-backup/clip-tasks/task-1/cancel signed',
    ]);
    expect(signed, <String>[
      'POST /api/mobile-backup/videos/7/clip/timeline true',
      'POST /api/mobile-backup/videos/7/clip true',
      'GET /api/mobile-backup/clip-tasks/task-1 false',
      'POST /api/mobile-backup/clip-tasks/task-1/cancel false',
    ]);
  });

  test('剪辑下载逐请求签名并透出主机错误文案', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final List<String> requests = <String>[];
    final Future<void> serving = server.forEach((HttpRequest request) async {
      await utf8.decoder.bind(request).join();
      requests.add(
        '${request.method} ${request.uri.path} ${request.headers.value('x-test-auth')}',
      );
      request.response.statusCode = HttpStatus.forbidden;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        '{"errorCode":"clip_ticket_invalid","error":"剪辑文件链接已过期，请重新生成"}',
      );
      await request.response.close();
    });
    final RemoteVideoClipService service = RemoteVideoClipService(
      baseUri: Uri.parse('http://127.0.0.1:${server.port}'),
      accessHeaders: const <String, String>{},
      deviceScoped: true,
      requestAuthorizer: (request, body, method, path) {
        request.headers.set('X-Test-Auth', 'signed');
      },
    );

    await expectLater(
      service.download(
        Uri.parse(
          'http://127.0.0.1:${server.port}'
          '/api/mobile-backup/clips/result.mp4?ticket=expired',
        ),
      ),
      throwsA(
        isA<HttpException>().having(
          (HttpException error) => error.message,
          'message',
          '剪辑文件链接已过期，请重新生成',
        ),
      ),
    );
    await server.close(force: true);
    await serving;

    expect(requests, <String>[
      'GET /api/mobile-backup/clips/result.mp4 signed',
    ]);
  });
}
