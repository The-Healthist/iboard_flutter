import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iboard_app/providers/apk_transfer.dart';

void main() {
  for (final matches in [true, false]) {
    test('resumes only when server confirms the strong identity: $matches',
        () async {
      final temp = await Directory.systemTemp.createTemp('iboard_transfer');
      addTearDown(() => temp.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final dio = Dio();
      addTearDown(() => dio.close(force: true));
      var requests = 0;
      server.listen((request) async {
        requests++;
        if (requests == 1) {
          expect(request.headers.value('range'), 'bytes=2-');
          expect(request.headers.value('if-range'), '"first"');
          request.response.statusCode = 206;
          request.response.headers
              .set('etag', matches ? '"first"' : '"second"');
          request.response.headers.set('content-range', 'bytes 2-3/4');
          request.response.add([3, 4]);
        } else {
          expect(request.headers.value('range'), isNull);
          request.response.add([5, 6, 7, 8]);
        }
        await request.response.close();
      });
      final transfer = ApkTransfer(
          dio,
          Uri.parse('http://127.0.0.1:${server.port}/app.apk'),
          File('${temp.path}/app.apk'));
      await transfer.part.writeAsBytes([1, 2]);
      await transfer.tag.writeAsString('"first"');
      expect(await transfer.run(CancelToken(), (_, __) {}), matches);
      if (!matches) {
        expect(await transfer.part.exists(), isFalse);
        expect(await transfer.run(CancelToken(), (_, __) {}), isTrue);
      }
      expect(await transfer.part.readAsBytes(),
          matches ? [1, 2, 3, 4] : [5, 6, 7, 8]);
    });
  }
}
