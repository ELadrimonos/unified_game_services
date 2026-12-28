import 'dart:async';

import 'package:unified_game_services_steam/src/workshop/ugc_backend.dart';
import 'package:unified_game_services_steam/src/workshop/workshop_models.dart';

/// In-memory [UgcBackend] for tests: no Steam needed.
class FakeUgcBackend implements UgcBackend {
  @override
  int consumerAppId = 480;
  @override
  int localAccountId = 1234;

  final StreamController<WorkshopEvent> controller =
      StreamController<WorkshopEvent>.broadcast(sync: true);
  @override
  Stream<WorkshopEvent> get events => controller.stream;

  final List<String> calls = [];

  // Configurable state.
  List<int> subscribed = [];
  final Map<int, int> states = {};
  final Map<int, ({String folder, int sizeOnDisk, int timestamp})> installs =
      {};
  final Map<int, ({int downloaded, int total})> downloads = {};
  bool downloadAccepted = true;
  bool localChangeAccepted = true;
  Error? downloadedItemsError;
  Map<int, WorkshopItem> catalog = {};
  int totalMatching = 0;
  int nextResult = 1;
  UgcPublishOutcome publishOutcome = (result: 1, id: 100, legal: false);
  void Function(int id)? onRequestDownload;
  WorkshopQuery? lastQuery;

  /// Replaces the default answer of [query].
  Future<UgcQueryOutput> Function(WorkshopQuery query, List<int>? ids)?
  queryBehavior;
  List<List<int>> idChunks = [];
  Future<UgcPublishOutcome> Function(void Function(WorkshopUploadProgress))?
  submitBehavior;

  @override
  List<int> subscribedItems({required bool includeLocallyDisabled}) =>
      subscribed;

  @override
  int itemState(int id) => states[id] ?? 0;

  @override
  ({String folder, int sizeOnDisk, int timestamp})? installInfo(int id) =>
      installs[id];

  @override
  ({int downloaded, int total})? downloadInfo(int id) => downloads[id];

  @override
  bool requestDownload(int id, {required bool highPriority}) {
    calls.add('download $id $highPriority');
    onRequestDownload?.call(id);
    return downloadAccepted;
  }

  @override
  Future<UgcQueryOutput> query(WorkshopQuery query, {List<int>? ids}) async {
    lastQuery = query;
    if (queryBehavior case final behavior?) return behavior(query, ids);
    if (ids != null) {
      idChunks.add(ids);
      return UgcQueryOutput(
        items: [for (final id in ids) ?catalog[id]],
        totalMatching: ids.length,
      );
    }
    return UgcQueryOutput(
      items: catalog.values.take(50).toList(),
      totalMatching: totalMatching,
      cached: true,
    );
  }

  int _r() => nextResult;

  @override
  Future<int> subscribe(int id) async {
    calls.add('subscribe $id');
    return _r();
  }

  @override
  Future<int> unsubscribe(int id) async {
    calls.add('unsubscribe $id');
    return _r();
  }

  @override
  Future<UgcPublishOutcome> createItem(WorkshopFileType type) async {
    calls.add('create ${type.name}');
    return publishOutcome;
  }

  @override
  Future<UgcPublishOutcome> submitItem(
    int id,
    WorkshopItemUpdate update,
    String? changeNote,
    void Function(WorkshopUploadProgress progress) onProgress,
  ) async {
    calls.add('submit $id note=$changeNote title=${update.title}');
    final b = submitBehavior;
    if (b != null) return b(onProgress);
    return (result: _r(), id: id, legal: publishOutcome.legal);
  }

  @override
  Future<int> deleteItem(int id) async {
    calls.add('delete $id');
    return _r();
  }

  @override
  Future<int> setVote(int id, {required bool up}) async {
    calls.add('vote $id $up');
    return _r();
  }

  @override
  Future<({int result, WorkshopVote vote})> getVote(int id) async =>
      (result: _r(), vote: WorkshopVote.up);

  @override
  Future<int> setFavorite(int id, {required bool add}) async {
    calls.add('favorite $id $add');
    return _r();
  }

  @override
  Future<int> addDependency(int parent, int child) async {
    calls.add('dep+ $parent $child');
    return _r();
  }

  @override
  Future<int> removeDependency(int parent, int child) async {
    calls.add('dep- $parent $child');
    return _r();
  }

  @override
  Future<int> addAppDependency(int id, int appId) async {
    calls.add('appdep+ $id $appId');
    return _r();
  }

  @override
  Future<int> removeAppDependency(int id, int appId) async {
    calls.add('appdep- $id $appId');
    return _r();
  }

  @override
  Future<({int result, List<int> appIds})> appDependencies(int id) async =>
      (result: _r(), appIds: [480, 570]);

  @override
  Future<int> startPlaytime(List<int> ids) async {
    calls.add('play+ $ids');
    return _r();
  }

  @override
  Future<int> stopPlaytime(List<int>? ids) async {
    calls.add('play- $ids');
    return _r();
  }

  @override
  bool setDisabledLocally(List<int> ids, {required bool disabled}) {
    calls.add('disable $ids $disabled');
    return localChangeAccepted;
  }

  @override
  bool setLoadOrder(List<int> ids) {
    calls.add('order $ids');
    return localChangeAccepted;
  }

  @override
  void suspendDownloads({required bool suspend}) =>
      calls.add('suspend $suspend');

  @override
  List<int> downloadedItems() {
    if (downloadedItemsError case final e?) throw e;
    return installs.keys.toList();
  }

  bool disposed = false;
  @override
  bool get isDisposed => disposed;

  @override
  void dispose() {
    if (disposed) return;
    disposed = true;
    controller.close();
  }
}

WorkshopItem fakeItem(int id, {String title = 't'}) => WorkshopItem(
  id: WorkshopItemId(id),
  title: title,
  description: '',
  ownerSteamId: 1,
  createdAt: DateTime.utc(2024),
  updatedAt: DateTime.utc(2024),
  visibility: WorkshopVisibility.public,
  tags: const [],
  fileSize: 0,
  previewFileSize: 0,
  votesUp: 0,
  votesDown: 0,
  score: 0,
  creatorAppId: 480,
  consumerAppId: 480,
);
