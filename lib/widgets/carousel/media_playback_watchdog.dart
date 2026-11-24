import 'dart:async';
import 'package:video_player/video_player.dart';

/// MediaCodec can stop advancing without reporting a platform error.
class MediaPlaybackWatchdog {
  Timer? _timer;
  void watch(VideoPlayerController player, bool Function() shouldPlay,
      void Function() failed) {
    stop();
    var last = player.value.position;
    var since = DateTime.now();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      final value = player.value;
      if (!shouldPlay()) {
        since = DateTime.now();
        last = value.position;
        return;
      }
      if (last != value.position) since = DateTime.now();
      last = value.position;
      if (value.hasError ||
          DateTime.now().difference(since) >= const Duration(seconds: 8)) {
        stop();
        failed();
      }
    });
  }

  void stop() => _timer?.cancel();
}
