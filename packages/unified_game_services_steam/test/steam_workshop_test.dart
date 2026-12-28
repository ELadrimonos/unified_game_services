import 'dart:async';

import 'package:test/test.dart';
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';
import 'package:unified_game_services_steam/src/workshop/ugc_backend.dart';
import 'package:unified_game_services_steam/src/workshop/workshop_models.dart';
import 'package:unified_game_services_steam/src/workshop/steam_workshop.dart';
import 'package:unified_game_services_steam/src/workshop/workshop_errors.dart';
import 'package:unified_game_services_steam/src/workshop/workshop_validation.dart';

import 'fake_ugc_backend.dart';

const _id = WorkshopItemId(42);
const _install = (folder: '/w/42', sizeOnDisk: 10, timestamp: 1700000000);

void main() {
  late FakeUgcBackend fake;
  late SteamWorkshop service;

  setUp(() {
    fake = FakeUgcBackend();
    service = SteamWorkshop(fake);
  });

  group('local state', () {
    test('subscribed wraps ids', () {
      fake.subscribed = [1, 2];
      expect(service.getSubscribedItems(), [
        const WorkshopItemId(1),
        const WorkshopItemId(2),
      ]);
    });

    test('state flags', () {
      fake.states[42] = 1 | 4 | 8;
      final s = service.getItemState(_id);
      expect(s.isSubscribed, isTrue);
      expect(s.isInstalled, isTrue);
      expect(s.needsUpdate, isTrue);
      expect(s.isReadyToUse, isTrue);
      fake.states[42] = 1 | 4 | 16;
      expect(service.getItemState(_id).isReadyToUse, isFalse);
      expect(service.getItemState(const WorkshopItemId(7)).isNone, isTrue);
    });

    test('installInfo converts the timestamp to UTC', () {
      expect(service.getInstallInfo(_id), isNull);
      fake.installs[42] = _install;
      final info = service.getInstallInfo(_id)!;
      expect(info.folder, '/w/42');
      expect(info.updatedAt, DateTime.utc(2023, 11, 14, 22, 13, 20));
    });

    test('downloaded wraps ids', () {
      fake.installs[42] = _install;
      expect(service.getDownloadedItems(), [_id]);
    });

    test('downloaded reports a Steamworks library without the function', () {
      // What dart:ffi throws when a symbol lookup fails.
      final cause = ArgumentError('Failed to lookup symbol');
      fake.downloadedItemsError = cause;
      expect(
        service.getDownloadedItems,
        throwsA(
          isA<PlatformOperationException>()
              .having((e) => e.message, 'message', contains('too old'))
              .having((e) => e.cause, 'cause', same(cause)),
        ),
      );
    });
  });

  group('queries', () {
    test('page reports hasMore from the total', () async {
      fake.catalog = {for (var i = 1; i <= 3; i++) i: fakeItem(i)};
      fake.totalMatching = 120;
      final p = await service.queryItems(const WorkshopQuery(page: 1));
      expect(p.items, hasLength(3));
      expect(p.totalMatching, 120);
      expect(p.cachedResponse, isTrue);
      expect(p.hasMore, isTrue);
      expect(fake.lastQuery!.page, 1);
    });

    test('last page has no more', () async {
      fake.catalog = {1: fakeItem(1)};
      fake.totalMatching = 51;
      final p = await service.queryItems(const WorkshopQuery(page: 2));
      expect(p.hasMore, isFalse);
    });

    test('items chunks by 50, keeps order and drops unknown ids', () async {
      fake.catalog = {for (var i = 1; i <= 120; i++) i: fakeItem(i)}
        ..remove(60);
      final ids = [for (var i = 120; i >= 1; i--) WorkshopItemId(i)];
      final items = await service.getItems(ids);
      expect(fake.idChunks.map((c) => c.length), [50, 50, 20]);
      expect(items, hasLength(119));
      expect(items.first.id.value, 120);
      expect(items.any((i) => i.id.value == 60), isFalse);
    });

    test('items with no ids makes no call', () async {
      expect(await service.getItems(const []), isEmpty);
      expect(fake.idChunks, isEmpty);
    });

    test('items fetches a few chunks at a time, never all at once', () async {
      var active = 0;
      var peak = 0;
      fake.queryBehavior = (_, ids) async {
        peak = ++active > peak ? active : peak;
        // Later chunks answer first; the order must still hold.
        await Future<void>.delayed(Duration(milliseconds: 500 ~/ ids!.first));
        active--;
        return UgcQueryOutput(
          items: [for (final id in ids) fakeItem(id)],
          totalMatching: ids.length,
        );
      };
      final ids = [for (var i = 1; i <= 500; i++) WorkshopItemId(i)];
      final items = await service.getItems(ids);
      expect(items.map((i) => i.id), ids);
      expect(peak, 4);
    });

    test('items stops asking after a chunk fails', () async {
      var calls = 0;
      fake.queryBehavior = (_, _) async {
        calls++;
        throw const NetworkException('offline');
      };
      await expectLater(
        service.getItems([for (var i = 1; i <= 500; i++) WorkshopItemId(i)]),
        throwsA(isA<NetworkException>()),
      );
      expect(calls, lessThanOrEqualTo(4));
    });

    test('items asks for the full description, listings do not', () async {
      await service.getItems(const [_id]);
      expect(fake.lastQuery!.includeLongDescription, isTrue);
      await service.queryItems();
      expect(fake.lastQuery!.includeLongDescription, isFalse);
      await service.queryItems(
        const WorkshopQuery.user(list: WorkshopUserList.published),
      );
      expect(fake.lastQuery!.includeLongDescription, isFalse);
    });
  });

  group('queryAll', () {
    late List<int> pages;

    /// Serves [total] items in pages of 50, leaving out [missing].
    void serve(int total, {Set<int> missing = const {}}) {
      pages = [];
      fake.queryBehavior = (q, _) async {
        pages.add(q.page);
        final first = (q.page - 1) * 50 + 1;
        return UgcQueryOutput(
          items: [
            for (var i = first; i < first + 50 && i <= total; i++)
              if (!missing.contains(i)) fakeItem(i),
          ],
          totalMatching: total,
        );
      };
    }

    test('walks every page in order and keeps the query', () async {
      serve(120);
      final items = await service
          .queryAll(const WorkshopQuery(searchText: 'x'))
          .toList();
      expect(items.map((i) => i.id.value), [for (var i = 1; i <= 120; i++) i]);
      expect(pages, [1, 2, 3]);
      expect(fake.lastQuery!.searchText, 'x');
    });

    test('asks only for the pages it needs', () async {
      serve(500);
      expect(await service.queryAll().take(60).length, 60);
      expect(pages, [1, 2]);
      serve(500);
      expect(await service.queryAll().take(50).length, 50);
      expect(pages, [1]);
    });

    test('starts at the page of the query', () async {
      serve(120);
      expect(await service.queryAll(const WorkshopQuery(page: 3)).length, 20);
      expect(pages, [3]);
    });

    test('a page of deleted items does not end the listing', () async {
      serve(120, missing: {for (var i = 51; i <= 100; i++) i});
      expect(await service.queryAll().length, 70);
      expect(pages, [1, 2, 3]);
    });

    test('skips items repeated because the ranking moved', () async {
      fake.queryBehavior = (q, _) async => UgcQueryOutput(
        items: [for (var i = 1; i <= 50; i++) fakeItem((q.page - 1) * 49 + i)],
        totalMatching: 100,
      );
      final ids = await service.queryAll().map((i) => i.id).toList();
      expect(ids, hasLength(99));
      expect(ids.toSet(), hasLength(99));
    });

    test('errors reach the listener', () {
      fake.queryBehavior = (_, _) async =>
          throw const NetworkException('offline');
      expect(service.queryAll(), emitsError(isA<NetworkException>()));
    });
  });

  group('subscribe', () {
    test('maps a failing EResult to WorkshopException', () async {
      fake.nextResult = 9;
      await expectLater(
        service.subscribe(_id),
        throwsA(
          isA<WorkshopException>()
              .having((e) => e.eresult, 'eresult', 9)
              .having((e) => e.isNotFound, 'isNotFound', isTrue),
        ),
      );
    });

    test('maps connectivity results to NetworkException', () async {
      for (final r in [3, 16, 20]) {
        fake.nextResult = r;
        await expectLater(
          service.unsubscribe(_id),
          throwsA(isA<NetworkException>()),
        );
      }
    });

    test('success completes', () async {
      await service.subscribe(_id);
      expect(fake.calls, ['subscribe 42']);
    });
  });

  group('download', () {
    test('returns at once when installed and current', () async {
      fake.states[42] = 1 | 4;
      fake.installs[42] = _install;
      final info = await service.download(_id);
      expect(info.folder, '/w/42');
      expect(fake.calls, isEmpty);
    });

    test('waits for the finished event', () async {
      fake.states[42] = 1 | 8;
      fake.onRequestDownload = (_) {
        fake.installs[42] = _install;
        scheduleMicrotask(
          () => fake.controller.add(
            const WorkshopDownloadFinished(_id, success: true, result: 1),
          ),
        );
      };
      final info = await service.download(_id, highPriority: false);
      expect(info.sizeOnDisk, 10);
      expect(fake.calls, ['download 42 false']);
    });

    test('ignores finished events of other items', () async {
      fake.states[42] = 1 | 8;
      fake.onRequestDownload = (_) {
        fake.installs[42] = _install;
        scheduleMicrotask(() {
          fake.controller
            ..add(
              const WorkshopDownloadFinished(WorkshopItemId(7), success: true),
            )
            ..add(const WorkshopDownloadFinished(_id, success: true));
        });
      };
      expect((await service.download(_id)).folder, '/w/42');
    });

    test('a failed download throws with the result code', () async {
      fake.states[42] = 1 | 8;
      fake.onRequestDownload = (_) => scheduleMicrotask(
        () => fake.controller.add(
          const WorkshopDownloadFinished(_id, success: false, result: 25),
        ),
      );
      await expectLater(
        service.download(_id),
        throwsA(
          isA<WorkshopException>().having(
            (e) => e.isLimitExceeded,
            'limit',
            isTrue,
          ),
        ),
      );
    });

    test('falls back to polling the state when the event is missed', () async {
      fake.states[42] = 1 | 8;
      fake.onRequestDownload = (_) {
        Timer(const Duration(milliseconds: 100), () {
          fake.states[42] = 1 | 4;
          fake.installs[42] = _install;
        });
      };
      expect((await service.download(_id)).folder, '/w/42');
    });

    test('refused request throws', () async {
      fake.states[42] = 8;
      fake.downloadAccepted = false;
      await expectLater(
        service.download(_id),
        throwsA(isA<PlatformOperationException>()),
      );
    });

    test('times out with a NetworkException, not a TimeoutException', () async {
      fake.states[42] = 1 | 8;
      await expectLater(
        service.download(_id, timeout: const Duration(milliseconds: 200)),
        throwsA(
          isA<NetworkException>().having(
            (e) => e.message,
            'message',
            contains('keeps downloading'),
          ),
        ),
      );
      expect(fake.controller.hasListener, isFalse, reason: 'listener released');
    });

    test('fails instead of hanging when disposed while waiting', () async {
      fake.states[42] = 1 | 8;
      fake.onRequestDownload = (_) => scheduleMicrotask(() => fake.dispose());
      await expectLater(
        service.download(_id),
        throwsA(
          isA<PlatformOperationException>().having(
            (e) => e.message,
            'message',
            contains('disposed'),
          ),
        ),
      );
    });

    test('the poll never touches a disposed backend', () async {
      fake.states[42] = 1 | 8;
      // Mark disposed without closing the stream: only the poll can notice.
      fake.onRequestDownload = (_) => fake.disposed = true;
      await expectLater(
        service.download(_id),
        throwsA(isA<PlatformOperationException>()),
      );
    });

    test('a refused request cancels the listener', () async {
      fake.states[42] = 8;
      fake.downloadAccepted = false;
      await expectLater(
        service.download(_id),
        throwsA(isA<PlatformOperationException>()),
      );
      expect(fake.controller.hasListener, isFalse);
    });

    test('a failed download cancels the listener', () async {
      fake.states[42] = 1 | 8;
      fake.onRequestDownload = (_) => fake.controller.add(
        const WorkshopDownloadFinished(_id, success: false, result: 2),
      );
      await expectLater(
        service.download(_id),
        throwsA(isA<WorkshopException>()),
      );
      expect(fake.controller.hasListener, isFalse);
    });

    test('progress', () {
      expect(service.getDownloadProgress(_id), isNull);
      fake.downloads[42] = (downloaded: 50, total: 200);
      fake.states[42] = 1 | 16;
      final p = service.getDownloadProgress(_id)!;
      expect(p.fraction, 0.25);
      expect(p.state.isDownloading, isTrue);
      fake.downloads[42] = (downloaded: 0, total: 0);
      expect(service.getDownloadProgress(_id)!.fraction, isNull);
    });

    test('watchDownload ends when the download ends', () async {
      fake.states[42] = 1 | 16;
      fake.downloads[42] = (downloaded: 1, total: 4);
      var tick = 0;
      final seen = <int>[];
      final sub = service
          .watchDownload(_id, interval: const Duration(milliseconds: 20))
          .listen((p) {
            seen.add(p.bytesDownloaded);
            tick++;
            fake.downloads[42] = (downloaded: tick + 1, total: 4);
            if (tick == 3) fake.states[42] = 1 | 4;
          });
      await sub.asFuture<void>();
      expect(seen, [1, 2, 3]);
    });

    test('watchDownload ends when the backend is disposed', () async {
      fake.states[42] = 1 | 16;
      fake.downloads[42] = (downloaded: 1, total: 4);
      final done = service
          .watchDownload(_id, interval: const Duration(milliseconds: 10))
          .toList();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      fake.dispose();
      expect(await done.timeout(const Duration(seconds: 2)), isNotEmpty);
    });

    test('watchDownload on an idle item completes without events', () async {
      final seen = await service
          .watchDownload(_id, interval: const Duration(milliseconds: 5))
          .toList();
      expect(seen, isEmpty);
    });
  });

  group('publish', () {
    test('create maps the result', () async {
      fake.publishOutcome = (result: 1, id: 777, legal: true);
      final r = await service.create(type: WorkshopFileType.collection);
      expect(r.id.value, 777);
      expect(r.needsLegalAgreement, isTrue);
      expect(
        r.legalAgreementUri.toString(),
        'steam://url/CommunityFilePage/777',
      );
      expect(fake.calls, ['create collection']);
    });

    test('publish creates then submits and merges the legal flag', () async {
      fake.publishOutcome = (result: 1, id: 5, legal: true);
      WorkshopItemId? created;
      final r = await service.publish(
        const WorkshopItemUpdate(title: 'Hi'),
        changeNote: 'v1',
        onCreated: (id) => created = id,
      );
      expect(created!.value, 5);
      expect(r.id.value, 5);
      expect(r.needsLegalAgreement, isTrue);
      expect(fake.calls, ['create community', 'submit 5 note=v1 title=Hi']);
    });

    test('a failing submit still reports the created id', () async {
      fake.publishOutcome = (result: 1, id: 5, legal: false);
      fake.submitBehavior = (_) async => (result: 25, id: 5, legal: false);
      WorkshopItemId? created;
      await expectLater(
        service.publish(
          const WorkshopItemUpdate(),
          onCreated: (id) => created = id,
        ),
        throwsA(isA<WorkshopException>()),
      );
      expect(created!.value, 5);
    });

    test('a failing create throws and never submits', () async {
      fake.publishOutcome = (result: 15, id: 0, legal: false);
      await expectLater(
        service.publish(const WorkshopItemUpdate()),
        throwsA(isA<WorkshopException>()),
      );
      expect(fake.calls.where((c) => c.startsWith('submit')), isEmpty);
    });

    test('progress is forwarded', () async {
      final seen = <WorkshopUploadStage>[];
      fake.submitBehavior = (report) async {
        report(
          const WorkshopUploadProgress(
            stage: WorkshopUploadStage.uploadingContent,
            bytesProcessed: 5,
            bytesTotal: 10,
          ),
        );
        return (result: 1, id: 9, legal: false);
      };
      await service.submit(
        const WorkshopItemId(9),
        const WorkshopItemUpdate(),
        onProgress: (p) => seen.add(p.stage),
      );
      expect(seen, [WorkshopUploadStage.uploadingContent]);
    });

    test('an onProgress that throws does not break the upload', () async {
      fake.submitBehavior = (report) async {
        report(
          const WorkshopUploadProgress(
            stage: WorkshopUploadStage.uploadingContent,
            bytesProcessed: 1,
            bytesTotal: 2,
          ),
        );
        return (result: 1, id: 9, legal: false);
      };
      final r = await service.submit(
        const WorkshopItemId(9),
        const WorkshopItemUpdate(),
        onProgress: (_) => throw StateError('listener bug'),
      );
      expect(r.id.value, 9);
    });

    test('an upload with no progress is reported as stalled', () async {
      final never = Completer<UgcPublishOutcome>();
      fake.submitBehavior = (_) => never.future;
      await expectLater(
        service.submit(
          const WorkshopItemId(9),
          const WorkshopItemUpdate(),
          uploadStallTimeout: const Duration(milliseconds: 200),
        ),
        throwsA(
          isA<NetworkException>().having(
            (e) => e.message,
            'message',
            contains('made no progress'),
          ),
        ),
      );
      // The upload cannot be cancelled: its late failure must not escape.
      never.completeError(StateError('late'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });

    test('a slow upload that keeps progressing is not stalled', () async {
      fake.submitBehavior = (report) async {
        for (var i = 1; i <= 8; i++) {
          report(
            WorkshopUploadProgress(
              stage: WorkshopUploadStage.uploadingContent,
              bytesProcessed: i,
              bytesTotal: 8,
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
        return (result: 1, id: 9, legal: false);
      };
      // 480 ms in total, but no 200 ms window without a change.
      final r = await service.submit(
        const WorkshopItemId(9),
        const WorkshopItemUpdate(),
        uploadStallTimeout: const Duration(milliseconds: 200),
      );
      expect(r.id.value, 9);
    });

    test('a null uploadStallTimeout never gives up', () async {
      fake.submitBehavior = (_) async {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        return (result: 1, id: 9, legal: false);
      };
      final r = await service.submit(
        const WorkshopItemId(9),
        const WorkshopItemUpdate(),
        uploadStallTimeout: null,
      );
      expect(r.id.value, 9);
    });

    test('publish forwards the stall timeout', () async {
      fake.publishOutcome = (result: 1, id: 5, legal: false);
      final never = Completer<UgcPublishOutcome>();
      fake.submitBehavior = (_) => never.future;
      await expectLater(
        service.publish(
          const WorkshopItemUpdate(),
          uploadStallTimeout: const Duration(milliseconds: 150),
        ),
        throwsA(isA<NetworkException>()),
      );
    });

    test('validation runs before any call', () async {
      final longTitle = 'x' * 129;
      await expectLater(
        service.publish(WorkshopItemUpdate(title: longTitle)),
        throwsArgumentError,
      );
      expect(fake.calls, isEmpty);
    });

    test('limits', () {
      validateWorkshopUpdate(
        WorkshopItemUpdate(title: 'x' * 128, description: 'd' * 8000),
      );
      expect(
        () =>
            validateWorkshopUpdate(WorkshopItemUpdate(description: 'd' * 8001)),
        throwsArgumentError,
      );
      // 5001 bytes: 2501 two-byte characters.
      expect(
        () => validateWorkshopUpdate(WorkshopItemUpdate(metadata: 'é' * 2501)),
        throwsArgumentError,
      );
      validateWorkshopUpdate(WorkshopItemUpdate(metadata: 'é' * 2500));
      expect(
        () => validateWorkshopUpdate(const WorkshopItemUpdate(tags: ['a,b'])),
        throwsArgumentError,
      );
      expect(
        () => validateWorkshopUpdate(const WorkshopItemUpdate(tags: [''])),
        throwsArgumentError,
      );
    });

    test('title length counts characters, not UTF-16 units', () {
      validateWorkshopUpdate(WorkshopItemUpdate(title: '😀' * 128));
    });

    test('delete', () async {
      await service.delete(_id);
      expect(fake.calls, ['delete 42']);
    });
  });

  group('extended', () {
    test('vote, favorite, dependencies, playtime, local management', () async {
      await service.vote(_id, up: true);
      expect(await service.getVote(_id), WorkshopVote.up);
      await service.unfavorite(_id);
      await service.addDependency(_id, const WorkshopItemId(1));
      await service.removeDependency(_id, const WorkshopItemId(1));
      await service.addAppDependency(_id, 570);
      await service.removeAppDependency(_id, 570);
      expect(await service.getAppDependencies(_id), [480, 570]);
      await service.startPlaytimeTracking([_id]);
      await service.stopPlaytimeTracking();
      await service.stopPlaytimeTracking(const []);
      await service.startPlaytimeTracking(const []);
      service.setItemsDisabledLocally([_id], disabled: true);
      service.setSubscriptionsLoadOrder([_id]);
      service.pauseDownloads();
      service.resumeDownloads();
      expect(fake.calls, [
        'vote 42 true',
        'favorite 42 false',
        'dep+ 42 1',
        'dep- 42 1',
        'appdep+ 42 570',
        'appdep- 42 570',
        'play+ [42]',
        'play- null',
        'disable [42] true',
        'order [42]',
        'suspend true',
        'suspend false',
      ]);
    });

    test('local changes throw when Steam refuses them', () {
      fake.localChangeAccepted = false;
      final refused = throwsA(isA<PlatformOperationException>());
      expect(
        () => service.setItemsDisabledLocally([_id], disabled: true),
        refused,
      );
      expect(() => service.setSubscriptionsLoadOrder([_id]), refused);
    });

    test('failures map through the same error table', () async {
      fake.nextResult = 24;
      await expectLater(
        service.vote(_id, up: true),
        throwsA(
          isA<WorkshopException>().having(
            (e) => e.isAccessDenied,
            'denied',
            isTrue,
          ),
        ),
      );
    });
  });

  group('models', () {
    test('WorkshopItemId.parse', () {
      expect(WorkshopItemId.parse('3825624014').value, 3825624014);
      expect(() => WorkshopItemId.parse('abc'), throwsFormatException);
      expect(() => WorkshopItemId.parse('0'), throwsFormatException);
      expect(const WorkshopItemId(5).communityUri.toString(), contains('id=5'));
    });

    test('enum value lookups', () {
      expect(WorkshopVisibility.fromValue(99), WorkshopVisibility.private);
      expect(WorkshopVisibility.fromValue(0), WorkshopVisibility.public);
      expect(
        WorkshopUploadStage.fromValue(3),
        WorkshopUploadStage.uploadingContent,
      );
      expect(WorkshopUploadStage.fromValue(99), WorkshopUploadStage.invalid);
      expect(
        WorkshopContentDescriptor.fromValue(5),
        WorkshopContentDescriptor.anyMatureContent,
      );
      expect(WorkshopContentDescriptor.fromValue(99), isNull);
    });

    test('query copyWith changes only what is given', () {
      const q = WorkshopQuery.user(
        list: WorkshopUserList.favorited,
        accountId: 9,
        requiredTags: ['a'],
        includeMetadata: true,
      );
      final next = q.copyWith(page: 2);
      expect(next.page, 2);
      expect(next.userList, WorkshopUserList.favorited);
      expect(next.userAccountId, 9);
      expect(next.requiredTags, ['a']);
      expect(next.includeMetadata, isTrue);
      expect(q.copyWith().page, 1);
    });

    test('user query constructor', () {
      const q = WorkshopQuery.user(list: WorkshopUserList.favorited, page: 2);
      expect(q.isUserQuery, isTrue);
      expect(q.page, 2);
      expect(const WorkshopQuery().isUserQuery, isFalse);
    });

    test('workshopErrorFor', () {
      expect(workshopErrorFor(3, 'x'), isA<NetworkException>());
      expect(workshopErrorFor(2, 'x'), isA<WorkshopException>());
      expect(
        (workshopErrorFor(77, 'x') as WorkshopException).message,
        contains('77'),
      );
    });
  });
}
