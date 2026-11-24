import 'dart:io';

import 'package:dio/dio.dart';

import '../managers/playback_work_queue.dart';

class UpdateFailure implements Exception {
  const UpdateFailure(this.message);
  final String message;
}

/// Resume only when the server confirms the exact same representation.
class ApkTransfer {
  ApkTransfer(this.dio, this.uri, File target)
      : part = File('${target.path}.part.apk'),
        tag = File('${target.path}.etag');
  final Dio dio;
  final Uri uri;
  final File part;
  final File tag;

  Future<void> clearPartial() async {
    if (await tag.exists()) await tag.delete();
    if (await part.exists()) await part.delete();
  }

  Future<bool> run(CancelToken cancel, void Function(int, int) progress) async {
    var offset =
        await part.exists() && await tag.exists() ? await part.length() : 0;
    final previous = offset > 0 ? await tag.readAsString() : null;
    if (!_strong(previous)) offset = 0;
    final response = await dio.getUri<ResponseBody>(uri,
        cancelToken: cancel,
        options: Options(
            responseType: ResponseType.stream,
            headers: {
              'Accept-Encoding': 'identity',
              if (offset > 0) 'Range': 'bytes=$offset-',
              if (offset > 0) 'If-Range': previous,
            },
            validateStatus: (s) => s == 200 || s == 206 || s == 416));
    final body = response.data!;
    final etag = response.headers.value('etag');
    final encoding = response.headers.value('content-encoding');
    final length =
        int.tryParse(response.headers.value('content-length') ?? '') ?? -1;
    final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
        .firstMatch(response.headers.value('content-range') ?? '');
    final start = int.tryParse(range?.group(1) ?? '');
    final end = int.tryParse(range?.group(2) ?? '');
    final rangeTotal = int.tryParse(range?.group(3) ?? '');
    final partial = response.statusCode == 206;
    if ((encoding != null && encoding != 'identity') ||
        response.statusCode == 416 ||
        (partial &&
            (offset <= 0 ||
                etag != previous ||
                start != offset ||
                end == null ||
                rangeTotal == null ||
                end < offset ||
                end >= rangeTotal ||
                (length >= 0 && length != end - offset + 1)))) {
      await body.stream.listen(null).cancel();
      await clearPartial();
      if (offset == 0) throw const UpdateFailure('服務器回傳無效的安裝包');
      return false;
    }
    if (!partial) {
      await clearPartial();
      offset = 0;
      if (_strong(etag)) await tag.writeAsString(etag!, flush: true);
    }
    final total = partial ? rangeTotal! : length;
    var received = offset;
    final output =
        await part.open(mode: partial ? FileMode.append : FileMode.write);
    try {
      await for (final bytes in body.stream) {
        if (cancel.isCancelled) {
          throw DioException(
              requestOptions: response.requestOptions,
              type: DioExceptionType.cancel);
        }
        await output.writeFrom(bytes);
        received += bytes.length;
        progress(received, total);
        if ((total < 0 || received < total) &&
            PlaybackWorkQueue.shared.hasHigherPriority(MediaPriority.update))
          return false;
      }
    } finally {
      await output.close();
    }
    if (received <= 0 ||
        (partial && received != end! + 1) ||
        (!partial && total >= 0 && received != total)) {
      throw DioException(
          requestOptions: response.requestOptions, error: 'Incomplete APK');
    }
    return total < 0 || received == total;
  }

  static bool _strong(String? value) =>
      value != null &&
      value.length >= 2 &&
      value.startsWith('"') &&
      value.endsWith('"');
}
