import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:steamworks/steamworks.dart' as sw;
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

import 'ugc_backend.dart';
import 'ugc_layout.dart';
import 'workshop_errors.dart';
import 'workshop_models.dart';

/// `k_UGCQueryHandleInvalid` / `k_UGCUpdateHandleInvalid` (`0xffffffffffffffff`)
/// as a signed Dart int.
const int _invalidHandle = -1;

/// [UgcBackend] over the real Steamworks SDK.
///
/// Every UGC struct is decoded by offset (see [UgcPack]): the generated
/// `@Packed(8)` structs are wrong on Linux and macOS. The generated
/// struct types are only used to pick the callback id when registering.
class FfiUgcBackend implements UgcBackend {
  /// Creates the backend and registers the Workshop event handlers.
  FfiUgcBackend(this._client, {UgcPack? pack})
    : pack = pack ?? UgcPack.forPlatform(isWindows: Platform.isWindows) {
    _detailsLayout = UgcDetailsLayout(this.pack);
    _registerEvents();
  }

  final sw.SteamClient _client;

  /// The struct packing in use.
  final UgcPack pack;

  late final UgcDetailsLayout _detailsLayout;
  final StreamController<WorkshopEvent> _events =
      StreamController<WorkshopEvent>.broadcast();
  final List<void Function()> _unregister = [];

  Pointer<sw.ISteamUgc> get _ugc => _client.steamUgc;

  @override
  int get consumerAppId => _client.steamUtils.getAppId();

  @override
  int get localAccountId => _client.steamUser.getSteamId() & 0xFFFFFFFF;

  @override
  Stream<WorkshopEvent> get events => _events.stream;

  // ─── Shapes (struct layouts, header order) ────────────────────────────

  late final _queryCompleted = UgcStructShape(pack, [
    ugcU64, // handle
    ugcU32, // result
    ugcU32, // numResults
    ugcU32, // totalMatching
    ugcBool, // cached
    ugcBytes(256), // nextCursor
  ]);
  late final _subscribeResult = UgcStructShape(pack, [ugcU32, ugcU64]);
  late final _createResult = UgcStructShape(pack, [ugcU32, ugcU64, ugcBool]);
  late final _submitResult = UgcStructShape(pack, [ugcU32, ugcBool, ugcU64]);
  late final _deleteResult = _subscribeResult;
  late final _setVoteResult = UgcStructShape(pack, [ugcU64, ugcU32, ugcBool]);
  late final _getVoteResult = UgcStructShape(pack, [
    ugcU64,
    ugcU32,
    ugcBool,
    ugcBool,
    ugcBool,
  ]);
  late final _favoriteResult = _setVoteResult;
  late final _depResult = UgcStructShape(pack, [ugcU32, ugcU64, ugcU64]);
  late final _appDepResult = UgcStructShape(pack, [ugcU32, ugcU64, ugcU32]);
  late final _appDepsResult = UgcStructShape(pack, [
    ugcU32, // result
    ugcU64, // id
    (size: 128, align: 4), // AppId_t[32]
    ugcU32, // numReturned
    ugcU32, // total
  ]);
  late final _playtimeResult = UgcStructShape(pack, [ugcU32]);
  late final _itemInstalled = UgcStructShape(pack, [
    ugcU32,
    ugcU64,
    ugcU64,
    ugcU64,
  ]);
  late final _downloadResult = UgcStructShape(pack, [ugcU32, ugcU64, ugcU32]);
  late final _publishedFile = UgcStructShape(pack, [ugcU64, ugcU32]);
  late final _listChanged = UgcStructShape(pack, [ugcU32]);

  // ─── Events ─────────────────────────────────────────────────────────

  void _registerEvents() {
    void on<T extends NativeType>(
      UgcStructShape shape,
      void Function(Uint8List b) handle,
    ) {
      final cb = _client.registerCallback<T>(
        cb: (ptr) {
          if (_events.isClosed) return;
          handle(Uint8List.fromList(ptr.cast<Uint8>().asTypedList(shape.size)));
        },
      );
      _unregister.add(() => _client.unregisterCallback(callback: cb));
    }

    final app = consumerAppId;
    on<sw.ItemInstalled>(_itemInstalled, (b) {
      if (_itemInstalled.read(b, 0) != app) return;
      _events.add(
        WorkshopItemInstalled(WorkshopItemId(_itemInstalled.read(b, 1))),
      );
    });
    on<sw.DownloadItemResult>(_downloadResult, (b) {
      if (_downloadResult.read(b, 0) != app) return;
      final result = _downloadResult.read(b, 2);
      _events.add(
        WorkshopDownloadFinished(
          WorkshopItemId(_downloadResult.read(b, 1)),
          success: result == 1,
          result: result,
        ),
      );
    });
    on<sw.RemoteStoragePublishedFileSubscribed>(_publishedFile, (b) {
      if (_publishedFile.read(b, 1) != app) return;
      _events.add(
        WorkshopItemSubscribed(WorkshopItemId(_publishedFile.read(b, 0))),
      );
    });
    on<sw.RemoteStoragePublishedFileUnsubscribed>(_publishedFile, (b) {
      if (_publishedFile.read(b, 1) != app) return;
      _events.add(
        WorkshopItemUnsubscribed(WorkshopItemId(_publishedFile.read(b, 0))),
      );
    });
    on<sw.UserSubscribedItemsListChanged>(_listChanged, (b) {
      if (_listChanged.read(b, 0) != app) return;
      _events.add(const WorkshopSubscriptionsChanged());
    });
  }

  bool _disposed = false;

  /// Abort functions of the calls still waiting for Steam.
  final Set<void Function(Object error)> _pendingAborts = {};

  @override
  bool get isDisposed => _disposed;

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final u in _unregister) {
      u();
    }
    _unregister.clear();
    // The SDK is about to shut down and will never deliver these results.
    // Failing them now also stops their poll timers from touching it.
    for (final abort in List.of(_pendingAborts)) {
      abort(
        const PlatformOperationException(
          'The Steam Workshop was disposed while a call was pending.',
        ),
      );
    }
    _pendingAborts.clear();
    _events.close();
  }

  // ─── Call-result bridge ───────────────────────────────────────────────

  /// Waits for call result [call] and returns its raw bytes.
  ///
  /// The steamworks dispatcher drops a *failed* call result without invoking
  /// the handler. Verified against Steam (appId 480): once the dispatcher has
  /// consumed such a call, `IsAPICallCompleted` reports `completed` with the
  /// failed flag set, so a poll turns that into an error instead of a hang.
  /// (`GetAPICallFailureReason` is no use: it says `InvalidHandle` for a call
  /// that is still pending too.)
  ///
  /// The returned future also fails when [dispose] runs first.
  Future<Uint8List> _await<T extends NativeType>(
    int call,
    UgcStructShape shape, {
    Duration? timeout = const Duration(seconds: 30),
  }) {
    if (_disposed) {
      return Future.error(
        const PlatformOperationException('The Steam Workshop was disposed.'),
      );
    }
    if (call == 0) {
      return Future.error(
        const PlatformOperationException('Steam refused the call.'),
      );
    }
    final completer = Completer<Uint8List>();
    final failedFlag = calloc<Bool>();
    Timer? poll;
    late final sw.CallResult<T> callResult;
    var cleaned = false;
    late final void Function(Object error) abort;
    void cleanup() {
      if (cleaned) return;
      cleaned = true;
      _pendingAborts.remove(abort);
      poll?.cancel();
      calloc.free(failedFlag);
      // The dispatcher iterates its handler set while calling us.
      scheduleMicrotask(
        () => _client.unregisterCallResult(callResult: callResult),
      );
    }

    abort = (Object error) {
      if (completer.isCompleted || cleaned) return;
      cleanup();
      completer.completeError(error);
    };
    _pendingAborts.add(abort);

    callResult = _client.registerCallResult<T>(
      asyncCallId: call,
      cb: (ptr, hasFailed) {
        if (completer.isCompleted) return;
        cleanup();
        if (hasFailed) {
          completer.completeError(
            const PlatformOperationException('Steam async call failed.'),
          );
        } else {
          completer.complete(
            Uint8List.fromList(ptr.cast<Uint8>().asTypedList(shape.size)),
          );
        }
      },
    );
    poll = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (completer.isCompleted || cleaned) return;
      final done = _client.steamUtils.isApiCallCompleted(call, failedFlag);
      if (done && failedFlag.value) {
        cleanup();
        completer.completeError(
          const PlatformOperationException('Steam async call failed.'),
        );
      }
    });
    var future = completer.future;
    if (timeout != null) {
      future = future.timeout(
        timeout,
        onTimeout: () {
          cleanup();
          throw const NetworkException('Steam async call timed out.');
        },
      );
    }
    return future;
  }

  // ─── Local state ──────────────────────────────────────────────────────

  @override
  List<int> subscribedItems({required bool includeLocallyDisabled}) {
    final n = _ugc.getNumSubscribedItems(includeLocallyDisabled);
    if (n == 0) return const [];
    final buf = calloc<UnsignedLongLong>(n);
    try {
      final got = _ugc.getSubscribedItems(buf, n, includeLocallyDisabled);
      return [for (var i = 0; i < got; i++) buf[i]];
    } finally {
      calloc.free(buf);
    }
  }

  @override
  int itemState(int id) => _ugc.getItemState(id);

  @override
  ({String folder, int sizeOnDisk, int timestamp})? installInfo(int id) {
    final size = calloc<UnsignedLongLong>();
    final folder = calloc<Uint8>(2048);
    final ts = calloc<UnsignedInt>();
    try {
      final ok = _ugc.getItemInstallInfo(
        id,
        size,
        folder.cast<Utf8>(),
        2048,
        ts,
      );
      if (!ok) return null;
      return (
        folder: folder.cast<Utf8>().toDartString(),
        sizeOnDisk: size.value,
        timestamp: ts.value,
      );
    } finally {
      calloc.free(size);
      calloc.free(folder);
      calloc.free(ts);
    }
  }

  @override
  ({int downloaded, int total})? downloadInfo(int id) {
    final dl = calloc<UnsignedLongLong>();
    final total = calloc<UnsignedLongLong>();
    try {
      if (!_ugc.getItemDownloadInfo(id, dl, total)) return null;
      return (downloaded: dl.value, total: total.value);
    } finally {
      calloc.free(dl);
      calloc.free(total);
    }
  }

  @override
  bool requestDownload(int id, {required bool highPriority}) =>
      _ugc.downloadItem(id, highPriority);

  @override
  List<int> downloadedItems() {
    const max = 4096;
    final buf = calloc<UnsignedLongLong>(max);
    try {
      final n = _ugc.getDownloadedItems(buf, max);
      return [for (var i = 0; i < n && i < max; i++) buf[i]];
    } finally {
      calloc.free(buf);
    }
  }

  @override
  bool setDisabledLocally(List<int> ids, {required bool disabled}) => _withIds(
    ids,
    (p) => _ugc.setItemsDisabledLocally(p, ids.length, disabled),
  );

  @override
  bool setLoadOrder(List<int> ids) =>
      _withIds(ids, (p) => _ugc.setSubscriptionsLoadOrder(p, ids.length));

  @override
  void suspendDownloads({required bool suspend}) =>
      _ugc.suspendDownloads(suspend);

  T _withIds<T>(List<int> ids, T Function(Pointer<UnsignedLongLong>) f) {
    final p = calloc<UnsignedLongLong>(ids.isEmpty ? 1 : ids.length);
    try {
      for (var i = 0; i < ids.length; i++) {
        p[i] = ids[i];
      }
      return f(p);
    } finally {
      calloc.free(p);
    }
  }

  // ─── Query ─────────────────────────────────────────────────────────────

  E _enum<E>(List<E> values, int Function(E) valueOf, int v, String what) =>
      values.firstWhere(
        (e) => valueOf(e) == v,
        orElse: () => throw ArgumentError.value(v, what, 'not in the SDK'),
      );

  @override
  Future<UgcQueryOutput> query(WorkshopQuery q, {List<int>? ids}) async {
    final app = q.appId ?? consumerAppId;
    final creator = q.creatorAppId ?? consumerAppId;
    final type = _enum<sw.EUgcMatchingUgcType>(
      sw.EUgcMatchingUgcType.values,
      (e) => e.value,
      q.contentType.value,
      'contentType',
    );
    int handle;
    if (ids != null) {
      handle = _withIds(
        ids,
        (p) => _ugc.createQueryUgcDetailsRequest(p, ids.length),
      );
    } else if (q.isUserQuery) {
      handle = _ugc.createQueryUserUgcRequest(
        q.userAccountId ?? localAccountId,
        _enum<sw.EUserUgcList>(
          sw.EUserUgcList.values,
          (e) => e.value,
          q.userList!.value,
          'userList',
        ),
        type,
        _enum<sw.EUserUgcListSortOrder>(
          sw.EUserUgcListSortOrder.values,
          (e) => e.value,
          q.userSort.value,
          'userSort',
        ),
        creator,
        app,
        q.page,
      );
    } else {
      handle = _ugc.createQueryAllUgcRequestPage(
        _enum<sw.EUgcQuery>(
          sw.EUgcQuery.values,
          (e) => e.value,
          q.sort.value,
          'sort',
        ),
        type,
        creator,
        app,
        q.page,
      );
    }
    if (handle == _invalidHandle || handle == 0) {
      throw const PlatformOperationException(
        'Steam rejected the Workshop query parameters.',
      );
    }
    // True while Steam may still own the request: after a timeout or a dispose
    // releasing the handle could free something Steam is about to use, so it
    // is left alone (Steam reclaims it on shutdown).
    var inFlight = false;
    try {
      _configureQuery(handle, q);
      inFlight = true;
      final raw = await _await<sw.SteamUgcQueryCompleted>(
        _ugc.sendQueryUgcRequest(handle),
        _queryCompleted,
      );
      inFlight = false;
      final result = _queryCompleted.read(raw, 1);
      if (result != 1) throw workshopErrorFor(result, 'The Workshop query');
      final count = _queryCompleted.read(raw, 2);
      final cursorAt = _queryCompleted.offset(5);
      var end = cursorAt;
      while (end < cursorAt + 256 && raw[end] != 0) {
        end++;
      }
      return UgcQueryOutput(
        items: _readItems(handle, count, q),
        totalMatching: _queryCompleted.read(raw, 3),
        cached: _queryCompleted.read(raw, 4) != 0,
        nextCursor: utf8.decode(
          raw.sublist(cursorAt, end),
          allowMalformed: true,
        ),
      );
    } finally {
      if (!inFlight && !_disposed) _ugc.releaseQueryUgcRequest(handle);
    }
  }

  void _configureQuery(int h, WorkshopQuery q) {
    _ugc.setReturnLongDescription(h, q.includeLongDescription);
    _ugc.setReturnMetadata(h, q.includeMetadata);
    _ugc.setReturnChildren(h, q.includeChildren);
    _ugc.setReturnAdditionalPreviews(h, q.includeAdditionalPreviews);
    _ugc.setReturnKeyValueTags(h, q.includeKeyValueTags);
    final days = q.playtimeStatsDays;
    if (days != null) _ugc.setReturnPlaytimeStats(h, days);
    final lang = q.language;
    if (lang != null) _withUtf8(lang, (p) => _ugc.setLanguage(h, p));
    final cache = q.allowCachedResponseFor;
    if (cache != null) _ugc.setAllowCachedResponse(h, cache.inSeconds);
    for (final t in q.requiredTags) {
      _withUtf8(t, (p) => _ugc.addRequiredTag(h, p));
    }
    for (final t in q.excludedTags) {
      _withUtf8(t, (p) => _ugc.addExcludedTag(h, p));
    }
    if (q.requiredTags.length > 1) _ugc.setMatchAnyTag(h, q.matchAnyTag);
    final text = q.searchText;
    if (text != null) _withUtf8(text, (p) => _ugc.setSearchText(h, p));
    final trend = q.trendDays;
    if (trend != null) _ugc.setRankedByTrendDays(h, trend);
    q.requiredKeyValueTags.forEach((k, v) {
      _withUtf8(
        k,
        (kp) => _withUtf8(v, (vp) => _ugc.addRequiredKeyValueTag(h, kp, vp)),
      );
    });
  }

  T _withUtf8<T>(String s, T Function(Pointer<Utf8>) f) {
    final p = s.toNativeUtf8();
    try {
      return f(p);
    } finally {
      calloc.free(p);
    }
  }

  List<WorkshopItem> _readItems(int h, int count, WorkshopQuery q) {
    final raw = calloc<Uint8>(16384);
    try {
      final items = <WorkshopItem>[];
      for (var i = 0; i < count; i++) {
        raw.asTypedList(16384).fillRange(0, 16384, 0);
        if (!_ugc.getQueryUgcResult(h, i, raw.cast<sw.SteamUgcDetails>())) {
          continue;
        }
        final d = decodeUgcDetails(
          Uint8List.fromList(raw.asTypedList(_detailsLayout.size)),
          _detailsLayout,
        );
        if (d.result != 1) continue; // deleted or not found
        items.add(_buildItem(h, i, d, q));
      }
      return items;
    } finally {
      calloc.free(raw);
    }
  }

  WorkshopItem _buildItem(int h, int i, UgcDetails d, WorkshopQuery q) {
    String? str(bool Function(Pointer<Utf8>, int) read, int size) {
      final buf = calloc<Uint8>(size);
      try {
        return read(buf.cast<Utf8>(), size)
            ? buf.cast<Utf8>().toDartString()
            : null;
      } finally {
        calloc.free(buf);
      }
    }

    final previewUrl = q.includePreviewUrl
        ? str((p, n) => _ugc.getQueryUgcPreviewUrl(h, i, p, n), 1024)
        : null;
    final metadata = q.includeMetadata
        ? str((p, n) => _ugc.getQueryUgcMetadata(h, i, p, n), 5001)
        : null;

    final children = <WorkshopItemId>[];
    if (q.includeChildren && d.numChildren > 0) {
      final buf = calloc<UnsignedLongLong>(d.numChildren);
      try {
        if (_ugc.getQueryUgcChildren(h, i, buf, d.numChildren)) {
          for (var c = 0; c < d.numChildren; c++) {
            children.add(WorkshopItemId(buf[c]));
          }
        }
      } finally {
        calloc.free(buf);
      }
    }

    final previews = <WorkshopPreview>[];
    if (q.includeAdditionalPreviews) {
      final n = _ugc.getQueryUgcNumAdditionalPreviews(h, i);
      final url = calloc<Uint8>(1024);
      final name = calloc<Uint8>(260);
      final type = calloc<Int32>();
      try {
        for (var p = 0; p < n; p++) {
          if (_ugc.getQueryUgcAdditionalPreview(
            h,
            i,
            p,
            url.cast<Utf8>(),
            1024,
            name.cast<Utf8>(),
            260,
            type,
          )) {
            final fileName = name.cast<Utf8>().toDartString();
            previews.add(
              WorkshopPreview(
                type: WorkshopPreviewType.fromValue(type.value),
                urlOrVideoId: url.cast<Utf8>().toDartString(),
                originalFileName: fileName.isEmpty ? null : fileName,
              ),
            );
          }
        }
      } finally {
        calloc.free(url);
        calloc.free(name);
        calloc.free(type);
      }
    }

    final kv = <MapEntry<String, String>>[];
    if (q.includeKeyValueTags) {
      final n = _ugc.getQueryUgcNumKeyValueTags(h, i);
      final k = calloc<Uint8>(256);
      final v = calloc<Uint8>(1024);
      try {
        for (var t = 0; t < n; t++) {
          if (_ugc.getQueryUgcKeyValueTag(
            h,
            i,
            t,
            k.cast<Utf8>(),
            256,
            v.cast<Utf8>(),
            1024,
          )) {
            kv.add(
              MapEntry(
                k.cast<Utf8>().toDartString(),
                v.cast<Utf8>().toDartString(),
              ),
            );
          }
        }
      } finally {
        calloc.free(k);
        calloc.free(v);
      }
    }

    final stats = <WorkshopStatistic, int>{};
    if (q.includeStatistics) {
      final out = calloc<UnsignedLongLong>();
      try {
        for (final s in WorkshopStatistic.values) {
          final swStat = _enum<sw.EItemStatistic>(
            sw.EItemStatistic.values,
            (e) => e.value,
            s.value,
            'statistic',
          );
          if (_ugc.getQueryUgcStatistic(h, i, swStat, out)) {
            stats[s] = out.value;
          }
        }
      } finally {
        calloc.free(out);
      }
    }

    final descriptors = <WorkshopContentDescriptor>[];
    final dbuf = calloc<Int32>(8);
    try {
      final n = _ugc.getQueryUgcContentDescriptors(h, i, dbuf, 8);
      for (var c = 0; c < n && c < 8; c++) {
        final desc = WorkshopContentDescriptor.fromValue(dbuf[c]);
        if (desc != null) descriptors.add(desc);
      }
    } finally {
      calloc.free(dbuf);
    }

    DateTime time(int s) =>
        DateTime.fromMillisecondsSinceEpoch(s * 1000, isUtc: true);
    return WorkshopItem(
      id: WorkshopItemId(d.publishedFileId),
      title: d.title,
      description: d.description,
      ownerSteamId: d.steamIdOwner,
      createdAt: time(d.timeCreated),
      updatedAt: time(d.timeUpdated),
      addedToUserListAt: d.timeAddedToUserList == 0
          ? null
          : time(d.timeAddedToUserList),
      visibility: WorkshopVisibility.fromValue(d.visibility),
      banned: d.banned,
      acceptedForUse: d.acceptedForUse,
      tags: d.tags.isEmpty ? const [] : d.tags.split(','),
      tagsTruncated: d.tagsTruncated,
      fileName: d.fileName,
      fileSize: d.fileSize,
      previewFileSize: d.previewFileSize,
      url: d.url,
      votesUp: d.votesUp,
      votesDown: d.votesDown,
      score: d.score,
      totalFilesSize: d.totalFilesSize,
      creatorAppId: d.creatorAppId,
      consumerAppId: d.consumerAppId,
      previewUrl: previewUrl == null || previewUrl.isEmpty ? null : previewUrl,
      metadata: metadata == null || metadata.isEmpty ? null : metadata,
      children: children,
      additionalPreviews: previews,
      keyValueTags: kv,
      statistics: stats,
      contentDescriptors: descriptors,
    );
  }

  // ─── Subscribe ─────────────────────────────────────────────────────────

  @override
  Future<int> subscribe(int id) async {
    final raw = await _await<sw.RemoteStorageSubscribePublishedFileResult>(
      _ugc.subscribeItem(id),
      _subscribeResult,
    );
    return _subscribeResult.read(raw, 0);
  }

  @override
  Future<int> unsubscribe(int id) async {
    final raw = await _await<sw.RemoteStorageUnsubscribePublishedFileResult>(
      _ugc.unsubscribeItem(id),
      _subscribeResult,
    );
    return _subscribeResult.read(raw, 0);
  }

  // ─── Publish ───────────────────────────────────────────────────────────

  @override
  Future<UgcPublishOutcome> createItem(WorkshopFileType type) async {
    final raw = await _await<sw.CreateItemResult>(
      _ugc.createItem(
        consumerAppId,
        _enum<sw.EWorkshopFileType>(
          sw.EWorkshopFileType.values,
          (e) => e.value,
          type.value,
          'type',
        ),
      ),
      _createResult,
    );
    return (
      result: _createResult.read(raw, 0),
      id: _createResult.read(raw, 1),
      legal: _createResult.read(raw, 2) != 0,
    );
  }

  @override
  Future<UgcPublishOutcome> submitItem(
    int id,
    WorkshopItemUpdate u,
    String? changeNote,
    void Function(WorkshopUploadProgress progress) onProgress,
  ) async {
    final handle = _ugc.startItemUpdate(consumerAppId, id);
    if (handle == _invalidHandle || handle == 0) {
      throw const PlatformOperationException(
        'Steam refused to start the update.',
      );
    }
    final allocations = <Pointer>[];
    Pointer<Utf8> s(String v) {
      final p = v.toNativeUtf8();
      allocations.add(p);
      return p;
    }

    void must(bool ok, String field) {
      if (!ok) {
        throw ArgumentError.value(field, 'update', 'Steam rejected this field');
      }
    }

    Timer? progressTimer;
    final processed = calloc<UnsignedLongLong>();
    final total = calloc<UnsignedLongLong>();
    try {
      if (u.title != null) {
        must(_ugc.setItemTitle(handle, s(u.title!)), 'title');
      }
      if (u.description != null) {
        must(_ugc.setItemDescription(handle, s(u.description!)), 'description');
      }
      if (u.language != null) {
        must(_ugc.setItemUpdateLanguage(handle, s(u.language!)), 'language');
      }
      if (u.metadata != null) {
        must(_ugc.setItemMetadata(handle, s(u.metadata!)), 'metadata');
      }
      if (u.visibility != null) {
        must(
          _ugc.setItemVisibility(
            handle,
            _enum<sw.ERemoteStoragePublishedFileVisibility>(
              sw.ERemoteStoragePublishedFileVisibility.values,
              (e) => e.value,
              u.visibility!.value,
              'visibility',
            ),
          ),
          'visibility',
        );
      }
      if (u.tags != null) {
        final arr = calloc<sw.SteamParamStringArray>();
        final strings = calloc<Pointer<Utf8>>(
          u.tags!.isEmpty ? 1 : u.tags!.length,
        );
        allocations
          ..add(arr)
          ..add(strings);
        for (var i = 0; i < u.tags!.length; i++) {
          strings[i] = s(u.tags![i]);
        }
        arr.ref
          ..strings = strings
          ..numStrings = u.tags!.length;
        must(_ugc.setItemTags(handle, arr, u.allowAdminTags), 'tags');
      }
      if (u.contentFolder != null) {
        final dir = Directory(u.contentFolder!).absolute;
        if (!dir.existsSync()) {
          throw ArgumentError.value(
            u.contentFolder,
            'contentFolder',
            'folder does not exist',
          );
        }
        must(_ugc.setItemContent(handle, s(dir.path)), 'contentFolder');
      }
      if (u.previewFile != null) {
        final file = File(u.previewFile!).absolute;
        if (!file.existsSync()) {
          throw ArgumentError.value(
            u.previewFile,
            'previewFile',
            'file does not exist',
          );
        }
        must(_ugc.setItemPreview(handle, s(file.path)), 'previewFile');
      }
      if (u.replaceKeyValueTags != null) {
        _ugc.removeAllItemKeyValueTags(handle);
        for (final e in u.replaceKeyValueTags!) {
          must(
            _ugc.addItemKeyValueTag(handle, s(e.key), s(e.value)),
            'keyValueTags',
          );
        }
      }
      for (final p in u.additionalPreviews) {
        if (p.type == WorkshopPreviewType.youTubeVideo) {
          must(
            _ugc.addItemPreviewVideo(handle, s(p.fileOrVideoId)),
            'additionalPreviews',
          );
        } else {
          final file = File(p.fileOrVideoId).absolute;
          if (!file.existsSync()) {
            throw ArgumentError.value(
              p.fileOrVideoId,
              'additionalPreviews',
              'file does not exist',
            );
          }
          must(
            _ugc.addItemPreviewFile(
              handle,
              s(file.path),
              _enum<sw.EItemPreviewType>(
                sw.EItemPreviewType.values,
                (e) => e.value,
                p.type.value,
                'preview type',
              ),
            ),
            'additionalPreviews',
          );
        }
      }
      for (final c in u.contentDescriptors) {
        must(
          _ugc.addContentDescriptor(
            handle,
            _enum<sw.EUgcContentDescriptorId>(
              sw.EUgcContentDescriptorId.values,
              (e) => e.value,
              c.value,
              'content descriptor',
            ),
          ),
          'contentDescriptors',
        );
      }

      final call = _ugc.submitItemUpdate(
        handle,
        changeNote == null ? nullptr : s(changeNote),
      );
      progressTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (_disposed) return;
        final status = _ugc.getItemUpdateProgress(handle, processed, total);
        onProgress(
          WorkshopUploadProgress(
            stage: WorkshopUploadStage.fromValue(status.value),
            bytesProcessed: processed.value,
            bytesTotal: total.value,
          ),
        );
      });
      // Submit cannot be cancelled and can take long: no timeout.
      final raw = await _await<sw.SubmitItemUpdateResult>(
        call,
        _submitResult,
        timeout: null,
      );
      return (
        result: _submitResult.read(raw, 0),
        id: _submitResult.read(raw, 2),
        legal: _submitResult.read(raw, 1) != 0,
      );
    } finally {
      progressTimer?.cancel();
      calloc.free(processed);
      calloc.free(total);
      for (final p in allocations) {
        calloc.free(p);
      }
    }
  }

  @override
  Future<int> deleteItem(int id) async {
    final raw = await _await<sw.DeleteItemResult>(
      _ugc.deleteItem(id),
      _deleteResult,
    );
    return _deleteResult.read(raw, 0);
  }

  // ─── Social, dependencies, playtime ───────────────────────────────────

  @override
  Future<int> setVote(int id, {required bool up}) async {
    final raw = await _await<sw.SetUserItemVoteResult>(
      _ugc.setUserItemVote(id, up),
      _setVoteResult,
    );
    return _setVoteResult.read(raw, 1);
  }

  @override
  Future<({int result, WorkshopVote vote})> getVote(int id) async {
    final raw = await _await<sw.GetUserItemVoteResult>(
      _ugc.getUserItemVote(id),
      _getVoteResult,
    );
    final up = _getVoteResult.read(raw, 2) != 0;
    final down = _getVoteResult.read(raw, 3) != 0;
    return (
      result: _getVoteResult.read(raw, 1),
      vote: up
          ? WorkshopVote.up
          : down
          ? WorkshopVote.down
          : WorkshopVote.none,
    );
  }

  @override
  Future<int> setFavorite(int id, {required bool add}) async {
    final call = add
        ? _ugc.addItemToFavorites(consumerAppId, id)
        : _ugc.removeItemFromFavorites(consumerAppId, id);
    final raw = await _await<sw.UserFavoriteItemsListChanged>(
      call,
      _favoriteResult,
    );
    return _favoriteResult.read(raw, 1);
  }

  @override
  Future<int> addDependency(int parent, int child) async {
    final raw = await _await<sw.AddUgcDependencyResult>(
      _ugc.addDependency(parent, child),
      _depResult,
    );
    return _depResult.read(raw, 0);
  }

  @override
  Future<int> removeDependency(int parent, int child) async {
    final raw = await _await<sw.RemoveUgcDependencyResult>(
      _ugc.removeDependency(parent, child),
      _depResult,
    );
    return _depResult.read(raw, 0);
  }

  @override
  Future<int> addAppDependency(int id, int appId) async {
    final raw = await _await<sw.AddAppDependencyResult>(
      _ugc.addAppDependency(id, appId),
      _appDepResult,
    );
    return _appDepResult.read(raw, 0);
  }

  @override
  Future<int> removeAppDependency(int id, int appId) async {
    final raw = await _await<sw.RemoveAppDependencyResult>(
      _ugc.removeAppDependency(id, appId),
      _appDepResult,
    );
    return _appDepResult.read(raw, 0);
  }

  @override
  Future<({int result, List<int> appIds})> appDependencies(int id) async {
    final raw = await _await<sw.GetAppDependenciesResult>(
      _ugc.getAppDependencies(id),
      _appDepsResult,
    );
    final d = ByteData.sublistView(raw);
    final base = _appDepsResult.offset(2);
    final n = _appDepsResult.read(raw, 3).clamp(0, 32);
    return (
      result: _appDepsResult.read(raw, 0),
      appIds: [
        for (var i = 0; i < n; i++) d.getUint32(base + i * 4, Endian.little),
      ],
    );
  }

  @override
  Future<int> startPlaytime(List<int> ids) async {
    final call = _withIds(
      ids,
      (p) => _ugc.startPlaytimeTracking(p, ids.length),
    );
    final raw = await _await<sw.StartPlaytimeTrackingResult>(
      call,
      _playtimeResult,
    );
    return _playtimeResult.read(raw, 0);
  }

  @override
  Future<int> stopPlaytime(List<int>? ids) async {
    final call = ids == null
        ? _ugc.stopPlaytimeTrackingForAllItems()
        : _withIds(ids, (p) => _ugc.stopPlaytimeTracking(p, ids.length));
    final raw = await _await<sw.StopPlaytimeTrackingResult>(
      call,
      _playtimeResult,
    );
    return _playtimeResult.read(raw, 0);
  }
}
