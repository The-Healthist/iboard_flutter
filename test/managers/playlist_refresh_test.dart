import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:iboard_app/managers/playback_work_queue.dart';
import 'package:iboard_app/managers/playlist_refresh.dart';

void main() {
  test(
      'keeps a playable revision while new media is prepared, removes withdrawn IDs',
      () async {
    final media = Completer<bool>();
    final snapshots = <List<(int, String)>>[];
    final refresh = refreshPlaylist(
      previous: [(1, 'old'), (2, 'withdrawn')],
      incoming: [(1, 'new'), (3, 'other')],
      id: (item) => item.$1,
      sameMedia: (a, b) => a.$2 == b.$2,
      prepare: (item) => item.$1 == 1 ? media.future : Future.value(false),
      publish: (items) async => snapshots.add(items),
    );
    expect(snapshots, [
      [(1, 'old')]
    ]);
    media.complete(true);
    await refresh;
    expect(snapshots.last, [(1, 'new')]);
  });

  test('visible media and promoted prefetch precede a queued APK', () async {
    final queue = PlaybackWorkQueue();
    final order = <String>[];
    final apk = queue.add(MediaPriority.update, () async => order.add('APK'));
    final prefetch =
        queue.add(MediaPriority.prefetch, () async => order.add('prefetch'));
    final visible =
        queue.add(MediaPriority.visible, () async => order.add('visible'));
    final promoted =
        queue.add(MediaPriority.prefetch, () async => order.add('promoted'));
    promoted.promote(MediaPriority.visible);
    await Future.wait(
        [apk.result, prefetch.result, visible.result, promoted.result]);
    expect(order, ['visible', 'promoted', 'prefetch', 'APK']);
  });
}
