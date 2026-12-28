import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'steam_auth_ticket.dart';
import 'workshop/workshop_models.dart';

export 'steam_auth_ticket.dart';
export 'workshop/workshop_models.dart';

const String _kWebError =
    'SteamProvider is desktop-only (Steamworks via dart:ffi) and is not '
    'available on web. Do not register it in a web build — the facade should '
    'only be given Steam on Windows/macOS/Linux. See the package README.';

/// The web stub of the desktop [SteamProvider].
///
/// The real provider uses `dart:ffi` and cannot compile to JavaScript, so the
/// package entry point exports this stub when `dart.library.io` is
/// unavailable. It mirrors the constructor and the Steam-specific extras so
/// code that references [SteamProvider] still type-checks on web.
/// The constructor and every member throw [UnsupportedError] because Steam
/// cannot run there. Register Steam only on Windows, macOS and Linux.
class SteamProvider extends UnifiedGameServicesPlatform {
  @override
  String get providerId => 'steam';

  /// Whether Steam is supported on the current platform.
  ///
  /// Always `false` on web.
  static bool get isSupported => false;

  /// Always throws [UnsupportedError] — Steam is desktop-only.
  SteamProvider({this.appId}) {
    throw UnsupportedError(_kWebError);
  }

  /// The Steam application id; unused on web.
  final int? appId;

  /// Always throws [UnsupportedError] — Steam is desktop-only.
  @override
  Future<void> dispose() => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> clearAchievement(String achievementId) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> resetAllStats({bool includeAchievements = false}) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  int getSteamId64() => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<SteamAuthTicket> getWebApiAuthTicket({String? identity}) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  void cancelAuthTicket(int handle) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<String?> getGameName(int appId) => throw UnsupportedError(_kWebError);

  // Steam Workshop (ISteamUGC): the desktop provider implements these.

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Stream<WorkshopEvent> get workshopEvents =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  List<WorkshopItemId> getSubscribedWorkshopItems({
    bool includeLocallyDisabled = false,
  }) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  WorkshopItemState getWorkshopItemState(WorkshopItemId id) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  WorkshopInstallInfo? getWorkshopInstallInfo(WorkshopItemId id) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  List<WorkshopItemId> getDownloadedWorkshopItems() =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<WorkshopPage> queryWorkshopItems([
    WorkshopQuery query = const WorkshopQuery(),
  ]) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<List<WorkshopItem>> getWorkshopItems(
    List<WorkshopItemId> ids, {
    WorkshopQuery query = const WorkshopQuery(),
  }) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> subscribeWorkshopItem(WorkshopItemId id) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> unsubscribeWorkshopItem(WorkshopItemId id) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<WorkshopInstallInfo> downloadWorkshopItem(
    WorkshopItemId id, {
    bool highPriority = true,
    Duration? timeout = const Duration(minutes: 10),
  }) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  WorkshopDownloadProgress? getWorkshopDownloadProgress(WorkshopItemId id) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Stream<WorkshopDownloadProgress> watchWorkshopDownload(
    WorkshopItemId id, {
    Duration interval = const Duration(milliseconds: 500),
  }) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<WorkshopPublishResult> createWorkshopItem({
    WorkshopFileType type = WorkshopFileType.community,
  }) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<WorkshopPublishResult> submitWorkshopItem(
    WorkshopItemId id,
    WorkshopItemUpdate update, {
    String? changeNote,
    void Function(WorkshopUploadProgress progress)? onProgress,
    Duration? uploadStallTimeout = const Duration(minutes: 15),
  }) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<WorkshopPublishResult> publishWorkshopItem(
    WorkshopItemUpdate update, {
    WorkshopFileType type = WorkshopFileType.community,
    String? changeNote,
    void Function(WorkshopUploadProgress progress)? onProgress,
    void Function(WorkshopItemId id)? onCreated,
    Duration? uploadStallTimeout = const Duration(minutes: 15),
  }) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> deleteWorkshopItem(WorkshopItemId id) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> voteWorkshopItem(WorkshopItemId id, {required bool up}) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<WorkshopVote> getWorkshopItemVote(WorkshopItemId id) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> favoriteWorkshopItem(WorkshopItemId id) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> unfavoriteWorkshopItem(WorkshopItemId id) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> addWorkshopDependency(
    WorkshopItemId parent,
    WorkshopItemId child,
  ) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> removeWorkshopDependency(
    WorkshopItemId parent,
    WorkshopItemId child,
  ) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> addWorkshopAppDependency(WorkshopItemId id, int appId) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> removeWorkshopAppDependency(WorkshopItemId id, int appId) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<List<int>> getWorkshopAppDependencies(WorkshopItemId id) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> startWorkshopPlaytimeTracking(List<WorkshopItemId> ids) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<void> stopWorkshopPlaytimeTracking([List<WorkshopItemId>? ids]) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  bool setWorkshopItemsDisabledLocally(
    List<WorkshopItemId> ids, {
    required bool disabled,
  }) => throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  bool setWorkshopSubscriptionsLoadOrder(List<WorkshopItemId> ids) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  void suspendWorkshopDownloads({required bool suspend}) =>
      throw UnsupportedError(_kWebError);

  /// Always throws [UnsupportedError]; Steam-specific, not part of the unified
  /// interface.
  Future<Map<int, String>> getUserNames(
    Iterable<int> steamIds, {
    Duration timeout = const Duration(seconds: 5),
  }) => throw UnsupportedError(_kWebError);
}
