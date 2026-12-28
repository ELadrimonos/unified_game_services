import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'workshop_models.dart';

/// Maps a failing `EResult` to a [GameServiceException].
GameServiceException workshopErrorFor(int eresult, String what) {
  const names = {
    2: 'Fail',
    3: 'NoConnection',
    8: 'InvalidParam',
    9: 'FileNotFound',
    10: 'Busy',
    15: 'AccessDenied',
    16: 'Timeout',
    17: 'Banned',
    20: 'ServiceUnavailable',
    21: 'NotLoggedOn',
    24: 'InsufficientPrivilege',
    25: 'LimitExceeded',
    26: 'Revoked',
    27: 'Expired',
    29: 'DuplicateRequest',
  };
  final name = names[eresult] ?? 'EResult $eresult';
  final message = '$what failed: $name ($eresult).';
  return switch (eresult) {
    3 || 16 || 20 => NetworkException(message),
    _ => WorkshopException(message, eresult: eresult),
  };
}
