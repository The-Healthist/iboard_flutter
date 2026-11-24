import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';

import 'playback_work_queue.dart';

class PdfPageCacheManager {
  PdfPageCacheManager._();
  static final instance = PdfPageCacheManager._();
  static const _channel = MethodChannel('iboard/android_maintenance');
  static const _budget = 64 * 1024 * 1024;
  final _queue = PlaybackWorkQueue();
  final _jobs = <String, MediaWork<({String path, int count})>>{};

  Future<({String path, int count})> page(File pdf, String key, int index,
      {bool prefetch = false}) async {
    final root = await getTemporaryDirectory();
    final dir = await Directory(p.join(root.path, 'pdf_preview_v2'))
        .create(recursive: true);
    final id = sha256.convert(key.codeUnits).toString();
    final file = File(p.join(dir.path, '${id}_$index.png'));
    final count = File(p.join(dir.path, '$id.count'));
    final priority = prefetch ? MediaPriority.prefetch : MediaPriority.visible;
    final job = _jobs.putIfAbsent(
        file.path,
        () => _queue.add(priority, () async {
              if (await file.exists() && await count.exists()) {
                final total = int.tryParse(await count.readAsString()) ?? 0;
                if (total > index) {
                  await file.setLastModified(DateTime.now());
                  return (path: file.path, count: total);
                }
              }
              final part = File('${file.path}.part');
              try {
                final int total;
                if (Platform.isAndroid) {
                  final result = await _channel
                      .invokeMapMethod<String, int>('renderPdfPage', {
                    'path': pdf.path,
                    'output': part.path,
                    'page': index,
                    'maxEdge': 1440,
                  });
                  total = result!['pageCount']!;
                } else {
                  final bytes = await pdf.readAsBytes();
                  final raster =
                      await Printing.raster(bytes, pages: [index], dpi: 96)
                          .first;
                  await part.writeAsBytes(await raster.toPng());
                  total = index + 1;
                }
                await part.rename(file.path);
                await count.writeAsString(total.toString());
                await _trim(dir, file.path);
                return (path: file.path, count: total);
              } finally {
                if (await part.exists()) await part.delete();
              }
            }));
    job.promote(priority);
    try {
      return await job.result;
    } finally {
      if (identical(_jobs[file.path], job)) _jobs.remove(file.path);
    }
  }

  Future<void> _trim(Directory dir, String keep) async {
    final pages = <(File, FileStat)>[];
    final liveIds = <String>{};
    final counts = <File>[];
    var total = 0;
    await for (final item in dir.list()) {
      if (item is! File) continue;
      if (item.path.endsWith('.count')) counts.add(item);
      if (!item.path.endsWith('.png')) continue;
      final stat = await item.stat();
      pages.add((item, stat));
      total += stat.size;
    }
    pages.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    for (final (file, stat) in pages) {
      if (total > _budget && file.path != keep) {
        await file.delete();
        total -= stat.size;
      } else {
        liveIds.add(p.basename(file.path).split('_').first);
      }
    }
    for (final file in counts) {
      if (!liveIds.contains(p.basenameWithoutExtension(file.path)))
        await file.delete();
    }
  }
}
