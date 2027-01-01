import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

/// PlayFab rejected a request because the client sends too many (HTTP 429).
///
/// Internal; callers see a [PlatformOperationException].
class ThrottledException extends PlatformOperationException {
  const ThrottledException(super.message, {super.code, this.retryAfter});

  /// How long PlayFab asks to wait, if it says so.
  final Duration? retryAfter;
}
