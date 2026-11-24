import 'dart:async';

enum MediaPriority { visible, prefetch, update }

/// One media transfer at a time on kiosk devices. Promote a queued prefetch
/// when it becomes visible. Running background transfers can yield at chunks.
class PlaybackWorkQueue {
  static final shared = PlaybackWorkQueue();
  final List<MediaWork<dynamic>> _pending = [];
  bool _running = false;

  bool hasHigherPriority(MediaPriority priority) =>
      _pending.any((job) => job.priority.index < priority.index);

  MediaWork<T> add<T>(MediaPriority priority, Future<T> Function() run) {
    final work = MediaWork<T>._(priority, run);
    _pending.add(work);
    scheduleMicrotask(_drain);
    return work;
  }

  Future<void> _drain() async {
    if (_running) return;
    _running = true;
    try {
      while (_pending.isNotEmpty) {
        var next = 0;
        for (var i = 1; i < _pending.length; i++) {
          if (_pending[i].priority.index < _pending[next].priority.index) {
            next = i;
          }
        }
        await _pending.removeAt(next)._run();
      }
    } finally {
      _running = false;
    }
  }
}

class MediaWork<T> {
  MediaWork._(this.priority, this._action);
  MediaPriority priority;
  final Future<T> Function() _action;
  final Completer<T> _result = Completer<T>();
  Future<T> get result => _result.future;

  void promote(MediaPriority priority) {
    if (priority.index < this.priority.index) this.priority = priority;
  }

  Future<void> _run() async {
    try {
      _result.complete(await _action());
    } catch (error, stack) {
      _result.completeError(error, stack);
    }
  }
}
