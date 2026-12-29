import 'dart:async';

/// Keeps a repeated send of "the current state" within Discord's limit of 5
/// activity updates per 20 seconds.
///
/// Sends over the limit collapse into one, made as soon as the limit allows.
class SendLimiter {
  SendLimiter(this._send);

  static const _limit = 5;
  static const _window = Duration(seconds: 20);

  final Future<void> Function() _send;
  final _recent = <Timer>{};
  var _waiting = false;

  /// Sends now if the limit allows and completes with the outcome. Otherwise
  /// completes at once and sends later, ignoring a failure.
  Future<void> send() {
    if (_recent.length >= _limit) {
      _waiting = true;
      return Future.value();
    }
    _waiting = false;
    late final Timer timer;
    timer = Timer(_window, () {
      _recent.remove(timer);
      if (_waiting) send().ignore();
    });
    _recent.add(timer);
    return _send();
  }

  /// Forgets everything, including a waiting send.
  void reset() {
    for (final timer in _recent) {
      timer.cancel();
    }
    _recent.clear();
    _waiting = false;
  }
}
