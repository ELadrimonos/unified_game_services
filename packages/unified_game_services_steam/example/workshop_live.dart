// Live Steam Workshop check against a real Steam client (appId 480 by default).
//
//   STEAM_LIVE=1 dart run example/workshop_live.dart [--publish] [--app 480]
//
// Needs the Steam client running and logged in, libsteam_api next to the
// executable (or on LD_LIBRARY_PATH) and `steam_appid.txt` (or the
// `SteamAppId` environment variable).
//
// Always: queries, details, and a subscribe/download/unsubscribe round trip on
// one small public item (your account is subscribed to it for a few seconds).
// With --publish it also creates a PRIVATE item, uploads a file, reads it back,
// favorites and unfavorites it, then DELETES it. Do not use --publish on an app
// whose Workshop you do not own.
import 'dart:io';

import 'package:unified_game_services_steam/unified_game_services_steam.dart';

Future<void> main(List<String> args) async {
  if (Platform.environment['STEAM_LIVE'] != '1') {
    stderr.writeln('Set STEAM_LIVE=1 to run against a real Steam client.');
    exit(2);
  }
  final publish = args.contains('--publish');
  final appIdIdx = args.indexOf('--app');
  final appId = appIdIdx >= 0 ? int.parse(args[appIdIdx + 1]) : 480;
  final steam = SteamProvider(appId: appId);
  var failures = 0;

  Future<T?> step<T>(String name, Future<T> Function() body) async {
    try {
      final r = await body();
      print('ok    $name${r == null ? '' : ' -> $r'}');
      return r;
    } catch (e) {
      failures++;
      print('FAIL  $name -> $e');
      return null;
    }
  }

  await step('sign in', () async => (await steam.signIn())?.displayName);

  print('subscribed now: ${steam.workshop.getSubscribedItems()}');
  final events = <String>[];
  final sub = steam.workshop.events.listen(
    (e) => events.add(e.runtimeType.toString()),
  );

  final page = await step(
    'query page 1',
    () =>
        steam.workshop.queryItems(const WorkshopQuery(includeStatistics: true)),
  );
  if (page != null) {
    final first = page.items.first;
    print(
      '      ${page.items.length} items of ${page.totalMatching}, '
      'hasMore=${page.hasMore}, first="${first.title}" '
      'owner=${first.ownerSteamId} score=${first.score} '
      'tags=${first.tags} previewUrl=${first.previewUrl != null} '
      'stats=${first.statistics.length}',
    );
    await step('details of 3 ids', () async {
      final items = await steam.workshop.getItems([
        for (final i in page.items.take(3)) i.id,
      ]);
      return items.map((i) => i.title).toList();
    });
  }
  await step('stream 120 items across pages', () async {
    final items = await steam.workshop.queryAll().take(120).toList();
    if (items.length != 120) throw StateError('got ${items.length}');
    return '${items.length} items';
  });
  await step('text search "minecraft"', () async {
    final p = await steam.workshop.queryItems(
      const WorkshopQuery(
        sort: WorkshopSort.rankedByTextSearch,
        searchText: 'minecraft',
      ),
    );
    if (p.totalMatching == 0) throw StateError('search found nothing');
    return '${p.totalMatching} matches';
  });
  await step('my favorites (user query)', () async {
    final p = await steam.workshop.queryItems(
      const WorkshopQuery.user(list: WorkshopUserList.favorited),
    );
    return '${p.items.length} items';
  });

  if (page != null && page.items.isNotEmpty) {
    final smallest =
        ([...page.items]..sort((a, b) => a.fileSize.compareTo(b.fileSize)))
            .firstWhere((i) => i.fileSize > 0, orElse: () => page.items.first);
    final id = smallest.id;
    print(
      'round trip on ${id.value} "${smallest.title}" (${smallest.fileSize} bytes)',
    );
    final wasSubscribed = steam.workshop.getItemState(id).isSubscribed;
    await step('subscribe', () => steam.workshop.subscribe(id));
    await step('download', () async {
      final info = await steam.workshop.download(id);
      return '${info.folder} (${info.sizeOnDisk} bytes)';
    });
    print('      state=${steam.workshop.getItemState(id)}');
    await step(
      'listed as downloaded',
      () async => steam.workshop.getDownloadedItems().contains(id),
    );
    if (!wasSubscribed) {
      await step('unsubscribe', () => steam.workshop.unsubscribe(id));
    }
  }

  if (publish) {
    final dir = Directory.systemTemp.createTempSync('workshop_live_');
    File('${dir.path}/hello.txt').writeAsStringSync('hello workshop');
    WorkshopItemId? created;
    final result = await step('publish (private)', () async {
      final r = await steam.workshop.publish(
        WorkshopItemUpdate(
          title: 'unified_game_services live test',
          description: 'Created by an automated check; safe to delete.',
          visibility: WorkshopVisibility.private,
          tags: const ['test'],
          contentFolder: dir.path,
          metadata: 'm',
          replaceKeyValueTags: const [MapEntry('k', 'v')],
        ),
        changeNote: 'initial',
        onCreated: (id) => created = id,
        onProgress: (p) => stdout.write('.'),
      );
      return 'id=${r.id.value} legal=${r.needsLegalAgreement}';
    });
    print('');
    if (created != null && result == null) {
      // The item exists even though the upload failed: do not leave it behind.
      final id = created!;
      await step(
        'delete half-published item ${id.value}',
        () => steam.workshop.delete(id),
      );
    }
    if (created != null && result != null) {
      final id = created!;
      await step('read back', () async {
        final items = await steam.workshop.getItems(
          [id],
          query: const WorkshopQuery(
            includeMetadata: true,
            includeKeyValueTags: true,
          ),
        );
        final i = items.single;
        return '"${i.title}" vis=${i.visibility} tags=${i.tags} meta=${i.metadata} '
            'kv=${i.keyValueTags.map((e) => '${e.key}=${e.value}').toList()} '
            'fileSize=${i.fileSize}';
      });
      await step('update title', () async {
        final r = await steam.workshop.submit(
          id,
          const WorkshopItemUpdate(title: 'unified_game_services live test v2'),
          changeNote: 'rename',
        );
        return r.id.value;
      });
      await step('favorite', () => steam.workshop.favorite(id));
      await step('unfavorite', () => steam.workshop.unfavorite(id));
      await step('vote', () => steam.workshop.getVote(id));
      await step('playtime start/stop', () async {
        await steam.workshop.startPlaytimeTracking([id]);
        await steam.workshop.stopPlaytimeTracking([id]);
      });
      await step('app dependency add/read/remove', () async {
        // An app cannot depend on itself, so use another one (Half-Life 2).
        const other = 220;
        await steam.workshop.addAppDependency(id, other);
        final deps = await steam.workshop.getAppDependencies(id);
        await steam.workshop.removeAppDependency(id, other);
        return deps;
      });
      await step('delete', () => steam.workshop.delete(id));
      await step('gone after delete', () async {
        final items = await steam.workshop.getItems([id]);
        return 'found=${items.length}';
      });
    }
    dir.deleteSync(recursive: true);
  }

  await Future<void>.delayed(const Duration(seconds: 1));
  print('events seen: $events');
  await sub.cancel();
  await steam.dispose();
  print(failures == 0 ? 'ALL OK' : '$failures step(s) failed');
  exit(failures == 0 ? 0 : 1);
}
