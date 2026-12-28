import 'dart:async';

import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'ugc_backend.dart';
import 'workshop_models.dart';

/// Workshop logic on top of a [UgcBackend]: validation, chunking, error
/// mapping, download waiting and progress streams. No FFI in here, so it is
/// fully testable with a fake backend.
class WorkshopService {
  /// Creates a service over [backend].
  WorkshopService(this.backend);

  /// The Steamworks surface.
  final UgcBackend backend;

  /// Steam returns at most 50 items per query page.
  static const int pageSize = 50;

  /// Default for [submit]'s `stallTimeout`.
  static const Duration defaultStallTimeout = Duration(minutes: 15);

  /// How often download state is re-read as a fallback to events.
  static const Duration pollInterval = Duration(milliseconds: 250);

  Stream<WorkshopEvent> get events => backend.events;

  // ─── Local state ───────────────────────────────────────────────────────

  List<WorkshopItemId> subscribed({bool includeLocallyDisabled = false}) => [
    for (final id in backend.subscribedItems(
      includeLocallyDisabled: includeLocallyDisabled,
    ))
      WorkshopItemId(id),
  ];

  WorkshopItemState state(WorkshopItemId id) =>
      WorkshopItemState(backend.itemState(id.value));

  WorkshopInstallInfo? installInfo(WorkshopItemId id) {
    final info = backend.installInfo(id.value);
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

  List<WorkshopItemId> downloaded() {
    try {
      return [for (final id in backend.downloadedItems()) WorkshopItemId(id)];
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

  Future<WorkshopPage> query(WorkshopQuery query) async {
    final out = await backend.query(query);
    return WorkshopPage(
      items: out.items,
      page: query.page,
      totalMatching: out.totalMatching,
      cachedResponse: out.cached,
    );
  }

  /// Fetches [ids] in chunks of [pageSize], keeping the order. Items Steam
  /// does not know (deleted, wrong app) are left out.
  Future<List<WorkshopItem>> items(
    List<WorkshopItemId> ids, {
    WorkshopQuery query = const WorkshopQuery(),
  }) async {
    final found = <int, WorkshopItem>{};
    for (var i = 0; i < ids.length; i += pageSize) {
      final chunk = ids.sublist(
        i,
        i + pageSize > ids.length ? ids.length : i + pageSize,
      );
      final out = await backend.query(
        query,
        ids: [for (final id in chunk) id.value],
      );
      for (final item in out.items) {
        found[item.id.value] = item;
      }
    }
    return [for (final id in ids) ?found[id.value]];
  }

  // ─── Subscribe / download ─────────────────────────────────────────────

  Future<void> subscribe(WorkshopItemId id) async =>
      _check(await backend.subscribe(id.value), 'Subscribing to ${id.value}');

  Future<void> unsubscribe(WorkshopItemId id) async => _check(
    await backend.unsubscribe(id.value),
    'Unsubscribing from ${id.value}',
  );

  /// Downloads or updates [id] and completes once it is on disk.
  ///
  /// Completes immediately when the item is already installed and current.
  /// Throws [PlatformOperationException] when Steam refuses the request (the
  /// item does not exist or the player is not subscribed), [WorkshopException]
  /// when the download fails, and [NetworkException] after [timeout]. A timeout
  /// does not cancel anything: Steam keeps downloading in the background.
  /// Fails with [PlatformOperationException] when the provider is disposed
  /// while waiting.
  Future<WorkshopInstallInfo> download(
    WorkshopItemId id, {
    bool highPriority = true,
    Duration? timeout = const Duration(minutes: 10),
  }) async {
    bool ready() {
      final s = state(id);
      return s.isReadyToUse && !s.needsUpdate;
    }

    if (ready()) {
      final info = installInfo(id);
      if (info != null) return info;
    }

    const disposedMessage =
        'The Steam Workshop was disposed while a download was pending.';
    final done = Completer<void>();
    // An error can arrive while nobody awaits yet (the request below throws
    // first); do not report it as unhandled.
    done.future.ignore();
    final sub = backend.events.listen(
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
    final poll = Timer.periodic(pollInterval, (_) {
      if (done.isCompleted) return;
      if (backend.isDisposed) {
        done.completeError(const PlatformOperationException(disposedMessage));
      } else if (ready()) {
        done.complete();
      }
    });
    try {
      if (!backend.requestDownload(id.value, highPriority: highPriority)) {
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
    final info = installInfo(id);
    if (info == null) {
      throw PlatformOperationException(
        'Steam reported ${id.value} downloaded but has no install info.',
      );
    }
    return info;
  }

  WorkshopDownloadProgress? downloadProgress(WorkshopItemId id) {
    final d = backend.downloadInfo(id.value);
    if (d == null) return null;
    return WorkshopDownloadProgress(
      bytesDownloaded: d.downloaded,
      bytesTotal: d.total,
      state: state(id),
    );
  }

  /// Emits progress snapshots until the item stops downloading.
  Stream<WorkshopDownloadProgress> watchDownload(
    WorkshopItemId id, {
    Duration interval = const Duration(milliseconds: 500),
  }) async* {
    var seenActive = false;
    // Give Steam a moment to flip a just-requested download to "pending".
    var idleTicks = 0;
    while (!backend.isDisposed) {
      final s = state(id);
      final active = s.isDownloading || s.isDownloadPending;
      if (active) {
        seenActive = true;
        idleTicks = 0;
        yield downloadProgress(id) ??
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

  Future<WorkshopPublishResult> create({
    WorkshopFileType type = WorkshopFileType.community,
  }) async {
    final r = await backend.createItem(type);
    _check(r.result, 'Creating the item');
    return WorkshopPublishResult(
      id: WorkshopItemId(r.id),
      needsLegalAgreement: r.legal,
    );
  }

  /// Uploads [update] to [id].
  ///
  /// Steam cannot cancel an upload, so there is no overall timeout. Instead,
  /// when neither the stage nor the byte counters change for [stallTimeout]
  /// (`null` disables it), this throws [NetworkException]; Steam may still
  /// finish the upload afterwards, so check the item before retrying.
  /// Exceptions thrown by [onProgress] are ignored.
  Future<WorkshopPublishResult> submit(
    WorkshopItemId id,
    WorkshopItemUpdate update, {
    String? changeNote,
    void Function(WorkshopUploadProgress progress)? onProgress,
    Duration? stallTimeout = defaultStallTimeout,
  }) async {
    validateUpdate(update);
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

    final upload = backend.submitItem(id.value, update, changeNote, report);
    final UgcPublishOutcome r;
    if (stallTimeout == null) {
      r = await upload;
    } else {
      final stalled = Completer<UgcPublishOutcome>();
      final tick = Duration(
        milliseconds: (stallTimeout.inMilliseconds ~/ 4).clamp(20, 5000),
      );
      final watchdog = Timer.periodic(tick, (_) {
        if (!stalled.isCompleted &&
            DateTime.now().difference(lastChange) >= stallTimeout) {
          stalled.completeError(
            NetworkException(
              'Uploading ${id.value} made no progress for $stallTimeout. '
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

  /// Creates an item and submits [update] to it. When the submit fails the
  /// empty item stays on the Workshop: the exception is rethrown, and the
  /// caller can retry `submit` with the id from [onCreated].
  Future<WorkshopPublishResult> publish(
    WorkshopItemUpdate update, {
    WorkshopFileType type = WorkshopFileType.community,
    String? changeNote,
    void Function(WorkshopUploadProgress progress)? onProgress,
    void Function(WorkshopItemId id)? onCreated,
    Duration? stallTimeout = defaultStallTimeout,
  }) async {
    validateUpdate(update);
    final created = await create(type: type);
    onCreated?.call(created.id);
    final submitted = await submit(
      created.id,
      update,
      changeNote: changeNote,
      onProgress: onProgress,
      stallTimeout: stallTimeout,
    );
    return WorkshopPublishResult(
      id: created.id,
      needsLegalAgreement:
          created.needsLegalAgreement || submitted.needsLegalAgreement,
    );
  }

  Future<void> delete(WorkshopItemId id) async =>
      _check(await backend.deleteItem(id.value), 'Deleting ${id.value}');

  /// Throws [ArgumentError] when [update] breaks a Steam limit, before any
  /// call is made.
  static void validateUpdate(WorkshopItemUpdate update) {
    final title = update.title;
    if (title != null &&
        title.runes.length > WorkshopItemUpdate.maxTitleLength) {
      throw ArgumentError.value(
        title.runes.length,
        'title',
        'longer than ${WorkshopItemUpdate.maxTitleLength} characters',
      );
    }
    final description = update.description;
    if (description != null &&
        description.runes.length > WorkshopItemUpdate.maxDescriptionLength) {
      throw ArgumentError.value(
        description.runes.length,
        'description',
        'longer than ${WorkshopItemUpdate.maxDescriptionLength} characters',
      );
    }
    final metadata = update.metadata;
    if (metadata != null) {
      final size = _utf8Length(metadata);
      if (size > WorkshopItemUpdate.maxMetadataBytes) {
        throw ArgumentError.value(
          size,
          'metadata',
          'larger than ${WorkshopItemUpdate.maxMetadataBytes} bytes',
        );
      }
    }
    for (final tag in update.tags ?? const <String>[]) {
      if (tag.isEmpty || tag.contains(',')) {
        throw ArgumentError.value(tag, 'tags', 'empty or contains a comma');
      }
    }
  }

  static int _utf8Length(String s) {
    var n = 0;
    for (final r in s.runes) {
      n += r < 0x80
          ? 1
          : r < 0x800
          ? 2
          : r < 0x10000
          ? 3
          : 4;
    }
    return n;
  }

  // ─── Social, dependencies, playtime, local management ─────────────────

  Future<void> vote(WorkshopItemId id, {required bool up}) async =>
      _check(await backend.setVote(id.value, up: up), 'Voting on ${id.value}');

  Future<WorkshopVote> getVote(WorkshopItemId id) async {
    final r = await backend.getVote(id.value);
    _check(r.result, 'Reading the vote on ${id.value}');
    return r.vote;
  }

  Future<void> favorite(WorkshopItemId id, {required bool add}) async => _check(
    await backend.setFavorite(id.value, add: add),
    '${add ? 'Favoriting' : 'Unfavoriting'} ${id.value}',
  );

  Future<void> addDependency(
    WorkshopItemId parent,
    WorkshopItemId child,
  ) async => _check(
    await backend.addDependency(parent.value, child.value),
    'Adding a dependency',
  );

  Future<void> removeDependency(
    WorkshopItemId parent,
    WorkshopItemId child,
  ) async => _check(
    await backend.removeDependency(parent.value, child.value),
    'Removing a dependency',
  );

  Future<void> addAppDependency(WorkshopItemId id, int appId) async => _check(
    await backend.addAppDependency(id.value, appId),
    'Adding an app dependency',
  );

  Future<void> removeAppDependency(WorkshopItemId id, int appId) async =>
      _check(
        await backend.removeAppDependency(id.value, appId),
        'Removing an app dependency',
      );

  Future<List<int>> appDependencies(WorkshopItemId id) async {
    final r = await backend.appDependencies(id.value);
    _check(r.result, 'Reading app dependencies');
    return r.appIds;
  }

  Future<void> startPlaytime(List<WorkshopItemId> ids) async {
    if (ids.isEmpty) return;
    _check(
      await backend.startPlaytime([for (final i in ids) i.value]),
      'Starting playtime tracking',
    );
  }

  Future<void> stopPlaytime([List<WorkshopItemId>? ids]) async {
    if (ids != null && ids.isEmpty) return;
    _check(
      await backend.stopPlaytime(
        ids == null ? null : [for (final i in ids) i.value],
      ),
      'Stopping playtime tracking',
    );
  }

  bool setDisabledLocally(List<WorkshopItemId> ids, {required bool disabled}) =>
      backend.setDisabledLocally([
        for (final i in ids) i.value,
      ], disabled: disabled);

  bool setLoadOrder(List<WorkshopItemId> ids) =>
      backend.setLoadOrder([for (final i in ids) i.value]);

  void suspendDownloads({required bool suspend}) =>
      backend.suspendDownloads(suspend: suspend);

  void _check(int result, String what) {
    if (result != 1) throw workshopErrorFor(result, what);
  }
}
