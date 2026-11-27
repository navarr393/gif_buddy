import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:gif_buddy/gif_buddy_client.dart';

void main() {
  test('showLoading asks the device to show its loading screen', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requests = <String>[];
    final subscription = server.listen((request) async {
      requests.add('${request.method} ${request.uri.path}');
      request.response.headers.contentType = ContentType.json;
      request.response.write('{"loading":true}');
      await request.response.close();
    });
    try {
      await GifBuddyClient('127.0.0.1:${server.port}').showLoading();
      expect(requests, ['GET /loading']);
    } finally {
      await subscription.cancel();
      await server.close(force: true);
    }
  });

  test('showLoading never throws when the device is unreachable', () async {
    // Port 1 on loopback refuses connections; the upload should still go on.
    await expectLater(GifBuddyClient('127.0.0.1:1').showLoading(), completes);
  });

  test('uploadGif posts the raw bytes to /gif and returns the size', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    late String method, path, contentType;
    late List<int> body;
    final subscription = server.listen((request) async {
      method = request.method;
      path = request.uri.path;
      contentType = request.headers.contentType?.mimeType ?? '';
      body = await request.fold<List<int>>([], (all, chunk) => all..addAll(chunk));
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'ok': true, 'size': body.length}));
      await request.response.close();
    });
    try {
      final bytes = Uint8List.fromList(utf8.encode('GIF89a fake gif bytes'));
      final size = await GifBuddyClient('127.0.0.1:${server.port}').uploadGif(bytes);
      expect(method, 'POST');
      expect(path, '/gif');
      expect(contentType, 'application/octet-stream');
      expect(body, bytes);
      expect(size, bytes.length);
    } finally {
      await subscription.cancel();
      await server.close(force: true);
    }
  });

  test('uploadGif reports a too-large GIF (HTTP 413)', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final subscription = server.listen((request) async {
      await request.drain<void>();
      request.response.statusCode = 413;
      request.response.write('payload too large or empty');
      await request.response.close();
    });
    try {
      await expectLater(
        GifBuddyClient('127.0.0.1:${server.port}').uploadGif(Uint8List(16)),
        throwsA(isA<PayloadTooLargeException>()),
      );
    } finally {
      await subscription.cancel();
      await server.close(force: true);
    }
  });
}
