import 'dart:async';

import 'workshop_models.dart';

/// Result of a Workshop query.
class UgcQueryOutput {
  /// Creates a query output.
  const UgcQueryOutput({
    required this.items,
    required this.totalMatching,
    this.cached = false,
    this.nextCursor = '',
  });

  /// Items that came back with `EResult_OK`.
  final List<WorkshopItem> items;

  /// Total matches Steam reports.
  final int totalMatching;

  /// Whether Steam answered from cache.
  final bool cached;

  /// Opaque cursor for the next page, empty when none.
  final String nextCursor;
}

/// Outcome of a call that creates or submits an item.
typedef UgcPublishOutcome = ({int result, int id, bool legal});

/// The Steamworks surface the Workshop code needs, in Dart types.
///
/// `FfiUgcBackend` talks to the real SDK; tests use a fake. Async methods
/// complete with the raw `EResult` of the call (`1` is OK); the service maps
/// failures to exceptions. Transport failures (timeout, handle refused)
/// complete with an error.
abstract interface class UgcBackend {
  /// The app id that consumes the Workshop (the running game).
  int get consumerAppId;

  /// Low 32 bits of the local player's SteamID64.
  int get localAccountId;

  /// Events raised by Steam, broadcast. Closes when the backend is disposed.
  Stream<WorkshopEvent> get events;

  /// Whether [dispose] ran. After that the SDK is gone: no native call may be
  /// made and every pending call has failed.
  bool get isDisposed;

  /// Ids of the subscribed items.
  List<int> subscribedItems({required bool includeLocallyDisabled});

  /// Raw `EItemState` flags.
  int itemState(int id);

  /// Install info, or `null` when the item is not installed.
  ({String folder, int sizeOnDisk, int timestamp})? installInfo(int id);

  /// Download progress, or `null` when Steam is not downloading the item.
  ({int downloaded, int total})? downloadInfo(int id);

  /// Asks Steam to download or update [id]. `false` when the id is invalid
  /// or the item is not subscribed.
  bool requestDownload(int id, {required bool highPriority});

  /// Runs a query. With [ids] it fetches those items instead of listing.
  Future<UgcQueryOutput> query(WorkshopQuery query, {List<int>? ids});

  /// Subscribes to [id].
  Future<int> subscribe(int id);

  /// Unsubscribes from [id].
  Future<int> unsubscribe(int id);

  /// Creates an empty item.
  Future<UgcPublishOutcome> createItem(WorkshopFileType type);

  /// Uploads [update] to [id]. [onProgress] is called while it runs. Has no
  /// timeout: uploads can take as long as the connection needs.
  Future<UgcPublishOutcome> submitItem(
    int id,
    WorkshopItemUpdate update,
    String? changeNote,
    void Function(WorkshopUploadProgress progress) onProgress,
  );

  /// Deletes [id] from the Workshop.
  Future<int> deleteItem(int id);

  /// Votes on [id].
  Future<int> setVote(int id, {required bool up});

  /// The player's vote on [id].
  Future<({int result, WorkshopVote vote})> getVote(int id);

  /// Adds or removes [id] from the player's favorites.
  Future<int> setFavorite(int id, {required bool add});

  /// Makes [parent] depend on the item [child].
  Future<int> addDependency(int parent, int child);

  /// Removes the dependency of [parent] on [child].
  Future<int> removeDependency(int parent, int child);

  /// Makes [id] depend on the app [appId] (DLC or base game).
  Future<int> addAppDependency(int id, int appId);

  /// Removes the app dependency.
  Future<int> removeAppDependency(int id, int appId);

  /// Apps [id] depends on.
  Future<({int result, List<int> appIds})> appDependencies(int id);

  /// Starts playtime tracking for [ids].
  Future<int> startPlaytime(List<int> ids);

  /// Stops playtime tracking for [ids], or for all items when [ids] is null.
  Future<int> stopPlaytime(List<int>? ids);

  /// Disables or enables [ids] locally. `false` when Steam refused.
  bool setDisabledLocally(List<int> ids, {required bool disabled});

  /// Sets the load order of the subscribed items.
  bool setLoadOrder(List<int> ids);

  /// Pauses or resumes all Workshop downloads.
  void suspendDownloads({required bool suspend});

  /// Items Steam has downloaded for the app (installed on disk).
  List<int> downloadedItems();

  /// Releases native handlers and fails every pending call with a
  /// `PlatformOperationException`. Safe to call twice.
  void dispose();
}

/// Tests only: when set, `SteamProvider.workshop` uses this backend instead of
/// Steamworks. Not exported by the package.
UgcBackend Function()? debugUgcBackendFactory;
