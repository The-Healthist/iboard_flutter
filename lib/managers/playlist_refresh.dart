/// Reconcile an authoritative playlist with the last playable snapshot.
/// Missing IDs are removed immediately; changed items are published only after
/// their media is available. The previous revision of an ID can keep playing.
Future<void> refreshPlaylist<T>({
  required List<T> previous,
  required List<T> incoming,
  required int Function(T) id,
  required bool Function(T, T) sameMedia,
  required Future<bool> Function(T) prepare,
  required Future<void> Function(List<T>) publish,
}) async {
  final old = {for (final item in previous) id(item): item};
  final ready = <int, T>{};
  final pending = <T>[];
  for (final item in incoming) {
    final prior = old[id(item)];
    if (prior != null) {
      ready[id(item)] = prior;
      if (sameMedia(prior, item)) {
        ready[id(item)] = item;
        continue;
      }
    }
    pending.add(item);
  }
  List<T> snapshot() => [
        for (final item in incoming)
          if (ready.containsKey(id(item))) ready[id(item)]!
      ];
  await publish(snapshot());
  var changed = false;
  for (final item in pending) {
    if (await prepare(item)) {
      ready[id(item)] = item;
      changed = true;
    }
  }
  if (changed) await publish(snapshot());
}
