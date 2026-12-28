/// Resolves the display names of [ids], asking Steam for the unknown ones.
///
/// [read] returns the cached name (Steam answers empty or `[unknown]` for
/// users it has not loaded) and [request] asks for it. Polls every
/// [pollInterval] until every name is there or [timeout] passes; ids that are
/// still unknown are left out.
Future<Map<int, String>> resolveUserNames(
  Iterable<int> ids, {
  required String Function(int id) read,
  required void Function(int id) request,
  bool Function()? isCancelled,
  Duration timeout = const Duration(seconds: 5),
  Duration pollInterval = const Duration(milliseconds: 100),
}) async {
  final names = <int, String>{};
  final pending = ids.toSet();
  void collect() => pending.removeWhere((id) {
    final name = read(id);
    if (name.isEmpty || name == '[unknown]') return false;
    names[id] = name;
    return true;
  });

  collect();
  pending.forEach(request);
  final elapsed = Stopwatch()..start();
  while (pending.isNotEmpty && elapsed.elapsed < timeout) {
    await Future<void>.delayed(pollInterval);
    if (isCancelled?.call() ?? false) break;
    collect();
  }
  return names;
}
