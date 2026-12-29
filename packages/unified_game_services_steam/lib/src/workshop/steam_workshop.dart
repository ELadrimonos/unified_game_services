import 'dart:async';

import 'package:meta/meta.dart' show internal;
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'ugc_backend.dart';
import 'workshop_errors.dart';
import 'workshop_models.dart';
import 'workshop_validation.dart';

/// The Steam Workshop (`ISteamUGC`), reached with `SteamProvider.workshop`.
///
/// Steam-specific, not part of the unified interface. Local reads are
/// synchronous; everything that talks to Steam returns a [Future].
///
/// Failures throw [WorkshopException] (Steam result code), [NetworkException]
/// (no connection, timeout, service unavailable) or
/// [PlatformOperationException] (Steam refused the request). Once the provider
/// is disposed, calls that need Steam throw [PlatformOperationException], and
/// [watchDownload] ends without an error.
class SteamWorkshop {
  /// Creates the Workshop API over [backend]. Use `SteamProvider.workshop`.
  @internal
  SteamWorkshop(UgcBackend backend) : _unguarded = backend;

  // No FFI in this file: it also compiles for web and is testable with a fake
  // backend.
  final UgcBackend _unguarded;

  /// The backend, unless the provider was disposed. Callers can keep a
  /// [SteamWorkshop] after that, and must not reach the shut-down SDK.
  UgcBackend get _backend {
    if (_unguarded.isDisposed) {
      throw const PlatformOperationException(
        'The Steam Workshop was used after the provider was disposed.',
      );
    }
    return _unguarded;
  }

  /// Steam returns at most 50 items per query page.
  static const int _pageSize = 50;

  /// How many queries [getItems] keeps in flight.
  static const int _maxParallelQueries = 4;

  /// How often download state is re-read as a fallback to events.
  static const Duration _pollInterval = Duration(milliseconds: 250);

  /// Events from the Workshop: installs, finished downloads, and external
  /// (un)subscriptions.
  ///
  /// Handlers register when `SteamProvider.workshop` is first read, so earlier
  /// events are not delivered. The stream closes when the provider is disposed.
  Stream<WorkshopEvent> get events => _backend.events;

  // ─── Local state ───────────────────────────────────────────────────────

  /// Ids of the items the player is subscribed to.
  ///
  /// Items are not necessarily installed yet. Locally disabled items are left
  /// out unless [includeLocallyDisabled] is set.
  List<WorkshopItemId> getSubscribedItems({
    bool includeLocallyDisabled = false,
  }) => [
    for (final id in _backend.subscribedItems(
      includeLocallyDisabled: includeLocallyDisabled,
    ))
      WorkshopItemId(id),
  ];

  /// Local state of [id] (subscribed, installed, downloading...).
  WorkshopItemState getItemState(WorkshopItemId id) =>
      WorkshopItemState(_backend.itemState(id.value));

  /// Where [id] is installed, or `null` when it is not.
  ///
  /// Steam counts every call as the player "using" the item, so do not call
  /// this in a loop just to list items; use [getSubscribedItems].
  WorkshopInstallInfo? getInstallInfo(WorkshopItemId id) {
    final info = _backend.installInfo(id.value);
    if (info == null) return null;
    return WorkshopInstallInfo(
      folder: info.folder,
      sizeOnDisk: info.sizeOnDisk,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        info.timestamp * 1000,
        isUtc: true,
      ),
    );
  }

  /// Ids of the items Steam has downloaded for this app.
  ///
  /// Throws a [PlatformOperationException] when the `steam_api` library
  /// shipped with the app predates Steamworks SDK 1.64, which added this
  /// function.
  List<WorkshopItemId> getDownloadedItems() {
    try {
      return [for (final id in _backend.downloadedItems()) WorkshopItemId(id)];
    } on ArgumentError catch (e) {
      // The native function is looked up on first use, and older Steamworks
      // libraries do not export it. dart:ffi reports that as an ArgumentError.
      throw PlatformOperationException(
        'The loaded Steamworks library is too old to list downloaded Workshop '
        'items. Ship steam_api from Steamworks SDK 1.64, which the bindings '
        'target.',
        cause: e,
      );
    }
  }

  // ─── Queries ───────────────────────────────────────────────────────────

  /// Runs a Workshop query and returns one page of 50 items.
  ///
  /// Use [WorkshopQuery.user] for a player's own lists (published,
  /// favorited, subscribed...). Works without the item being subscribed.
  Future<WorkshopPage> queryItems([
    WorkshopQuery query = const WorkshopQuery(),
  ]) async {
    final out = await _backend.query(query);
    return WorkshopPage(
      items: out.items,
      page: query.page,
      totalMatching: out.totalMatching,
      cachedResponse: out.cached,
    );
  }

  /// Streams every item [query] matches, starting at its page.
  ///
  /// Pages are requested as the listener needs them, so stopping early (for
  /// example with `take`) makes no further requests. Items that show up twice
  /// because the ranking changed between pages are emitted once.
  Stream<WorkshopItem> queryAll([
    WorkshopQuery query = const WorkshopQuery(),
  ]) async* {
    final seen = <WorkshopItemId>{};
    var emptyPages = 0;
    for (var page = query.page; ; page++) {
      final result = await queryItems(query.copyWith(page: page));
      for (final item in result.items) {
        if (seen.add(item.id)) yield item;
      }
      // A page can be empty because its items were deleted. Several in a row
      // mean Steam has stopped serving results, whatever its total says.
      emptyPages = result.items.isEmpty ? emptyPages + 1 : 0;
      if (!result.hasMore || emptyPages == 3) return;
    }
  }

  /// Fetches the details of [ids], in the same order.
  ///
  /// Ids Steam does not know (deleted or of another app) are left out.
  /// [query] controls which extras (metadata, previews...) are fetched; its
  /// paging and filter fields are ignored. By default it asks for the full
  /// description, unlike [queryItems].
  Future<List<WorkshopItem>> getItems(
    List<WorkshopItemId> ids, {
    WorkshopQuery query = const WorkshopQuery(includeLongDescription: true),
  }) async {
    final found = <int, WorkshopItem>{};
    var next = 0;
    var failed = false;
    Future<void> worker() async {
      while (!failed && next < ids.length) {
        final chunk = ids.skip(next).take(_pageSize);
        next += _pageSize;
        try {
          final out = await _backend.query(
            query,
            ids: [for (final id in chunk) id.value],
          );
          for (final item in out.items) {
            found[item.id.value] = item;
          }
        } catch (_) {
          failed = true;
          rethrow;
        }
      }
    }

    await Future.wait([for (var i = 0; i < _maxParallelQueries; i++) worker()]);
    return [for (final id in ids) ?found[id.value]];
  }

  // ─── Subscribe / download ─────────────────────────────────────────────

  /// Subscribes the player to [id]. Steam starts downloading it; wait for it
  /// with [download] or [events].
  Future<void> subscribe(WorkshopItemId id) async =>
      _check(await _backend.subscribe(id.value), 'Subscribing to ${id.value}');

  /// Unsubscribes the player from [id].
  ///
  /// Steam removes the files only when the game exits, so the item can still
  /// report as installed afterwards.
  Future<void> unsubscribe(WorkshopItemId id) async => _check(
    await _backend.unsubscribe(id.value),
    'Unsubscribing from ${id.value}',
  );

  /// Downloads or updates [id] and completes with its install info once the
  /// files are on disk.
  ///
  /// Completes immediately when the item is already installed and current.
  /// The player does not have to be subscribed: Steam then keeps the files as
  /// a temporary cache.
  ///
  /// Throws [PlatformOperationException] when Steam refuses the request (for
  /// example, the item does not exist), [WorkshopException]
  /// when the download fails, and [NetworkException] after [timeout]
  /// (`null` waits forever). A timeout does not cancel anything: Steam keeps downloading in the background.
  /// Fails with [PlatformOperationException] when the provider is disposed
  /// while waiting.
  Future<WorkshopInstallInfo> download(
    WorkshopItemId id, {
    bool highPriority = true,
    Duration? timeout = const Duration(minutes: 10),
  }) async {
    bool ready() {
      final s = getItemState(id);
      return s.isReadyToUse && !s.needsUpdate;
    }

    if (ready()) {
      final info = getInstallInfo(id);
      if (info != null) return info;
    }

    const disposedMessage =
        'The Steam Workshop was disposed while a download was pending.';
    final done = Completer<void>();
    // An error can arrive while nobody awaits yet (the request below throws
    // first); do not report it as unhandled.
    done.future.ignore();
    final sub = _backend.events.listen(
      (e) {
        if (done.isCompleted) return;
        if (e is WorkshopDownloadFinished && e.id == id) {
          if (e.success) {
            done.complete();
          } else {
            done.completeError(
              workshopErrorFor(e.result ?? 2, 'Downloading ${id.value}'),
            );
          }
        }
      },
      // The events stream closes when the provider is disposed.
      onDone: () {
        if (!done.isCompleted) {
          done.completeError(const PlatformOperationException(disposedMessage));
        }
      },
    );
    // Events can be missed (another consumer pumped them, or the download
    // finished before we listened), so also watch the item state. Never touch
    // the SDK once the backend is disposed.
    final poll = Timer.periodic(_pollInterval, (_) {
      if (done.isCompleted) return;
      if (_unguarded.isDisposed) {
        done.completeError(const PlatformOperationException(disposedMessage));
      } else if (ready()) {
        done.complete();
      }
    });
    try {
      if (!_backend.requestDownload(id.value, highPriority: highPriority)) {
        throw PlatformOperationException(
          'Steam refused to download ${id.value}: the item does not exist or '
          'the player is not subscribed.',
        );
      }
      var wait = done.future;
      if (timeout != null) {
        wait = wait.timeout(
          timeout,
          onTimeout: () => throw NetworkException(
            'Downloading ${id.value} did not finish within $timeout. Steam '
            'keeps downloading in the background.',
          ),
        );
      }
      await wait;
    } finally {
      poll.cancel();
      await sub.cancel();
    }
    final info = getInstallInfo(id);
    if (info == null) {
      throw PlatformOperationException(
        'Steam reported ${id.value} downloaded but has no install info.',
      );
    }
    return info;
  }

  /// Current download progress of [id], or `null` when nothing is downloading.
  WorkshopDownloadProgress? getDownloadProgress(WorkshopItemId id) {
    final d = _backend.downloadInfo(id.value);
    if (d == null) return null;
    return WorkshopDownloadProgress(
      bytesDownloaded: d.downloaded,
      bytesTotal: d.total,
      state: getItemState(id),
    );
  }

  /// Emits progress of [id] every [interval] until the download ends.
  Stream<WorkshopDownloadProgress> watchDownload(
    WorkshopItemId id, {
    Duration interval = const Duration(milliseconds: 500),
  }) async* {
    var seenActive = false;
    // Give Steam a moment to flip a just-requested download to "pending".
    var idleTicks = 0;
    while (!_unguarded.isDisposed) {
      final s = getItemState(id);
      final active = s.isDownloading || s.isDownloadPending;
      if (active) {
        seenActive = true;
        idleTicks = 0;
        yield getDownloadProgress(id) ??
            WorkshopDownloadProgress(
              bytesDownloaded: 0,
              bytesTotal: 0,
              state: s,
            );
      } else if (seenActive || ++idleTicks > 4) {
        return;
      }
      await Future<void>.delayed(interval);
    }
  }

  // ─── Publish ───────────────────────────────────────────────────────────

  /// Creates an empty Workshop item owned by the player. It starts private.
  ///
  /// Fill it with [submit], or use [publish] to do both. The Workshop must be
  /// enabled for the app in the Steamworks admin.
  Future<WorkshopPublishResult> create({
    WorkshopFileType type = WorkshopFileType.community,
  }) async {
    final r = await _backend.createItem(type);
    _check(r.result, 'Creating the item');
    return WorkshopPublishResult(
      id: WorkshopItemId(r.id),
      needsLegalAgreement: r.legal,
    );
  }

  /// Uploads [update] to the item [id]. Only the fields you set change.
  ///
  /// Steam cannot cancel an upload, so there is no overall timeout. Instead,
  /// when neither the stage nor the byte counters change for [uploadStallTimeout]
  /// (`null` disables it), this throws [NetworkException]; Steam may still
  /// finish the upload afterwards, so check the item before retrying.
  /// Exceptions thrown by [onProgress] are ignored.
  ///
  /// Throws [ArgumentError] before any call when a Steam limit is broken
  /// (title 128 characters, description 8000, metadata 5000 bytes). Fails with
  /// [PlatformOperationException] if the provider is disposed during the
  /// upload.
  Future<WorkshopPublishResult> submit(
    WorkshopItemId id,
    WorkshopItemUpdate update, {
    String? changeNote,
    void Function(WorkshopUploadProgress progress)? onProgress,
    Duration? uploadStallTimeout = const Duration(minutes: 15),
  }) async {
    validateWorkshopUpdate(update);
    var lastChange = DateTime.now();
    WorkshopUploadProgress? previous;
    void report(WorkshopUploadProgress p) {
      final q = previous;
      if (q == null ||
          q.stage != p.stage ||
          q.bytesProcessed != p.bytesProcessed ||
          q.bytesTotal != p.bytesTotal) {
        previous = p;
        lastChange = DateTime.now();
      }
      try {
        onProgress?.call(p);
      } catch (_) {
        // A faulty listener must not break the upload.
      }
    }

    final upload = _backend.submitItem(id.value, update, changeNote, report);
    final UgcPublishOutcome r;
    if (uploadStallTimeout == null) {
      r = await upload;
    } else {
      final stalled = Completer<UgcPublishOutcome>();
      final tick = Duration(
        milliseconds: (uploadStallTimeout.inMilliseconds ~/ 4).clamp(20, 5000),
      );
      final watchdog = Timer.periodic(tick, (_) {
        if (!stalled.isCompleted &&
            DateTime.now().difference(lastChange) >= uploadStallTimeout) {
          stalled.completeError(
            NetworkException(
              'Uploading ${id.value} made no progress for $uploadStallTimeout. '
              'Steam may still finish it: check the item before retrying.',
            ),
          );
        }
      });
      // If the watchdog wins, the upload keeps running (it cannot be
      // cancelled); swallow its late result so it is not reported unhandled.
      upload.then((_) {}, onError: (_) {});
      stalled.future.ignore();
      try {
        r = await Future.any([upload, stalled.future]);
      } finally {
        watchdog.cancel();
      }
    }
    _check(r.result, 'Submitting ${id.value}');
    return WorkshopPublishResult(id: id, needsLegalAgreement: r.legal);
  }

  /// Creates an item and uploads [update] in one call.
  ///
  /// If the upload fails the empty item stays on the Workshop; [onCreated]
  /// receives its id as soon as it exists so you can retry with [submit] or
  /// remove it with [delete].
  /// [WorkshopPublishResult.needsLegalAgreement] means the item stays hidden
  /// until the author accepts the Workshop legal agreement. See [submit] for
  /// [onProgress] and [uploadStallTimeout].
  Future<WorkshopPublishResult> publish(
    WorkshopItemUpdate update, {
    WorkshopFileType type = WorkshopFileType.community,
    String? changeNote,
    void Function(WorkshopUploadProgress progress)? onProgress,
    void Function(WorkshopItemId id)? onCreated,
    Duration? uploadStallTimeout = const Duration(minutes: 15),
  }) async {
    validateWorkshopUpdate(update);
    final created = await create(type: type);
    onCreated?.call(created.id);
    final submitted = await submit(
      created.id,
      update,
      changeNote: changeNote,
      onProgress: onProgress,
      uploadStallTimeout: uploadStallTimeout,
    );
    return WorkshopPublishResult(
      id: created.id,
      needsLegalAgreement:
          created.needsLegalAgreement || submitted.needsLegalAgreement,
    );
  }

  /// Deletes the player's item [id] from the Workshop. Irreversible.
  Future<void> delete(WorkshopItemId id) async =>
      _check(await _backend.deleteItem(id.value), 'Deleting ${id.value}');

  // ─── Social, dependencies, playtime, local management ─────────────────

  /// Votes [id] up or down for the player.
  Future<void> vote(WorkshopItemId id, {required bool up}) async =>
      _check(await _backend.setVote(id.value, up: up), 'Voting on ${id.value}');

  /// The player's vote on [id].
  Future<WorkshopVote> getVote(WorkshopItemId id) async {
    final r = await _backend.getVote(id.value);
    _check(r.result, 'Reading the vote on ${id.value}');
    return r.vote;
  }

  /// Adds [id] to the player's Workshop favorites.
  Future<void> favorite(WorkshopItemId id) async => _check(
    await _backend.setFavorite(id.value, add: true),
    'Favoriting ${id.value}',
  );

  /// Removes [id] from the player's Workshop favorites.
  Future<void> unfavorite(WorkshopItemId id) async => _check(
    await _backend.setFavorite(id.value, add: false),
    'Unfavoriting ${id.value}',
  );

  /// Makes the item [parent] require the item [child].
  Future<void> addDependency(
    WorkshopItemId parent,
    WorkshopItemId child,
  ) async => _check(
    await _backend.addDependency(parent.value, child.value),
    'Adding a dependency',
  );

  /// Removes the requirement of [parent] on [child].
  Future<void> removeDependency(
    WorkshopItemId parent,
    WorkshopItemId child,
  ) async => _check(
    await _backend.removeDependency(parent.value, child.value),
    'Removing a dependency',
  );

  /// Makes [id] require the app [appId] (DLC or a base game).
  Future<void> addAppDependency(WorkshopItemId id, int appId) async => _check(
    await _backend.addAppDependency(id.value, appId),
    'Adding an app dependency',
  );

  /// Removes the requirement of [id] on the app [appId].
  Future<void> removeAppDependency(WorkshopItemId id, int appId) async =>
      _check(
        await _backend.removeAppDependency(id.value, appId),
        'Removing an app dependency',
      );

  /// App ids that [id] requires.
  Future<List<int>> getAppDependencies(WorkshopItemId id) async {
    final r = await _backend.appDependencies(id.value);
    _check(r.result, 'Reading app dependencies');
    return r.appIds;
  }

  /// Starts recording playtime for [ids], which feeds the playtime sort
  /// orders. Stop it with [stopPlaytimeTracking]; Steam also stops it when the
  /// game exits.
  Future<void> startPlaytimeTracking(List<WorkshopItemId> ids) async {
    if (ids.isEmpty) return;
    _check(
      await _backend.startPlaytime([for (final i in ids) i.value]),
      'Starting playtime tracking',
    );
  }

  /// Stops playtime recording for [ids], or for every item when omitted.
  Future<void> stopPlaytimeTracking([List<WorkshopItemId>? ids]) async {
    if (ids != null && ids.isEmpty) return;
    _check(
      await _backend.stopPlaytime(
        ids == null ? null : [for (final i in ids) i.value],
      ),
      'Stopping playtime tracking',
    );
  }

  /// Disables or enables [ids] on this machine without unsubscribing.
  ///
  /// Throws [PlatformOperationException] when Steam refuses.
  void setItemsDisabledLocally(
    List<WorkshopItemId> ids, {
    required bool disabled,
  }) => _checkAccepted(
    _backend.setDisabledLocally([
      for (final i in ids) i.value,
    ], disabled: disabled),
    '${disabled ? 'disable' : 'enable'} the items locally',
  );

  /// Sets the order in which the subscribed items load.
  ///
  /// Throws [PlatformOperationException] when Steam refuses.
  void setSubscriptionsLoadOrder(List<WorkshopItemId> ids) => _checkAccepted(
    _backend.setLoadOrder([for (final i in ids) i.value]),
    'set the load order',
  );

  /// Pauses every Workshop download until [resumeDownloads] or the game exits.
  void pauseDownloads() => _backend.suspendDownloads(suspend: true);

  /// Resumes the downloads paused with [pauseDownloads].
  void resumeDownloads() => _backend.suspendDownloads(suspend: false);

  void _checkAccepted(bool accepted, String what) {
    if (!accepted) throw PlatformOperationException('Steam refused to $what.');
  }

  void _check(int result, String what) {
    if (result != 1) throw workshopErrorFor(result, what);
  }
}
