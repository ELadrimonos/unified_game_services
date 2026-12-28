import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io' show HttpClient, Platform;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart' show visibleForTesting;
import 'package:steamworks/steamworks.dart' as sw;
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'avatar_png.dart';
import 'steam_auth_ticket.dart';
import 'steam_exceptions.dart';
import 'user_names.dart';
import 'workshop/ffi_ugc_backend.dart';
import 'workshop/ugc_backend.dart';
import 'workshop/workshop_models.dart';
import 'workshop/workshop_service.dart';

export 'steam_auth_ticket.dart';
export 'steam_exceptions.dart';
export 'workshop/workshop_models.dart';

/// Runs [unregister] once the current dispatch finishes.
///
/// `Dispatcher.runFrame` iterates its callback/call-result `Set` while invoking
/// our handlers; removing from that set inside a handler throws
/// `ConcurrentModificationError`, so handlers must unregister asynchronously.
@visibleForTesting
void unregisterAfterDispatch(void Function() unregister) =>
    scheduleMicrotask(unregister);

/// Maps an error thrown by `SteamClient.init` to a [GameServiceException].
///
/// A restart request becomes [SteamRestartRequiredException]; any other
/// failure becomes [SignInFailedException] with [error] as its cause.
@visibleForTesting
GameServiceException mapSteamInitError(Object error) => switch (error) {
  sw.SteamRestartAppIfNecessaryError() => SteamRestartRequiredException(
    'Steam is relaunching the app; this process must exit.',
    error,
  ),
  sw.SteamInitializationError(:final message) => SignInFailedException(
    message.isEmpty
        ? 'Failed to initialize Steam.'
        : 'Failed to initialize Steam: $message',
    error,
  ),
  _ => SignInFailedException('Failed to initialize Steam.', error),
};

/// A provider for Steam, backed by the Steamworks SDK through the pure-Dart
/// [`steamworks`](https://pub.dev/packages/steamworks) FFI wrapper.
///
/// Advertises [GameCapability.achievements], [GameCapability.leaderboards],
/// [GameCapability.stats], [GameCapability.cloudSave],
/// [GameCapability.friends] and [GameCapability.presence].
///
/// **Availability.** Desktop only (Windows, macOS, Linux). The constructor
/// throws [UnsupportedError] on Android and iOS. On web the package exports a
/// stub with the same name whose constructor always throws [UnsupportedError].
/// Check [isSupported] before registering the provider.
///
/// **Host requirements.** The host app supplies:
///
/// - The Steamworks redistributable library next to the executable
///   (`steam_api64.dll` on Windows, `libsteam_api.so` on Linux,
///   `libsteam_api.dylib` on macOS).
/// - The app id, either as [appId] or in a `steam_appid.txt` file.
/// - The Steam client, running with the user logged in.
///
/// The published `steamworks` package ships Windows bindings; Linux and macOS
/// need bindings regenerated with `steamworks_gen`.
///
/// **Initialization.** The SDK initializes lazily on the first operation, and
/// [signIn] is the intended first call. If the game was not launched through
/// Steam, initialization throws [SteamRestartRequiredException]; any other
/// initialization failure throws [SignInFailedException]. Async results are
/// delivered through a callback pump that the provider runs every 50
/// milliseconds until [dispose].
///
/// **Gaps.** Steam has no programmatic sign-out, so [signOut] throws. There is
/// no direct incremental achievement API, so [incrementAchievement] throws.
///
/// **Steam-specific extras** that are not part of the unified interface:
/// [clearAchievement], [resetAllStats], [getSteamId64], [getWebApiAuthTicket]
/// and [cancelAuthTicket], plus the whole Steam Workshop (`ISteamUGC`) API:
/// every member whose name contains `Workshop`, for example
/// [queryWorkshopItems], [downloadWorkshopItem] and [publishWorkshopItem].
/// Reach them with `GameServices.provider<SteamProvider>()`.
class SteamProvider extends UnifiedGameServicesPlatform {
  @override
  String get providerId => 'steam';

  /// Whether Steam can run on the current platform.
  ///
  /// `true` on Windows, macOS and Linux, `false` elsewhere.
  static bool get isSupported =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// Creates a Steam provider.
  ///
  /// The Steamworks SDK is not initialized until the first operation. Throws
  /// [UnsupportedError] when [isSupported] is `false`.
  ///
  /// When [appId] is omitted, Steam reads the app id from `steam_appid.txt`.
  SteamProvider({this.appId}) {
    // Steam is desktop-only. dart:ffi compiles on Android/iOS, but the
    // Steamworks runtime lib does not exist there — fail fast with a clear
    // message instead of a cryptic DynamicLibrary.open error later.
    if (!isSupported) {
      throw UnsupportedError(
        'SteamProvider is desktop-only (Steamworks via dart:ffi) and cannot '
        'run on Android/iOS. Do not register it in a mobile build. See the '
        'package README.',
      );
    }
  }

  /// The Steam application id, or `null` to read it from `steam_appid.txt`.
  final int? appId;

  /// Friend flag `k_EFriendFlagImmediate` — the player's regular friends.
  static const int _friendFlagImmediate = 0x04;

  /// Set once `SteamAPI_Shutdown` has run in this process. The `steamworks`
  /// package cannot re-initialize after that (its singletons are never
  /// reset), so a later provider must fail clearly instead of calling into a
  /// shut-down SDK.
  static bool _apiShutDown = false;

  /// Test hook: pretends the SDK was shut down earlier in this process.
  @visibleForTesting
  static set debugApiShutDown(bool value) => _apiShutDown = value;

  sw.SteamClient? _client;
  WorkshopService? _workshopService;
  Timer? _pump;
  final StreamController<GameServiceEvent> _events =
      StreamController<GameServiceEvent>.broadcast();

  @override
  Set<GameCapability> get capabilities => const {
    GameCapability.achievements,
    GameCapability.leaderboards,
    GameCapability.stats,
    GameCapability.cloudSave,
    GameCapability.friends,
    GameCapability.presence,
    GameCapability.identityTokens,
    GameCapability.lobbies,
    GameCapability.invitations,
  };

  @override
  Stream<GameServiceEvent> get events => _events.stream;

  // ─── Lifecycle ─────────────────────────────────────────────────────────────

  /// Initializes the Steam client and starts the callback pump. Idempotent.
  sw.SteamClient _ensureInit() {
    final existing = _client;
    if (existing != null) return existing;
    if (_apiShutDown) {
      throw const PlatformOperationException(
        'Steam cannot be initialized again after dispose() in the same '
        'process: the Steamworks SDK was shut down. Keep one SteamProvider '
        'for the lifetime of the app.',
      );
    }
    try {
      sw.SteamClient.init(appId: appId);
    } catch (e) {
      throw mapSteamInitError(e);
    }
    final client = sw.SteamClient.instance;
    _client = client;
    _pump ??= Timer.periodic(
      const Duration(milliseconds: 50),
      (_) => client.runFrame(),
    );
    _registerLobbyCallbacks(client);
    _registerFriendCallbacks(client);
    return client;
  }

  /// Stops the callback pump, shuts the Steam API down and releases the events
  /// stream.
  ///
  /// Workshop calls still pending (a download, an upload, a query) fail with
  /// [PlatformOperationException] instead of hanging, and [workshopEvents]
  /// completes.
  ///
  /// Calling [sw.SteamApi.shutdown] (`SteamAPI_Shutdown`) is what frees Steam's
  /// internal resources; skipping it makes Steam log teardown warnings such as
  /// "Trying to close low level socket support, but we still have sockets
  /// open!" when the process exits.
  @override
  Future<void> dispose() async {
    _pump?.cancel();
    _pump = null;
    _workshopService?.backend.dispose();
    _workshopService = null;
    // Leave explicitly so other members see the player go (and ownership
    // migrate) right away instead of after Steam notices the process is gone.
    final client = _client;
    if (client != null) {
      for (final id in _watched.keys) {
        client.steamMatchmaking.leaveLobby(id);
      }
    }
    _watched.clear();
    _lobbyCallbacks.clear();
    _friendCallbacks.clear();
    _friendSnapshots.clear();
    if (_client != null) {
      sw.SteamApi.shutdown();
      _client = null;
      _apiShutDown = true;
    }
    await _events.close();
  }

  // ─── Authentication ──────────────────────────────────────────────────────

  /// Whether the Steamworks SDK has been initialized by this provider.
  ///
  /// This reflects initialization through [signIn] or any other operation,
  /// not a query of the Steam client.
  @override
  Future<bool> isSignedIn() async => _client != null;

  /// Initializes the SDK, loads the player's stats and emits a
  /// [UserSignedInEvent].
  ///
  /// The returned profile's `id` is the 64-bit Steam ID as a string. Throws
  /// [SteamRestartRequiredException] when the game was not launched through
  /// Steam, [SignInFailedException] on other initialization failures, and
  /// [NetworkException] when Steam does not deliver the stats within 10
  /// seconds.
  @override
  Future<PlayerProfile?> signIn() async {
    final client = _ensureInit();
    final steamId = client.steamUser.getSteamId();
    // Warm up the player's stats/achievements so later reads are populated.
    final callId = client.steamUserStats.requestUserStats(steamId);
    await _awaitCall<sw.UserStatsReceived, void>(callId, (_) {});
    final profile = _currentProfile(client);
    _emit(UserSignedInEvent(player: profile, timestamp: DateTime.now()));
    return profile;
  }

  /// Always throws [PlatformOperationException]: Steam has no programmatic
  /// sign-out, because the user signs out in the Steam client.
  @override
  Future<void> signOut() async {
    // Steam has no programmatic sign-out; the user manages the Steam client.
    throw const PlatformOperationException(
      'Steam does not support programmatic sign-out.',
    );
  }

  /// Returns the Steam user's profile, or `null` before the SDK is
  /// initialized.
  ///
  /// Unlike most operations, this does not initialize the SDK.
  @override
  Future<PlayerProfile?> getCurrentPlayer() async {
    final client = _client;
    if (client == null) return null;
    return _currentProfile(client);
  }

  PlayerProfile _currentProfile(sw.SteamClient client) {
    final id = client.steamUser.getSteamId();
    return _buildProfile(client, id, self: true);
  }

  // ─── Achievements ──────────────────────────────────────────────────────────

  /// Returns the app's achievements with the player's unlock state.
  ///
  /// `title`, `description` and `isHidden` come from the achievement's Steamworks
  /// display attributes. Progress is not reported.
  @override
  Future<List<Achievement>> getAchievements() async {
    final stats = _ensureInit().steamUserStats;
    final count = stats.getNumAchievements();
    final result = <Achievement>[];
    for (var i = 0; i < count; i++) {
      final id = stats.getAchievementName(i).toDartString();
      result.add(_readAchievement(stats, id));
    }
    return result;
  }

  Achievement _readAchievement(Pointer<sw.ISteamUserStats> stats, String id) {
    return _withUtf8(id, (namePtr) {
      final pAchieved = calloc<Bool>();
      final pTime = calloc<UnsignedInt>();
      try {
        final ok = stats.getAchievementAndUnlockTime(namePtr, pAchieved, pTime);
        final unlocked = ok && pAchieved.value;
        final unlockedAt = unlocked && pTime.value > 0
            ? DateTime.fromMillisecondsSinceEpoch(
                pTime.value * 1000,
                isUtc: true,
              )
            : null;
        return Achievement(
          id: id,
          title: _displayAttr(stats, namePtr, 'name') ?? id,
          description: _displayAttr(stats, namePtr, 'desc'),
          isUnlocked: unlocked,
          unlockedAt: unlockedAt,
          isHidden: _displayAttr(stats, namePtr, 'hidden') == '1',
        );
      } finally {
        calloc.free(pAchieved);
        calloc.free(pTime);
      }
    });
  }

  String? _displayAttr(
    Pointer<sw.ISteamUserStats> stats,
    Pointer<Utf8> namePtr,
    String key,
  ) {
    return _withUtf8(key, (keyPtr) {
      final value = stats
          .getAchievementDisplayAttribute(namePtr, keyPtr)
          .toDartString();
      return value.isEmpty ? null : value;
    });
  }

  /// Unlocks the achievement and stores it to Steam, then emits an
  /// [AchievementUnlockedEvent].
  ///
  /// [achievementId] is mapped through `resolveAchievementId` and must be the
  /// API name from Steamworks. Throws [PlatformOperationException] when Steam
  /// rejects `SetAchievement` (an unknown, archived or not-owned achievement,
  /// or user stats that are not loaded yet) or when `StoreStats` fails.
  @override
  Future<void> unlockAchievement(String achievementId) async {
    final id = resolveAchievementId(achievementId);
    final stats = _ensureInit().steamUserStats;
    final set = _withUtf8(id, (namePtr) => stats.setAchievement(namePtr));
    if (!set) {
      // Steam rejects unknown, archived (Achievement Sets) or DLC-gated
      // achievements, and calls made before user stats are received.
      throw PlatformOperationException(
        'Steam rejected unlocking achievement "$id" (unknown, archived, '
        'not owned, or stats not ready).',
      );
    }
    if (!stats.storeStats()) {
      throw PlatformOperationException('Failed to store achievement "$id".');
    }
    _emit(
      AchievementUnlockedEvent(
        achievement: _readAchievement(stats, id),
        timestamp: DateTime.now(),
      ),
    );
  }

  /// Always throws [CapabilityNotSupportedException]: Steam has no step API
  /// for achievements.
  ///
  /// Drive the achievement's backing stat with [setStat] or [incrementStat]
  /// instead.
  @override
  Future<void> incrementAchievement(String achievementId, int steps) async {
    // Steam models incremental achievements with a backing stat, not a direct
    // step API. Drive progress through [setStat]/[incrementStat] on that stat
    // instead; `indicateAchievementProgress` only shows a toast.
    throw CapabilityNotSupportedException(GameCapability.achievements);
  }

  /// Does nothing: Steam reveals a hidden achievement when it is unlocked.
  @override
  Future<void> revealAchievement(String achievementId) async {
    // Steam reveals hidden achievements automatically on unlock; no-op.
  }

  // ─── Steam-specific helpers (not in the unified API) ───────────────────────
  //
  // Clearing achievements / resetting stats is invaluable when iterating
  // against the Spacewar (appId 480) test app, but it has no portable
  // equivalent across providers, so it lives on the concrete provider.

  /// Clears a single unlocked achievement with `ClearAchievement`.
  ///
  /// Steam-specific, not part of the unified interface; intended for
  /// re-testing. [achievementId] is mapped through `resolveAchievementId`.
  /// Throws [PlatformOperationException] when `StoreStats` fails.
  Future<void> clearAchievement(String achievementId) async {
    final id = resolveAchievementId(achievementId);
    final stats = _ensureInit().steamUserStats;
    _withUtf8(id, (namePtr) {
      stats.clearAchievement(namePtr);
      return null;
    });
    if (!stats.storeStats()) {
      throw PlatformOperationException(
        'Failed to clear achievement "$achievementId".',
      );
    }
  }

  /// Resets all stats with `ResetAllStats`, and the achievements too when
  /// [includeAchievements] is `true`.
  ///
  /// Steam-specific, not part of the unified interface. Throws
  /// [PlatformOperationException] when Steam reports failure.
  Future<void> resetAllStats({bool includeAchievements = false}) async {
    final stats = _ensureInit().steamUserStats;
    if (!stats.resetAllStats(includeAchievements)) {
      throw const PlatformOperationException('Failed to reset stats.');
    }
  }

  // ─── Stats ───────────────────────────────────────────────────────────────

  /// Returns the stat [key] as a 32-bit integer, or `null` when Steam does
  /// not know it as an integer stat.
  ///
  /// Float stats are not supported. [key] is mapped through `resolveStatId`
  /// and must resolve to the stat API name from Steamworks.
  @override
  Future<Stat?> getStat(String key) async =>
      _readStat(_ensureInit().steamUserStats, resolveStatId(key));

  /// Returns the integer stats declared in the `UnifiedStatTable` given to the
  /// facade, keyed by Steamworks API name.
  ///
  /// Steamworks cannot enumerate an app's stats, so only mapped stats are
  /// read; without a stat table the list is empty. Stats Steam does not know
  /// as integers are skipped.
  @override
  Future<List<Stat>> getStats() async {
    final stats = _ensureInit().steamUserStats;
    return [for (final id in mappedStatIds) ?_readStat(stats, id)];
  }

  Stat? _readStat(Pointer<sw.ISteamUserStats> stats, String id) =>
      _withUtf8(id, (keyPtr) {
        final pData = calloc<Int>();
        try {
          if (!stats.getStatInt32(keyPtr, pData)) return null;
          return Stat(key: id, value: pData.value);
        } finally {
          calloc.free(pData);
        }
      });

  /// Sets the integer stat [key] and stores it to Steam, then emits a
  /// [StatUpdatedEvent].
  ///
  /// Steam receives [value] truncated to an integer; the event carries the
  /// original [value]. [key] is mapped through `resolveStatId`; the event
  /// carries the resolved id. Throws [PlatformOperationException] when
  /// `StoreStats` fails.
  @override
  Future<void> setStat(String key, num value) async {
    final id = resolveStatId(key);
    final stats = _ensureInit().steamUserStats;
    _withUtf8(id, (keyPtr) {
      stats.setStatInt32(keyPtr, value.toInt());
      return null;
    });
    if (!stats.storeStats()) {
      throw PlatformOperationException('Failed to store stat "$id".');
    }
    _emit(
      StatUpdatedEvent(
        stat: Stat(key: id, value: value),
        timestamp: DateTime.now(),
      ),
    );
  }

  /// Reads the stat, treating a missing stat as zero, then stores the sum.
  ///
  /// The read-modify-write is not atomic.
  @override
  Future<void> incrementStat(String key, {num by = 1}) async {
    final current = await getStat(key);
    await setStat(key, (current?.value ?? 0) + by);
  }

  // ─── Leaderboards ──────────────────────────────────────────────────────────

  /// Uploads [score] to the leaderboard with the keep-best rule.
  ///
  /// [leaderboardId] is mapped through `resolveLeaderboardId` and must be the
  /// leaderboard name from Steamworks; a lower score than the player's best
  /// does not replace it. The emitted [ScoreSubmittedEvent] carries the
  /// resolved id. Throws [PlatformOperationException] when the leaderboard
  /// cannot be found or the upload fails.
  @override
  Future<void> submitScore({
    required String leaderboardId,
    required int score,
  }) async {
    final id = resolveLeaderboardId(leaderboardId);
    final stats = _ensureInit().steamUserStats;
    final handle = await _findLeaderboard(stats, id);
    final callId = stats.uploadLeaderboardScore(
      handle,
      sw.ELeaderboardUploadScoreMethod.keepBest,
      score,
      nullptr,
      0,
    );
    await _awaitCall<sw.LeaderboardScoreUploaded, void>(callId, (ptr) {
      if (ptr.ref.success == 0) {
        throw PlatformOperationException('Failed to upload score to "$id".');
      }
    });
    _emit(
      ScoreSubmittedEvent(
        leaderboardId: id,
        score: score,
        timestamp: DateTime.now(),
      ),
    );
  }

  /// Returns up to [maxResults] entries from the start of the leaderboard.
  ///
  /// [collection] selects the global or the friends board. [timeScope] is only
  /// echoed into the returned [Leaderboard]; Steam leaderboards are not
  /// time-scoped.
  @override
  Future<Leaderboard> getLeaderboard(
    String leaderboardId, {
    LeaderboardTimeScope timeScope = LeaderboardTimeScope.allTime,
    LeaderboardCollection collection = LeaderboardCollection.global,
    int maxResults = 25,
  }) async {
    final client = _ensureInit();
    final stats = client.steamUserStats;
    final handle = await _findLeaderboard(
      stats,
      resolveLeaderboardId(leaderboardId),
    );
    final request = collection == LeaderboardCollection.friends
        ? sw.ELeaderboardDataRequest.friends
        : sw.ELeaderboardDataRequest.global;
    final callId = stats.downloadLeaderboardEntries(
      handle,
      request,
      1,
      maxResults,
    );
    final entries =
        await _awaitCall<
          sw.LeaderboardScoresDownloaded,
          List<LeaderboardEntry>
        >(callId, (ptr) {
          final downloaded = ptr.ref;
          return _readEntries(
            client,
            downloaded.steamLeaderboardEntries,
            downloaded.entryCount,
          );
        });
    return Leaderboard(
      id: leaderboardId,
      timeScope: timeScope,
      collection: collection,
      entries: entries,
    );
  }

  /// Returns the signed-in player's entry with its global rank, or `null` when
  /// the player has no score on the leaderboard.
  ///
  /// Downloads the one-entry window around the user, so it works at any rank.
  /// [timeScope] is ignored: Steam leaderboards are not time-scoped.
  @override
  Future<LeaderboardEntry?> getPlayerScore(
    String leaderboardId, {
    LeaderboardTimeScope timeScope = LeaderboardTimeScope.allTime,
  }) async {
    final client = _ensureInit();
    final stats = client.steamUserStats;
    final handle = await _findLeaderboard(
      stats,
      resolveLeaderboardId(leaderboardId),
    );
    final callId = stats.downloadLeaderboardEntries(
      handle,
      sw.ELeaderboardDataRequest.globalAroundUser,
      0,
      0,
    );
    final entries =
        await _awaitCall<
          sw.LeaderboardScoresDownloaded,
          List<LeaderboardEntry>
        >(callId, (ptr) {
          final downloaded = ptr.ref;
          return _readEntries(
            client,
            downloaded.steamLeaderboardEntries,
            downloaded.entryCount,
          );
        });
    return entries.isEmpty ? null : entries.first;
  }

  List<LeaderboardEntry> _readEntries(
    sw.SteamClient client,
    int entriesHandle,
    int count,
  ) {
    final stats = client.steamUserStats;
    final pEntry = calloc<sw.LeaderboardEntry>();
    try {
      final result = <LeaderboardEntry>[];
      for (var i = 0; i < count; i++) {
        if (!stats.getDownloadedLeaderboardEntry(
          entriesHandle,
          i,
          pEntry,
          nullptr,
          0,
        )) {
          continue;
        }
        final e = pEntry.ref;
        result.add(
          LeaderboardEntry(
            rank: e.globalRank,
            score: e.score,
            player: _profileForId(client, e.steamIdUser),
          ),
        );
      }
      return result;
    } finally {
      calloc.free(pEntry);
    }
  }

  Future<int> _findLeaderboard(Pointer<sw.ISteamUserStats> stats, String name) {
    final callId = _withUtf8(name, stats.findLeaderboard);
    return _awaitCall<sw.LeaderboardFindResult, int>(callId, (ptr) {
      final found = ptr.ref;
      if (found.leaderboardFound == 0) {
        throw PlatformOperationException('Leaderboard "$name" not found.');
      }
      return found.steamLeaderboard;
    });
  }

  // ─── Cloud save (ISteamRemoteStorage) ───────────────────────────────────────

  /// Writes [data] to the Steam Cloud file named [slot] with `FileWrite`.
  ///
  /// Throws [PlatformOperationException] when Steam rejects the write, for
  /// example when Steam Cloud is disabled for the app or the user.
  @override
  Future<void> saveData(String slot, Uint8List data) async {
    final storage = _ensureInit().steamRemoteStorage;
    _withUtf8(slot, (slotPtr) {
      final buffer = calloc<Uint8>(data.length);
      try {
        buffer.asTypedList(data.length).setAll(0, data);
        if (!storage.fileWrite(slotPtr, buffer.cast<Void>(), data.length)) {
          throw PlatformOperationException('Failed to write save "$slot".');
        }
      } finally {
        calloc.free(buffer);
      }
      return null;
    });
  }

  /// Reads the Steam Cloud file named [slot], or returns `null` when it does
  /// not exist.
  ///
  /// The returned metadata carries only the slot and the size.
  @override
  Future<CloudSave?> loadData(String slot) async {
    final storage = _ensureInit().steamRemoteStorage;
    return _withUtf8(slot, (slotPtr) {
      if (!storage.fileExists(slotPtr)) return null;
      final size = storage.getFileSize(slotPtr);
      final buffer = calloc<Uint8>(size);
      try {
        final read = storage.fileRead(slotPtr, buffer.cast<Void>(), size);
        final bytes = Uint8List.fromList(buffer.asTypedList(read));
        return CloudSave.fromBytes(
          metadata: CloudSaveMetadata(slot: slot, sizeBytes: read),
          bytes: bytes,
        );
      } finally {
        calloc.free(buffer);
      }
    });
  }

  /// Lists every Steam Cloud file of the app, with its name and size.
  @override
  Future<List<CloudSaveMetadata>> listSaves() async {
    final storage = _ensureInit().steamRemoteStorage;
    final count = storage.getFileCount();
    final result = <CloudSaveMetadata>[];
    final pSize = calloc<Int>();
    try {
      for (var i = 0; i < count; i++) {
        final name = storage.getFileNameAndSize(i, pSize).toDartString();
        result.add(CloudSaveMetadata(slot: name, sizeBytes: pSize.value));
      }
    } finally {
      calloc.free(pSize);
    }
    return result;
  }

  /// Deletes the Steam Cloud file named [slot] with `FileDelete`.
  ///
  /// Throws [PlatformOperationException] when Steam rejects the delete, for
  /// example when the file does not exist.
  @override
  Future<void> deleteSave(String slot) async {
    final storage = _ensureInit().steamRemoteStorage;
    _withUtf8(slot, (slotPtr) {
      if (!storage.fileDelete(slotPtr)) {
        throw PlatformOperationException('Failed to delete save "$slot".');
      }
      return null;
    });
  }

  // ─── Rich presence ───────────────────────────────────────────────────────

  /// Sets the Steam rich presence `status` key to `presence.state`, then
  /// emits a [PresenceChangedEvent].
  ///
  /// Only the state is sent; details, party size and the start time have no
  /// mapping here.
  @override
  Future<void> setPresence(RichPresence presence) async {
    final friends = _ensureInit().steamFriends;
    _withUtf8('status', (keyPtr) {
      _withUtf8(presence.state, (valuePtr) {
        friends.setRichPresence(keyPtr, valuePtr);
        return null;
      });
      return null;
    });
    _emit(PresenceChangedEvent(presence: presence, timestamp: DateTime.now()));
  }

  /// Clears all rich presence keys of the user, then emits a
  /// [PresenceChangedEvent].
  @override
  Future<void> clearPresence() async {
    _ensureInit().steamFriends.clearRichPresence();
    _emit(PresenceChangedEvent(timestamp: DateTime.now()));
  }

  // ─── Friends ─────────────────────────────────────────────────────────────

  /// Returns the player's regular Steam friends (`k_EFriendFlagImmediate`).
  ///
  /// Each profile's `id` is the friend's Steam ID as a string.
  @override
  Future<List<PlayerProfile>> getFriends() async {
    final client = _ensureInit();
    final friends = client.steamFriends;
    final count = friends.getFriendCount(_friendFlagImmediate);
    final ids = [
      for (var i = 0; i < count; i++)
        friends.getFriendByIndex(i, _friendFlagImmediate),
    ];
    await _awaitAvatars(client, ids);
    final profiles = [
      for (final id in ids) _buildProfile(client, id, isFriend: true),
    ];
    for (var i = 0; i < ids.length; i++) {
      _friendSnapshots[ids[i]] = profiles[i];
    }
    return profiles;
  }

  // ─── Friend presence stream ────────────────────────────────────────────────

  /// Persona changes worth reporting: name, status, online/offline, game,
  /// avatar, nickname, level and rich presence.
  static const int _friendChangeMask =
      1 | 2 | 4 | 8 | 16 | 64 | 4096 | 8192 | 16384;
  static const int _changeComeOnline = 4;
  static const int _changeGamePlayed = 16;
  static const int _changeAvatar = 64;

  /// Last profile emitted or returned for each friend, by Steam id. Used to
  /// skip events that change nothing visible and to reuse the avatar PNG.
  final Map<int, PlayerProfile> _friendSnapshots = {};
  final List<sw.Callback<dynamic>> _friendCallbacks = [];

  void _registerFriendCallbacks(sw.SteamClient client) {
    if (_friendCallbacks.isNotEmpty) return;
    _friendCallbacks.addAll([
      client.registerCallback<sw.PersonaStateChange>(
        cb: (ptr) {
          final flags = ptr.ref.changeFlags;
          if (flags & _friendChangeMask == 0) return;
          _onFriendChanged(client, ptr.ref.steamId, flags);
        },
      ),
      client.registerCallback<sw.FriendRichPresenceUpdate>(
        cb: (ptr) => _onFriendChanged(client, ptr.ref.steamIdFriend, 0),
      ),
    ]);
  }

  void _onFriendChanged(sw.SteamClient client, int steamId, int flags) {
    if (!_events.hasListener) return;
    final friends = client.steamFriends;
    if (steamId == client.steamUser.getSteamId() ||
        friends.getFriendRelationship(steamId) !=
            sw.EFriendRelationship.friend) {
      return;
    }
    // A friend that just came online or started a game publishes rich
    // presence a moment later; ask for it so a second update follows.
    if (flags & (_changeComeOnline | _changeGamePlayed) != 0) {
      friends.requestFriendRichPresence(steamId);
    }
    final previous = _friendSnapshots[steamId];
    final profile = _buildProfile(
      client,
      steamId,
      isFriend: true,
      // Encoding the PNG is the expensive part: only redo it when Steam says
      // the avatar changed or we never had one.
      reuseAvatarOf: flags & _changeAvatar != 0 ? null : previous,
    );
    if (profile == previous) return;
    _friendSnapshots[steamId] = profile;
    _emit(
      FriendPresenceChangedEvent(player: profile, timestamp: DateTime.now()),
    );
  }

  /// Steam hands out avatar handles lazily: `-1` means "still loading".
  static const int _avatarLoading = -1;

  /// Asks Steam for the friends' rich presence and the avatars that are not
  /// loaded yet, then polls (up to five seconds) until Steam has them.
  ///
  /// Both arrive asynchronously through the callback pump, so the first read
  /// right after sign-in would otherwise come back empty.
  Future<void> _awaitAvatars(sw.SteamClient client, List<int> ids) async {
    final friends = client.steamFriends;
    final pending = {
      for (final id in ids)
        if (friends.getLargeFriendAvatar(id) == _avatarLoading) id,
    };
    for (final id in ids) {
      if (friends.getFriendPersonaState(id) != sw.EPersonaState.offline) {
        friends.requestFriendRichPresence(id);
      }
    }
    for (final id in pending) {
      friends.requestUserInformation(id, false);
    }
    // Let the rich presence responses land even if every avatar is cached.
    await Future<void>.delayed(const Duration(milliseconds: 600));
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (pending.isNotEmpty && DateTime.now().isBefore(deadline)) {
      pending.removeWhere(
        (id) => friends.getLargeFriendAvatar(id) != _avatarLoading,
      );
      if (pending.isEmpty) break;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  // ─── User names (Steam-specific, NOT part of the unified interface) ─────────

  /// Returns the display names of [steamIds] (64-bit Steam IDs), including
  /// users who are not friends, such as [WorkshopItem.ownerSteamId].
  ///
  /// Names Steam already knows come back at once; the rest are requested and
  /// awaited up to [timeout]. Users still unknown by then are left out of the
  /// map. Steam-specific: not part of the unified interface, reach it with
  /// `GameServices.provider<SteamProvider>()`.
  Future<Map<int, String>> getUserNames(
    Iterable<int> steamIds, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final client = _ensureInit();
    final friends = client.steamFriends;
    return resolveUserNames(
      steamIds,
      read: (id) => friends.getFriendPersonaName(id).toDartString(),
      request: (id) => friends.requestUserInformation(id, true),
      // The SDK must not be touched after dispose().
      isCancelled: () => !identical(_client, client),
      timeout: timeout,
    );
  }

  // ─── Game names (Steam-specific, NOT part of the unified interface) ─────────

  final Map<int, Future<String?>> _gameNames = {};

  /// Returns the store name of the Steam app [appId] (for example the
  /// `extra['gameId']` of a friend's profile), or `null` when it cannot be
  /// resolved.
  ///
  /// Steamworks only exposes app ids, so this asks the public Store API
  /// (`store.steampowered.com/api/appdetails`, no key needed) over HTTPS.
  /// Results are cached per provider; a network failure is not cached, so a
  /// later call retries. Steam-specific: not part of the unified interface,
  /// reach it with `GameServices.provider<SteamProvider>()`.
  Future<String?> getGameName(int appId) {
    final cached = _gameNames[appId];
    if (cached != null) return cached;
    final lookup = _fetchGameName(appId);
    _gameNames[appId] = lookup;
    lookup.then((name) {
      if (name == null) _gameNames.remove(appId);
    });
    return lookup;
  }

  Future<String?> _fetchGameName(int appId) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await http.getUrl(
        Uri.https('store.steampowered.com', '/api/appdetails', {
          'appids': '$appId',
          'filters': 'basic',
        }),
      );
      final response = await request.close().timeout(
        const Duration(seconds: 8),
      );
      if (response.statusCode != 200) return null;
      final body = jsonDecode(await response.transform(utf8.decoder).join());
      final entry = (body as Map<String, dynamic>)['$appId'];
      if (entry is Map<String, dynamic> && entry['success'] == true) {
        return (entry['data'] as Map<String, dynamic>)['name'] as String?;
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      http.close();
    }
  }

  /// Cheap profile (name and online state only) for bulk lookups such as
  /// leaderboard entries and lobby members; [_buildProfile] is the full one.
  PlayerProfile _profileForId(
    sw.SteamClient client,
    int steamId, {
    bool? isFriend,
  }) {
    final friends = client.steamFriends;
    final name = friends.getFriendPersonaName(steamId).toDartString();
    final online =
        friends.getFriendPersonaState(steamId) != sw.EPersonaState.offline;
    return PlayerProfile(
      id: steamId.toString(),
      displayName: name.isEmpty ? steamId.toString() : name,
      isOnline: online,
      isFriend: isFriend,
    );
  }

  /// Builds a profile from everything the Steamworks friends API exposes.
  ///
  /// [PlayerProfile.avatarBytes] is the 184x184 avatar as PNG, or `null` when
  /// the user has none or Steam has not loaded it yet. [PlayerProfile.title]
  /// is `Level N`. [PlayerProfile.extra] carries `steamId`, `personaState`
  /// (an [sw.EPersonaState] name), `steamLevel`, `nickname`, `gameId` (the
  /// app id being played), `lobbyId`, and `richPresence` (the raw key/value
  /// map behind [PlayerProfile.presence]);
  /// keys are omitted when Steam has no value.
  ///
  /// Rich presence is scoped to the calling app: Steam only delivers a
  /// friend's rich presence while they play the same app id as this process
  /// (`FriendRichPresenceUpdate` reports our own app id). A friend in another
  /// game therefore has `presence == null`, but `gameId` still says which game.
  PlayerProfile _buildProfile(
    sw.SteamClient client,
    int steamId, {
    bool? isFriend,
    bool self = false,
    PlayerProfile? reuseAvatarOf,
  }) {
    final friends = client.steamFriends;
    final name = self
        ? friends.getPersonaName().toDartString()
        : friends.getFriendPersonaName(steamId).toDartString();
    final state = self
        ? friends.getPersonaState()
        : friends.getFriendPersonaState(steamId);
    final level = friends.getFriendSteamLevel(steamId);
    final nickname = friends.getPlayerNickname(steamId);
    final nick = nickname == nullptr ? '' : nickname.toDartString();
    final richPresence = _richPresenceOf(friends, steamId);
    final game = _gamePlayedBy(friends, steamId);
    return PlayerProfile(
      id: steamId.toString(),
      displayName: name.isEmpty ? steamId.toString() : name,
      avatarBytes: reuseAvatarOf?.avatarBytes ?? _avatarPng(client, steamId),
      providerId: providerId,
      isOnline: self ? true : state != sw.EPersonaState.offline,
      presence: _presenceFrom(richPresence),
      title: level > 0 ? 'Level $level' : null,
      isFriend: isFriend,
      extra: {
        'steamId': steamId,
        'personaState': state.name,
        if (level > 0) 'steamLevel': level,
        if (nick.isNotEmpty) 'nickname': nick,
        ...?game,
        if (richPresence.isNotEmpty) 'richPresence': richPresence,
      },
    );
  }

  /// Maps Steam's rich presence keys to the unified [RichPresence].
  ///
  /// `state` is `status` (what [setPresence] writes) or else the localized
  /// `steam_display` line; `joinToken` is `connect`; the party comes from
  /// `steam_player_group` / `steam_player_group_size`. Returns `null` when
  /// there is no display line. The raw keys stay in `extra['richPresence']`.
  RichPresence? _presenceFrom(Map<String, String> rp) {
    final state = rp['status'] ?? rp['steam_display'];
    if (state == null || state.isEmpty) return null;
    return RichPresence(
      state: state,
      details: rp['details'],
      partyId: rp['steam_player_group'],
      partySize: int.tryParse(rp['steam_player_group_size'] ?? ''),
      joinToken: rp['connect'],
    );
  }

  Uint8List? _avatarPng(sw.SteamClient client, int steamId) {
    final handle = client.steamFriends.getLargeFriendAvatar(steamId);
    if (handle <= 0) return null;
    final utils = client.steamUtils;
    final pWidth = calloc<UnsignedInt>();
    final pHeight = calloc<UnsignedInt>();
    try {
      if (!utils.getImageSize(handle, pWidth, pHeight)) return null;
      final width = pWidth.value;
      final height = pHeight.value;
      final size = width * height * 4;
      if (size == 0) return null;
      final buffer = calloc<UnsignedChar>(size);
      try {
        if (!utils.getImageRGBA(handle, buffer, size)) return null;
        return encodeRgbaPng(
          Uint8List.fromList(buffer.cast<Uint8>().asTypedList(size)),
          width,
          height,
        );
      } finally {
        calloc.free(buffer);
      }
    } finally {
      calloc.free(pWidth);
      calloc.free(pHeight);
    }
  }

  Map<String, String> _richPresenceOf(
    Pointer<sw.ISteamFriends> friends,
    int id,
  ) {
    final result = <String, String>{};
    final count = friends.getFriendRichPresenceKeyCount(id);
    for (var i = 0; i < count; i++) {
      final key = friends.getFriendRichPresenceKeyByIndex(id, i).toDartString();
      if (key.isEmpty) continue;
      final value = _withUtf8(
        key,
        (keyPtr) => friends.getFriendRichPresence(id, keyPtr).toDartString(),
      );
      result[key] = value;
    }
    return result;
  }

  /// `gameId` / `lobbyId` entries when the user is in a game, else `null`.
  Map<String, Object>? _gamePlayedBy(
    Pointer<sw.ISteamFriends> friends,
    int id,
  ) {
    final info = calloc<sw.FriendGameInfo>();
    try {
      if (!friends.getFriendGamePlayed(id, info)) return null;
      return {
        // CGameID keeps the app id in its low 24 bits.
        'gameId': info.ref.gameId & 0xFFFFFF,
        if (info.ref.steamIdLobby != 0)
          'lobbyId': info.ref.steamIdLobby.toString(),
      };
    } finally {
      calloc.free(info);
    }
  }

  // ─── Lobbies (ISteamMatchmaking) ───────────────────────────────────────────
  //
  // Mapping and limits:
  //  * `Lobby.joinToken` and `Lobby.id` are the lobby's 64-bit Steam id as a
  //    decimal string. Members and owner are Steam ids as strings, like
  //    [PlayerProfile.id].
  //  * Steam cannot read a lobby's type back and cannot list a member's data
  //    keys, so the provider stores two reserved entries: `ugs_vis` in lobby
  //    data (visibility) and `ugs_md` in each member's data (a JSON map of all
  //    that member's data). Both are hidden from `Lobby.data` and
  //    `LobbyMember.data`; `lobbyKindDataKey` holds the lobby kind.
  //  * `findLobbies` returns Steam's public lobbies worldwide; friends-only and
  //    private lobbies are not searchable on Steam.
  //  * Steam has no owner-changed callback; the provider compares the owner
  //    after every member or data update.
  //  * Only lobbies this provider created or joined emit events.

  static const String _visibilityKey = 'ugs_vis';
  static const String _memberDataKey = 'ugs_md';

  /// Latest snapshot of every lobby this provider is in, by Steam lobby id.
  final Map<int, Lobby> _watched = {};
  final List<sw.Callback<dynamic>> _lobbyCallbacks = [];

  void _registerLobbyCallbacks(sw.SteamClient client) {
    if (_lobbyCallbacks.isNotEmpty) return;
    _lobbyCallbacks.addAll([
      client.registerCallback<sw.LobbyChatUpdate>(
        cb: (ptr) => _onLobbyChatUpdate(
          client,
          ptr.ref.steamIdLobby,
          ptr.ref.steamIdUserChanged,
          ptr.ref.chatMemberStateChange,
        ),
      ),
      client.registerCallback<sw.LobbyDataUpdate>(
        cb: (ptr) => _onLobbyDataUpdate(client, ptr.ref.steamIdLobby),
      ),
      client.registerCallback<sw.LobbyInvite>(
        cb: (ptr) => _emit(
          InvitationReceivedEvent(
            senderId: ptr.ref.steamIdUser.toString(),
            joinToken: ptr.ref.steamIdLobby.toString(),
            providerId: providerId,
            timestamp: DateTime.now(),
          ),
        ),
      ),
      client.registerCallback<sw.GameLobbyJoinRequested>(
        cb: (ptr) => _emit(
          JoinRequestedEvent(
            joinToken: ptr.ref.steamIdLobby.toString(),
            providerId: providerId,
            timestamp: DateTime.now(),
          ),
        ),
      ),
    ]);
  }

  static sw.ELobbyType _lobbyType(LobbyVisibility v) => switch (v) {
    LobbyVisibility.private => sw.ELobbyType.private,
    LobbyVisibility.friendsOnly => sw.ELobbyType.friendsOnly,
    LobbyVisibility.public => sw.ELobbyType.public,
  };

  int _parseLobbyId(String token) =>
      int.tryParse(token) ??
      (throw ArgumentError.value(token, 'joinToken', 'not a Steam lobby id'));

  void _setLobbyData(sw.SteamClient client, int lobby, String key, String? v) {
    final ok = v == null
        ? _withUtf8(
            key,
            (k) => client.steamMatchmaking.deleteLobbyData(lobby, k),
          )
        : _withUtf8(
            key,
            (k) => _withUtf8(
              v,
              (val) => client.steamMatchmaking.setLobbyData(lobby, k, val),
            ),
          );
    if (!ok) {
      throw PlatformOperationException(
        'Steam refused lobby data "$key" (only the owner can set it; keys '
        'are limited to 255 bytes and values to 8192).',
      );
    }
  }

  Map<String, String> _memberDataOf(
    sw.SteamClient client,
    int lobby,
    int user,
  ) {
    final raw = _withUtf8(
      _memberDataKey,
      (k) => client.steamMatchmaking
          .getLobbyMemberData(lobby, user, k)
          .toDartString(),
    );
    if (raw.isEmpty) return const {};
    try {
      return (jsonDecode(raw) as Map).map((k, v) => MapEntry('$k', '$v'));
    } on FormatException {
      return const {};
    }
  }

  /// Applies [changes] (a `null` value removes the key) to the signed-in
  /// player's member data in [lobby].
  void _writeMemberData(
    sw.SteamClient client,
    int lobby,
    Map<String, String?> changes,
  ) {
    final me = client.steamUser.getSteamId();
    final merged = {..._memberDataOf(client, lobby, me)};
    changes.forEach((k, v) => v == null ? merged.remove(k) : merged[k] = v);
    _withUtf8(
      _memberDataKey,
      (k) => _withUtf8(
        jsonEncode(merged),
        (v) => client.steamMatchmaking.setLobbyMemberData(lobby, k, v),
      ),
    );
  }

  /// Reads the lobby [id] as this client currently sees it. With [summary]
  /// (search results) members are not listed.
  Lobby _lobbySnapshot(sw.SteamClient client, int id, {bool summary = false}) {
    final mm = client.steamMatchmaking;
    final data = <String, String>{};
    final keyBuf = calloc<Uint8>(256).cast<Utf8>();
    final valueBuf = calloc<Uint8>(8192).cast<Utf8>();
    try {
      for (var i = 0; i < mm.getLobbyDataCount(id); i++) {
        if (mm.getLobbyDataByIndex(id, i, keyBuf, 256, valueBuf, 8192)) {
          data[keyBuf.toDartString()] = valueBuf.toDartString();
        }
      }
    } finally {
      calloc.free(keyBuf);
      calloc.free(valueBuf);
    }
    final visibilityName = data.remove(_visibilityKey);
    final kindName = data.remove(lobbyKindDataKey);
    final count = mm.getNumLobbyMembers(id);
    return Lobby(
      id: id.toString(),
      providerId: providerId,
      joinToken: id.toString(),
      ownerId: mm.getLobbyOwner(id).toString(),
      members: summary
          ? const []
          : [
              for (var i = 0; i < count; i++)
                () {
                  final user = mm.getLobbyMemberByIndex(id, i);
                  return LobbyMember(
                    player: _profileForId(client, user),
                    data: _memberDataOf(client, id, user),
                  );
                }(),
            ],
      memberCount: summary ? count : null,
      maxMembers: mm.getLobbyMemberLimit(id),
      visibility:
          LobbyVisibility.values.asNameMap()[visibilityName] ??
          (summary ? LobbyVisibility.public : LobbyVisibility.friendsOnly),
      kind: LobbyKind.values.asNameMap()[kindName] ?? LobbyKind.lobby,
      data: data,
    );
  }

  /// Reads a `LobbyCreated_t` by hand.
  ///
  /// The generated struct is `@Packed(8)` (the Windows layout), but Steam packs
  /// callback structs to 4 bytes on Linux and macOS, which moves the 64-bit lobby
  /// id from offset 8 to offset 4. Reading the generated field there returns
  /// garbage, so read the bytes at the right offset for the platform.
  ({int result, int lobbyId}) _readLobbyCreated(Pointer<sw.LobbyCreated> ptr) {
    final idOffset = Platform.isWindows ? 8 : 4;
    final bytes = ptr.cast<Uint8>().asTypedList(idOffset + 8);
    final view = ByteData.sublistView(bytes);
    return (
      result: view.getInt32(0, Endian.little),
      lobbyId: view.getUint64(idOffset, Endian.little),
    );
  }

  Lobby _watch(sw.SteamClient client, int id) {
    final lobby = _lobbySnapshot(client, id);
    _watched[id] = lobby;
    return lobby;
  }

  @override
  Future<Lobby> createLobby({
    int maxMembers = 4,
    LobbyVisibility visibility = LobbyVisibility.friendsOnly,
    LobbyKind kind = LobbyKind.lobby,
    Map<String, String> data = const {},
    Map<String, String> memberData = const {},
  }) async {
    final client = _ensureInit();
    final callId = client.steamMatchmaking.createLobby(
      _lobbyType(visibility),
      maxMembers,
    );
    final id = await _awaitCall<sw.LobbyCreated, int>(callId, (ptr) {
      final created = _readLobbyCreated(ptr);
      if (created.result != sw.EResult.eResultOK.value) {
        throw PlatformOperationException(
          'Steam could not create the lobby: EResult ${created.result}.',
        );
      }
      return created.lobbyId;
    });
    _setLobbyData(client, id, _visibilityKey, visibility.name);
    if (kind != LobbyKind.lobby) {
      _setLobbyData(client, id, lobbyKindDataKey, kind.name);
    }
    data.forEach((k, v) => _setLobbyData(client, id, k, v));
    if (memberData.isNotEmpty) _writeMemberData(client, id, memberData);
    return _watch(client, id);
  }

  @override
  Future<Lobby> joinLobby(
    String joinToken, {
    Map<String, String> memberData = const {},
  }) async {
    final client = _ensureInit();
    final id = _parseLobbyId(joinToken);
    await _awaitCall<sw.LobbyEnter, void>(
      client.steamMatchmaking.joinLobby(id),
      (ptr) {
        final response = ptr.ref.eChatRoomEnterResponse;
        if (response != 1 /* k_EChatRoomEnterResponseSuccess */ ) {
          throw PlatformOperationException(switch (response) {
            2 => 'The lobby does not exist.',
            3 => 'Not allowed to join this lobby.',
            4 => 'The lobby is full.',
            6 || 9 => 'Banned from this lobby.',
            _ => 'Steam could not join the lobby (response $response).',
          }, code: '$response');
        }
      },
    );
    if (memberData.isNotEmpty) _writeMemberData(client, id, memberData);
    return _watch(client, id);
  }

  @override
  Future<void> leaveLobby(String lobbyId) async {
    final client = _ensureInit();
    final id = _parseLobbyId(lobbyId);
    _watched.remove(id);
    client.steamMatchmaking.leaveLobby(id);
  }

  @override
  Future<Lobby?> getLobby(String lobbyId) async {
    final client = _ensureInit();
    final id = _parseLobbyId(lobbyId);
    // Steam only knows lobbies this client is in or just searched; an unknown
    // lobby has no owner.
    if (client.steamMatchmaking.getLobbyOwner(id) == 0) return null;
    return _lobbySnapshot(client, id);
  }

  @override
  Future<List<Lobby>> findLobbies({
    List<LobbyFilter> filters = const [],
    int maxResults = 25,
  }) async {
    final client = _ensureInit();
    final mm = client.steamMatchmaking;
    for (final f in filters) {
      switch (f.op) {
        case LobbyFilterOp.equals || LobbyFilterOp.notEquals:
          _withUtf8(
            f.key,
            (k) => _withUtf8(
              f.value,
              (v) => mm.addRequestLobbyListStringFilter(
                k,
                v,
                f.op == LobbyFilterOp.equals
                    ? sw.ELobbyComparison.equal
                    : sw.ELobbyComparison.notEqual,
              ),
            ),
          );
        case LobbyFilterOp.lessThan || LobbyFilterOp.greaterThan:
          final n =
              int.tryParse(f.value) ??
              (throw ArgumentError.value(
                f.value,
                f.key,
                'numeric comparison needs an integer',
              ));
          _withUtf8(
            f.key,
            (k) => mm.addRequestLobbyListNumericalFilter(
              k,
              n,
              f.op == LobbyFilterOp.lessThan
                  ? sw.ELobbyComparison.lessThan
                  : sw.ELobbyComparison.greaterThan,
            ),
          );
      }
    }
    mm.addRequestLobbyListDistanceFilter(sw.ELobbyDistanceFilter.worldwide);
    mm.addRequestLobbyListResultCountFilter(maxResults);
    final matching = await _awaitCall<sw.LobbyMatchList, int>(
      mm.requestLobbyList(),
      (ptr) => ptr.ref.lobbiesMatching,
    );
    return [
      for (var i = 0; i < matching; i++)
        _lobbySnapshot(client, mm.getLobbyByIndex(i), summary: true),
    ];
  }

  @override
  Future<Lobby> updateLobby(
    String lobbyId, {
    Map<String, String?>? data,
    LobbyVisibility? visibility,
    int? maxMembers,
  }) async {
    final client = _ensureInit();
    final id = _parseLobbyId(lobbyId);
    final mm = client.steamMatchmaking;
    if (mm.getLobbyOwner(id) != client.steamUser.getSteamId()) {
      throw const PlatformOperationException(
        'Only the lobby owner can update it.',
      );
    }
    data?.forEach((k, v) => _setLobbyData(client, id, k, v));
    if (visibility != null) {
      if (!mm.setLobbyType(id, _lobbyType(visibility))) {
        throw const PlatformOperationException('Steam refused the lobby type.');
      }
      _setLobbyData(client, id, _visibilityKey, visibility.name);
    }
    if (maxMembers != null && !mm.setLobbyMemberLimit(id, maxMembers)) {
      throw const PlatformOperationException(
        'Steam refused the member limit (it cannot be below the member count).',
      );
    }
    return _watch(client, id);
  }

  @override
  Future<Lobby> setMemberData(String lobbyId, Map<String, String?> data) async {
    final client = _ensureInit();
    final id = _parseLobbyId(lobbyId);
    _writeMemberData(client, id, data);
    return _watch(client, id);
  }

  @override
  Future<void> sendInvitation(String lobbyId, String userId) async {
    final client = _ensureInit();
    final invitee = int.tryParse(userId);
    if (invitee == null ||
        !client.steamMatchmaking.inviteUserToLobby(
          _parseLobbyId(lobbyId),
          invitee,
        )) {
      throw PlatformOperationException('Steam could not invite "$userId".');
    }
  }

  void _onLobbyChatUpdate(
    sw.SteamClient client,
    int lobbyId,
    int userChanged,
    int stateChange,
  ) {
    final old = _watched[lobbyId];
    if (old == null) return;
    final current = _watch(client, lobbyId);
    final now = DateTime.now();
    final user = userChanged.toString();
    if (stateChange & sw.EChatMemberStateChange.entered.value != 0) {
      final member = current.members.where((m) => m.player.id == user);
      if (member.isNotEmpty) {
        _emit(
          LobbyMemberJoinedEvent(
            lobby: current,
            member: member.first,
            timestamp: now,
          ),
        );
      }
    } else {
      final member = old.members.where((m) => m.player.id == user);
      _emit(
        LobbyMemberLeftEvent(
          lobby: current,
          member: member.isNotEmpty
              ? member.first
              : LobbyMember(player: _profileForId(client, userChanged)),
          timestamp: now,
        ),
      );
    }
    _emitOwnerChange(old, current, now);
  }

  void _onLobbyDataUpdate(sw.SteamClient client, int lobbyId) {
    final old = _watched[lobbyId];
    if (old == null) return;
    final current = _watch(client, lobbyId);
    if (current == old) return;
    final now = DateTime.now();
    _emitOwnerChange(old, current, now);
    if (current.data.toString() != old.data.toString() ||
        current.visibility != old.visibility ||
        current.maxMembers != old.maxMembers ||
        current.members.map((m) => m.data.toString()).join('|') !=
            old.members.map((m) => m.data.toString()).join('|')) {
      _emit(LobbyDataChangedEvent(lobby: current, timestamp: now));
    }
  }

  void _emitOwnerChange(Lobby old, Lobby current, DateTime now) {
    if (old.ownerId != current.ownerId) {
      _emit(
        LobbyOwnerChangedEvent(
          lobby: current,
          previousOwnerId: old.ownerId,
          timestamp: now,
        ),
      );
    }
  }

  // ─── Steam-specific extras (NOT part of the unified interface) ─────────────
  //
  // These members exist only on [SteamProvider] and are absent from
  // [UnifiedGameServicesPlatform]. Reach them via
  // `GameServices.provider<SteamProvider>()`.

  /// Returns the signed-in user's 64-bit Steam ID.
  ///
  /// This is the raw [int] form of the `PlayerProfile.id` returned by [signIn]
  /// and [getCurrentPlayer]. Steam-specific, not part of the unified interface.
  ///
  /// The ID is reported by the client, so it can be spoofed before it reaches a
  /// server. To link an account with server-side trust, use
  /// [getWebApiAuthTicket] and verify the ticket on the backend.
  int getSteamId64() => _ensureInit().steamUser.getSteamId();

  /// Requests a Steam Web API auth ticket for server-side account linking.
  ///
  /// Steam-specific, not part of the unified interface. Completes when Steam
  /// delivers the ticket. Send [SteamAuthTicket.hex] to the backend, which
  /// calls `ISteamUserAuth/AuthenticateUserTicket` to obtain the verified
  /// steamID64; see [SteamAuthTicket] for the flow.
  ///
  /// [identity] is the optional remote-service identity string that Steam
  /// embeds in the ticket. Pass the value the backend expects, or omit it.
  /// Throws [PlatformOperationException] when Steam refuses the request, the
  /// request fails, or no ticket arrives within 10 seconds.
  Future<SteamAuthTicket> getWebApiAuthTicket({String? identity}) {
    final client = _ensureInit();
    final completer = Completer<SteamAuthTicket>();

    int request(Pointer<Utf8> id) =>
        client.steamUser.getAuthTicketForWebApi(id);
    final handle = identity == null
        ? request(nullptr)
        : _withUtf8(identity, request);

    if (handle == 0 /* k_HAuthTicketInvalid */ ) {
      return Future.error(
        const PlatformOperationException(
          'Steam refused the Web API auth ticket request.',
        ),
      );
    }

    late final sw.Callback<sw.GetTicketForWebApiResponse> cb;
    cb = client.registerCallback<sw.GetTicketForWebApiResponse>(
      cb: (ptr) {
        // The callback fires for every outstanding request; match our handle.
        if (ptr.authTicket != handle || completer.isCompleted) return;
        unregisterAfterDispatch(() => client.unregisterCallback(callback: cb));
        if (ptr.result != sw.EResult.eResultOK) {
          completer.completeError(
            PlatformOperationException(
              'Steam Web API auth ticket failed: ${ptr.result}.',
            ),
          );
          return;
        }
        final len = ptr.ticket;
        final arr = ptr.ticketAsArray;
        final bytes = Uint8List(len);
        for (var i = 0; i < len; i++) {
          bytes[i] = arr[i];
        }
        completer.complete(SteamAuthTicket(handle: handle, bytes: bytes));
      },
    );

    return completer.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        if (!completer.isCompleted) client.unregisterCallback(callback: cb);
        throw const PlatformOperationException(
          'Steam Web API auth ticket timed out.',
        );
      },
    );
  }

  /// Returns a Steam Web API auth ticket as lowercase hex, ready to send to
  /// your backend for `ISteamUserAuth/AuthenticateUserTicket`.
  ///
  /// **Validity window: 2 minutes.** The ticket handle is cancelled
  /// automatically 2 minutes after this call returns so it does not leak, and
  /// Steam rejects a cancelled ticket. Your backend must call
  /// `AuthenticateUserTicket` within that window, so send the token right away
  /// and do not cache it. Use [getWebApiAuthTicket] directly for control over
  /// the handle lifetime or the `identity` string.
  @override
  Future<String?> getIdentityToken() async {
    final ticket = await getWebApiAuthTicket();
    Timer(_identityTicketLifetime, () {
      if (_client != null) cancelAuthTicket(ticket.handle);
    });
    return ticket.hex;
  }

  static const Duration _identityTicketLifetime = Duration(minutes: 2);

  /// Releases the auth ticket with [handle] using `CancelAuthTicket`.
  ///
  /// [handle] is [SteamAuthTicket.handle] from [getWebApiAuthTicket]. Call it
  /// once the backend has consumed the ticket. Steam-specific, not part of the
  /// unified interface.
  void cancelAuthTicket(int handle) =>
      _ensureInit().steamUser.cancelAuthTicket(handle);

  // ─── Helpers ─────────────────────────────────────────────────────────────

  /// Allocates a NUL-terminated UTF-8 copy of [value], passes it to [body],
  /// then frees it. The pointer must not escape [body].
  R _withUtf8<R>(String value, R Function(Pointer<Utf8>) body) {
    final ptr = value.toNativeUtf8();
    try {
      return body(ptr);
    } finally {
      calloc.free(ptr);
    }
  }

  // ─── Steam Workshop (ISteamUGC) ──────────────────────────────────────────
  //
  // Steam-specific extras, not part of the unified interface. Local reads are
  // synchronous; everything that talks to Steam returns a Future. Workshop
  // failures throw [WorkshopException] (Steam result code) or
  // [NetworkException] (no connection, timeout, service unavailable).
  // Handlers register on first use, so events that happen before the first
  // Workshop call are not delivered.

  WorkshopService get _workshop =>
      _workshopService ??= WorkshopService(FfiUgcBackend(_ensureInit()));

  /// Test hook: replaces the Steamworks backend of the Workshop API.
  @visibleForTesting
  void debugUseWorkshopBackend(UgcBackend backend) {
    _workshopService = WorkshopService(backend);
  }

  /// Events from the Workshop: installs, finished downloads, and external
  /// (un)subscriptions. Reading this initializes the SDK.
  Stream<WorkshopEvent> get workshopEvents => _workshop.events;

  /// Ids of the items the player is subscribed to.
  ///
  /// Local and synchronous; items are not necessarily installed yet. Locally
  /// disabled items are left out unless [includeLocallyDisabled] is set.
  List<WorkshopItemId> getSubscribedWorkshopItems({
    bool includeLocallyDisabled = false,
  }) => _workshop.subscribed(includeLocallyDisabled: includeLocallyDisabled);

  /// Local state of [id] (subscribed, installed, downloading...). Synchronous.
  WorkshopItemState getWorkshopItemState(WorkshopItemId id) =>
      _workshop.state(id);

  /// Where [id] is installed, or `null` when it is not.
  ///
  /// Steam counts every call as the player "using" the item, so do not call
  /// this in a loop just to list items; use [getSubscribedWorkshopItems].
  WorkshopInstallInfo? getWorkshopInstallInfo(WorkshopItemId id) =>
      _workshop.installInfo(id);

  /// Ids of the items Steam has downloaded for this app.
  ///
  /// Throws a [PlatformOperationException] when the `steam_api` library
  /// shipped with the app predates Steamworks SDK 1.64, which added this
  /// function.
  List<WorkshopItemId> getDownloadedWorkshopItems() => _workshop.downloaded();

  /// Runs a Workshop query and returns one page of 50 items.
  ///
  /// Use [WorkshopQuery.user] for a player's own lists (published,
  /// favorited, subscribed...). Works without the item being subscribed.
  Future<WorkshopPage> queryWorkshopItems([
    WorkshopQuery query = const WorkshopQuery(),
  ]) => _workshop.query(query);

  /// Fetches the details of [ids], in the same order.
  ///
  /// Ids Steam does not know (deleted or of another app) are left out.
  /// [query] controls which extras (metadata, previews...) are fetched; its
  /// paging and filter fields are ignored.
  Future<List<WorkshopItem>> getWorkshopItems(
    List<WorkshopItemId> ids, {
    WorkshopQuery query = const WorkshopQuery(),
  }) => _workshop.items(ids, query: query);

  /// Subscribes the player to [id]. Steam starts downloading it; wait for it
  /// with [downloadWorkshopItem] or [workshopEvents].
  Future<void> subscribeWorkshopItem(WorkshopItemId id) =>
      _workshop.subscribe(id);

  /// Unsubscribes the player from [id].
  ///
  /// Steam removes the files only when the game exits, so the item can still
  /// report as installed afterwards.
  Future<void> unsubscribeWorkshopItem(WorkshopItemId id) =>
      _workshop.unsubscribe(id);

  /// Downloads or updates [id] and completes with its install info once the
  /// files are on disk. Completes at once if it is already installed and
  /// current. The player does not have to be subscribed: Steam then keeps the
  /// files as a temporary cache.
  ///
  /// Throws [NetworkException] after [timeout] (`null` waits forever). The
  /// timeout does not cancel anything: Steam keeps downloading in the
  /// background. Fails with [PlatformOperationException] if the provider is
  /// disposed while waiting.
  Future<WorkshopInstallInfo> downloadWorkshopItem(
    WorkshopItemId id, {
    bool highPriority = true,
    Duration? timeout = const Duration(minutes: 10),
  }) => _workshop.download(id, highPriority: highPriority, timeout: timeout);

  /// Current download progress of [id], or `null` when nothing is downloading.
  WorkshopDownloadProgress? getWorkshopDownloadProgress(WorkshopItemId id) =>
      _workshop.downloadProgress(id);

  /// Emits progress of [id] every [interval] until the download ends.
  Stream<WorkshopDownloadProgress> watchWorkshopDownload(
    WorkshopItemId id, {
    Duration interval = const Duration(milliseconds: 500),
  }) => _workshop.watchDownload(id, interval: interval);

  /// Creates an empty Workshop item owned by the player. It starts private.
  ///
  /// Fill it with [submitWorkshopItem], or use [publishWorkshopItem] to do
  /// both. The Workshop must be enabled for the app in the Steamworks admin.
  Future<WorkshopPublishResult> createWorkshopItem({
    WorkshopFileType type = WorkshopFileType.community,
  }) => _workshop.create(type: type);

  /// Uploads [update] to the item [id].
  ///
  /// Only the fields you set change. Uploads cannot be cancelled, so there is
  /// no overall timeout; follow them with [onProgress] (exceptions it throws
  /// are ignored). If neither the stage nor the byte counters change for
  /// [uploadStallTimeout] (`null` disables the check) this throws
  /// [NetworkException]; Steam may still finish the upload, so check the item
  /// before retrying. Throws [ArgumentError] before any call when a Steam
  /// limit is broken (title 128 characters, description 8000, metadata 5000
  /// bytes). Fails with [PlatformOperationException] if the provider is
  /// disposed during the upload.
  Future<WorkshopPublishResult> submitWorkshopItem(
    WorkshopItemId id,
    WorkshopItemUpdate update, {
    String? changeNote,
    void Function(WorkshopUploadProgress progress)? onProgress,
    Duration? uploadStallTimeout = const Duration(minutes: 15),
  }) => _workshop.submit(
    id,
    update,
    changeNote: changeNote,
    onProgress: onProgress,
    stallTimeout: uploadStallTimeout,
  );

  /// Creates an item and uploads [update] in one call.
  ///
  /// If the upload fails the empty item stays on the Workshop; [onCreated]
  /// receives its id as soon as it exists so you can retry with
  /// [submitWorkshopItem] or remove it with [deleteWorkshopItem].
  /// [WorkshopPublishResult.needsLegalAgreement] means the item stays hidden
  /// until the author accepts the Workshop legal agreement. See
  /// [submitWorkshopItem] for [onProgress] and [uploadStallTimeout].
  Future<WorkshopPublishResult> publishWorkshopItem(
    WorkshopItemUpdate update, {
    WorkshopFileType type = WorkshopFileType.community,
    String? changeNote,
    void Function(WorkshopUploadProgress progress)? onProgress,
    void Function(WorkshopItemId id)? onCreated,
    Duration? uploadStallTimeout = const Duration(minutes: 15),
  }) => _workshop.publish(
    update,
    type: type,
    changeNote: changeNote,
    onProgress: onProgress,
    onCreated: onCreated,
    stallTimeout: uploadStallTimeout,
  );

  /// Deletes the player's item [id] from the Workshop. Irreversible.
  Future<void> deleteWorkshopItem(WorkshopItemId id) => _workshop.delete(id);

  /// Votes [id] up or down for the player.
  Future<void> voteWorkshopItem(WorkshopItemId id, {required bool up}) =>
      _workshop.vote(id, up: up);

  /// The player's vote on [id].
  Future<WorkshopVote> getWorkshopItemVote(WorkshopItemId id) =>
      _workshop.getVote(id);

  /// Adds [id] to the player's Workshop favorites.
  Future<void> favoriteWorkshopItem(WorkshopItemId id) =>
      _workshop.favorite(id, add: true);

  /// Removes [id] from the player's Workshop favorites.
  Future<void> unfavoriteWorkshopItem(WorkshopItemId id) =>
      _workshop.favorite(id, add: false);

  /// Makes the item [parent] require the item [child].
  Future<void> addWorkshopDependency(
    WorkshopItemId parent,
    WorkshopItemId child,
  ) => _workshop.addDependency(parent, child);

  /// Removes the requirement of [parent] on [child].
  Future<void> removeWorkshopDependency(
    WorkshopItemId parent,
    WorkshopItemId child,
  ) => _workshop.removeDependency(parent, child);

  /// Makes [id] require the app [appId] (DLC or a base game).
  Future<void> addWorkshopAppDependency(WorkshopItemId id, int appId) =>
      _workshop.addAppDependency(id, appId);

  /// Removes the requirement of [id] on the app [appId].
  Future<void> removeWorkshopAppDependency(WorkshopItemId id, int appId) =>
      _workshop.removeAppDependency(id, appId);

  /// App ids that [id] requires.
  Future<List<int>> getWorkshopAppDependencies(WorkshopItemId id) =>
      _workshop.appDependencies(id);

  /// Starts recording playtime for [ids], which feeds the playtime sort
  /// orders. Stop it with [stopWorkshopPlaytimeTracking]; Steam also stops
  /// it when the game exits.
  Future<void> startWorkshopPlaytimeTracking(List<WorkshopItemId> ids) =>
      _workshop.startPlaytime(ids);

  /// Stops playtime recording for [ids], or for every item when omitted.
  Future<void> stopWorkshopPlaytimeTracking([List<WorkshopItemId>? ids]) =>
      _workshop.stopPlaytime(ids);

  /// Disables or enables [ids] on this machine without unsubscribing.
  /// Returns `false` when Steam refused.
  bool setWorkshopItemsDisabledLocally(
    List<WorkshopItemId> ids, {
    required bool disabled,
  }) => _workshop.setDisabledLocally(ids, disabled: disabled);

  /// Sets the order in which the subscribed items load. Returns `false` when
  /// Steam refused.
  bool setWorkshopSubscriptionsLoadOrder(List<WorkshopItemId> ids) =>
      _workshop.setLoadOrder(ids);

  /// Pauses (`true`) or resumes all Workshop downloads.
  void suspendWorkshopDownloads({required bool suspend}) =>
      _workshop.suspendDownloads(suspend: suspend);

  /// Bridges a Steam async call to a [Future], mapping the result struct with
  /// [onOk]. Completes with an error if Steam reports the call failed.
  Future<R> _awaitCall<T extends NativeType, R>(
    int callId,
    R Function(Pointer<T>) onOk,
  ) {
    final client = _ensureInit();
    final completer = Completer<R>();
    late final sw.CallResult<T> callResult;
    callResult = client.registerCallResult<T>(
      asyncCallId: callId,
      cb: (Pointer<T> data, bool hasFailed) {
        if (completer.isCompleted) return;
        unregisterAfterDispatch(
          () => client.unregisterCallResult(callResult: callResult),
        );
        if (hasFailed) {
          completer.completeError(
            const PlatformOperationException('Steam async call failed.'),
          );
          return;
        }
        try {
          completer.complete(onOk(data));
        } catch (e) {
          completer.completeError(e);
        }
      },
    );
    // Steam may never deliver the result (offline, invalid handle, client
    // gone); without a timeout every caller would hang forever.
    return completer.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        client.unregisterCallResult(callResult: callResult);
        throw const NetworkException('Steam async call timed out.');
      },
    );
  }

  void _emit(GameServiceEvent event) {
    if (!_events.isClosed) _events.add(event);
  }
}
