#!/usr/bin/env dart

// Interactive REAL integration playground for the Steam provider, using the
// Spacewar test app (appId 480).
//
// Run:  dart run example/interactive_login.dart
//
// Requirements (see example/README.md):
//   - The Steam client running and logged in.
//   - The Steamworks native lib beside the executable (steam_api64.dll /
//     libsteam_api.so / libsteam_api.dylib). `melos run steam:gen` copies it.
//   - A steam_appid.txt containing 480 in the working directory (or rely on the
//     APP_ID passed below).
//
// Options 21-26 exercise the Steam Workshop (ISteamUGC). 25 and 26 write to the
// real Workshop of the app: publish private items and delete them afterwards.
//
// Steam has no username/password login: the identity is whoever is signed into
// the Steam client. signIn() warms the player's stats and returns that profile.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';
import 'package:unified_game_services_steam/unified_game_services_steam.dart';

/// Spacewar (480) ships these for testing.
const _spacewarAchievements = [
  'ACH_WIN_ONE_GAME',
  'ACH_WIN_100_GAMES',
  'ACH_TRAVEL_FAR_ACCUM',
  'ACH_TRAVEL_FAR_SINGLE',
];
const _spacewarLeaderboards = ['Feet Traveled', 'Quickest Win'];

Future<void> main() async {
  stdout.writeln('=== Steam (Spacewar 480) live integration ===\n');

  final steam = SteamProvider(appId: 480);

  stdout.write('Initializing Steam… ');
  final PlayerProfile? player;
  try {
    player = await steam.signIn();
  } on GameServiceException catch (e) {
    stdout.writeln('FAILED\n$e');
    stdout.writeln(
      '''

Checklist:
  1. Steam client running and logged in.
  2. steam_appid.txt containing 480 in the working directory.
  3. The native lib reachable by the dynamic loader. On macOS the loader does
     NOT search the working directory — point it at the lib's folder:
       DYLD_LIBRARY_PATH="\$PWD" dart run example/interactive_login.dart
     (or copy libsteam_api.dylib into /usr/local/lib). In an IDE, set the run
     config's working directory and add DYLD_LIBRARY_PATH to its environment.''',
    );
    exit(1);
  }
  stdout.writeln('OK');
  stdout.writeln('Player: ${player?.displayName} (id ${player?.id})');

  steam.workshopEvents.listen(
    (e) => stdout.writeln('\n[workshop] ${e.runtimeType}'),
  );
  steam.events.listen((e) {
    if (e is LobbyEvent ||
        e is InvitationReceivedEvent ||
        e is JoinRequestedEvent) {
      stdout.writeln('\n[event] $e');
    }
  });

  try {
    await _menu(steam);
  } finally {
    await steam.dispose();
  }
}

Future<void> _menu(SteamProvider steam) async {
  Lobby? lobby;
  // Last Workshop listing, so options 23/24 accept "3" instead of a long id.
  var browsed = <WorkshopItem>[];
  while (true) {
    stdout.writeln('''

Spacewar achievements: ${_spacewarAchievements.join(', ')}
Spacewar leaderboards: ${_spacewarLeaderboards.join(', ')}

  1) List achievements
  2) Unlock an achievement
  3) Clear an achievement (Steam-specific)
  4) Submit a score
  5) View a leaderboard
  6) List friends
  7) Reset all stats (+achievements) (Steam-specific)
  8) Write a cloud save
  9) Read a cloud save
 10) List cloud saves
 11) Delete a cloud save
 12) Get Identity Token (2mins expiration)
 13) Create a lobby (or party)
 14) Find public lobbies
 15) Join a lobby by join token
 16) Show current lobby
 17) Set lobby data (owner)
 18) Set my member data
 19) Invite a user to the lobby
 20) Leave the lobby
 21) Workshop: my subscribed items (Steam-specific)
 22) Workshop: browse / search
 23) Workshop: subscribe + download an item
 24) Workshop: unsubscribe from an item
 25) Workshop: publish a private item from a folder
 26) Workshop: delete one of my published items
  0) Quit''');
    stdout.write('> ');
    final choice = stdin.readLineSync()?.trim();

    try {
      switch (choice) {
        case '1':
          final list = await steam.getAchievements();
          stdout.writeln('${list.length} achievements:');
          for (final a in list) {
            stdout.writeln(
              '  [${a.isUnlocked ? 'x' : ' '}] ${a.id}  ${a.title}',
            );
          }
        case '2':
          await steam.unlockAchievement(_prompt('Achievement id'));
          stdout.writeln('Unlocked.');
        case '3':
          await steam.clearAchievement(_prompt('Achievement id'));
          stdout.writeln('Cleared.');
        case '4':
          final id = _prompt('Leaderboard name');
          final value = int.tryParse(_prompt('Score (int)'));
          if (value == null) {
            stdout.writeln('Not a number.');
            break;
          }
          await steam.submitScore(leaderboardId: id, score: value);
          stdout.writeln('Submitted.');
        case '5':
          final board = await steam.getLeaderboard(_prompt('Leaderboard name'));
          stdout.writeln('Top ${board.entries.length}:');
          for (final e in board.entries) {
            stdout.writeln(
              '  #${e.rank} ${e.player.displayName}: ${e.displayScore}',
            );
          }
        case '6':
          final friends = await steam.getFriends();
          stdout.writeln('${friends.length} friends:');
          for (final f in friends) {
            stdout.writeln(
              '  ${f.id}  ${f.displayName}'
              '${f.isOnline == true ? ' (online)' : ''}',
            );
          }
        case '7':
          await steam.resetAllStats(includeAchievements: true);
          stdout.writeln('Reset done.');
        case '8':
          final slot = _prompt('Slot (filename, e.g. save.txt)');
          final text = _prompt('Contents');
          await steam.saveData(slot, Uint8List.fromList(utf8.encode(text)));
          stdout.writeln('Wrote ${text.length} chars to "$slot".');
        case '9':
          final slot = _prompt('Slot (filename)');
          final save = await steam.loadData(slot);
          if (save == null) {
            stdout.writeln('No save at "$slot".');
          } else {
            stdout.writeln('${save.bytes.length} bytes:');
            stdout.writeln(utf8.decode(save.bytes, allowMalformed: true));
          }
        case '10':
          final saves = await steam.listSaves();
          stdout.writeln('${saves.length} saves:');
          for (final s in saves) {
            stdout.writeln('  ${s.slot}  (${s.sizeBytes} bytes)');
          }
        case '11':
          await steam.deleteSave(_prompt('Slot (filename)'));
          stdout.writeln('Deleted.');
        case '12':
          final token = await steam.getIdentityToken();
          stdout.writeln('Send this to your backend (valid ~2 min):');
          stdout.writeln(token);
        case '13':
          final party = _prompt('Kind (lobby/party)') == 'party';
          lobby = await steam.createLobby(
            kind: party ? LobbyKind.party : LobbyKind.lobby,
            visibility: party
                ? LobbyVisibility.private
                : LobbyVisibility.public,
            data: {'mode': 'test'},
          );
          stdout.writeln('Created: $lobby');
          stdout.writeln('Join token: ${lobby.joinToken}');
        case '14':
          final found = await steam.findLobbies(
            filters: [const LobbyFilter('mode', LobbyFilterOp.equals, 'test')],
          );
          stdout.writeln('${found.length} lobbies:');
          for (final l in found) {
            stdout.writeln(
              '  ${l.joinToken}  ${l.size}/${l.maxMembers}  ${l.data}',
            );
          }
        case '15':
          lobby = await steam.joinLobby(_prompt('Join token'));
          stdout.writeln('Joined: $lobby');
        case '16':
          final current = lobby;
          if (current == null) {
            stdout.writeln('No lobby yet.');
            break;
          }
          lobby = await steam.getLobby(current.id);
          stdout.writeln(lobby ?? 'The lobby no longer exists.');
          for (final m in lobby?.members ?? const <LobbyMember>[]) {
            stdout.writeln(
              '  ${m.player.id} ${m.player.displayName} ${m.data}',
            );
          }
        case '17':
          final current = lobby;
          if (current == null) {
            stdout.writeln('No lobby yet.');
            break;
          }
          lobby = await steam.updateLobby(
            current.id,
            data: {_prompt('Key'): _prompt('Value')},
          );
          stdout.writeln('Data: ${lobby.data}');
        case '18':
          final current = lobby;
          if (current == null) {
            stdout.writeln('No lobby yet.');
            break;
          }
          lobby = await steam.setMemberData(current.id, {
            _prompt('Key'): _prompt('Value'),
          });
          stdout.writeln('Members: ${lobby.members}');
        case '19':
          final current = lobby;
          if (current == null) {
            stdout.writeln('No lobby yet.');
            break;
          }
          final friends = await steam.getFriends();
          if (friends.isEmpty) {
            stdout.writeln('No friends to invite.');
            break;
          }
          for (var i = 0; i < friends.length; i++) {
            final f = friends[i];
            stdout.writeln(
              '  ${i + 1}) ${f.displayName}${f.isOnline == true ? ' (online)' : ''}',
            );
          }
          final pick = int.tryParse(_prompt('Friend number'));
          if (pick == null || pick < 1 || pick > friends.length) {
            stdout.writeln('Not a valid number.');
            break;
          }
          final friend = friends[pick - 1];
          await steam.sendInvitation(current.id, friend.id);
          stdout.writeln('Invited ${friend.displayName}.');
        case '20':
          final current = lobby;
          if (current == null) {
            stdout.writeln('No lobby yet.');
            break;
          }
          await steam.leaveLobby(current.id);
          lobby = null;
          stdout.writeln('Left.');
        case '21':
          final ids = steam.getSubscribedWorkshopItems();
          stdout.writeln('${ids.length} subscribed items:');
          for (final id in ids) {
            final st = steam.getWorkshopItemState(id);
            final info = steam.getWorkshopInstallInfo(id);
            stdout.writeln(
              '  ${id.value}  '
              '${st.isReadyToUse
                  ? 'ready'
                  : st.isDownloading
                  ? 'downloading'
                  : 'not installed'}'
              '${st.needsUpdate ? ' (update pending)' : ''}'
              '${info == null ? '' : '  ${info.folder}'}',
            );
          }
        case '22':
          final text = _prompt('Search text (empty = best rated)');
          final page = int.tryParse(_prompt('Page (1)')) ?? 1;
          final result = await steam.queryWorkshopItems(
            WorkshopQuery(
              sort: text.isEmpty
                  ? WorkshopSort.rankedByVote
                  : WorkshopSort.rankedByTextSearch,
              searchText: text.isEmpty ? null : text,
              page: page,
              includeLongDescription: false,
            ),
          );
          browsed = result.items;
          stdout.writeln(
            'Page ${result.page}: ${result.items.length} of '
            '${result.totalMatching}${result.hasMore ? ' (more pages)' : ''}',
          );
          for (var i = 0; i < browsed.length && i < 15; i++) {
            _printItem(i + 1, browsed[i]);
          }
          if (browsed.length > 15) {
            stdout.writeln('  … ${browsed.length - 15} more (not shown)');
          }
        case '23':
          final id = _workshopId(
            _prompt('Item number from the list, or id'),
            browsed,
          );
          if (id == null) {
            stdout.writeln('Not a valid item.');
            break;
          }
          await steam.subscribeWorkshopItem(id);
          stdout.writeln('Subscribed. Downloading…');
          final download = steam.downloadWorkshopItem(id);
          final progress = steam.watchWorkshopDownload(id).listen((p) {
            final f = p.fraction;
            stdout.write(
              '\r  ${f == null ? '…' : '${(f * 100).toStringAsFixed(0)}%'} '
              '(${p.bytesDownloaded}/${p.bytesTotal} bytes)   ',
            );
          });
          try {
            final info = await download;
            stdout.writeln(
              '\nInstalled at ${info.folder} (${info.sizeOnDisk} bytes)',
            );
          } finally {
            await progress.cancel();
          }
        case '24':
          final id = _workshopId(
            _prompt('Item number from the list, or id'),
            browsed,
          );
          if (id == null) {
            stdout.writeln('Not a valid item.');
            break;
          }
          await steam.unsubscribeWorkshopItem(id);
          stdout.writeln(
            'Unsubscribed. Steam removes the files when the game exits.',
          );
        case '25':
          final folder = _prompt('Content folder');
          if (!Directory(folder).existsSync()) {
            stdout.writeln('Folder not found.');
            break;
          }
          final title = _prompt('Title');
          final preview = _prompt('Preview image path (empty = none)');
          final vis = _prompt(
            'Visibility private/friendsOnly/unlisted/public (private)',
          );
          final visibility = WorkshopVisibility.values.firstWhere(
            (v) => v.name == vis,
            orElse: () => WorkshopVisibility.private,
          );
          final result = await steam.publishWorkshopItem(
            WorkshopItemUpdate(
              title: title.isEmpty ? 'Untitled' : title,
              visibility: visibility,
              contentFolder: folder,
              previewFile: preview.isEmpty ? null : preview,
            ),
            onCreated: (id) =>
                stdout.writeln('Created item ${id.value}, uploading…'),
            onProgress: (p) => stdout.write(
              '\r  ${p.stage.name} '
              '${p.fraction == null ? '' : '${(p.fraction! * 100).toStringAsFixed(0)}%'}   ',
            ),
          );
          stdout.writeln(
            '\nPublished ${result.id.value} as ${visibility.name}. '
            '${result.needsLegalAgreement ? 'Accept the Workshop legal agreement: ${result.legalAgreementUri}' : ''}',
          );
        case '26':
          final mine = await steam.queryWorkshopItems(
            const WorkshopQuery.user(
              list: WorkshopUserList.published,
              includeLongDescription: false,
            ),
          );
          if (mine.items.isEmpty) {
            stdout.writeln('You have no published items in this app.');
            break;
          }
          for (var i = 0; i < mine.items.length; i++) {
            _printItem(i + 1, mine.items[i]);
          }
          final pick = int.tryParse(_prompt('Item number to delete'));
          if (pick == null || pick < 1 || pick > mine.items.length) {
            stdout.writeln('Not a valid number.');
            break;
          }
          final victim = mine.items[pick - 1];
          if (_prompt('Type "yes" to delete "${victim.title}" for good') !=
              'yes') {
            stdout.writeln('Cancelled.');
            break;
          }
          await steam.deleteWorkshopItem(victim.id);
          stdout.writeln('Deleted.');
        case '0':
        case null:
          return;
        default:
          stdout.writeln('Unknown option.');
      }
    } on GameServiceException catch (e) {
      stdout.writeln('Error: $e');
    }
  }
}

void _printItem(int n, WorkshopItem i) => stdout.writeln(
  '${n.toString().padLeft(3)}) ${i.id.value}  ${i.title}  '
  '(+${i.votesUp}/-${i.votesDown}, ${i.fileSize} bytes, ${i.visibility.name})',
);

/// Resolves "3" to the third item of [listing], or a long number to that id.
WorkshopItemId? _workshopId(String input, List<WorkshopItem> listing) {
  final n = int.tryParse(input);
  if (n == null || n <= 0) return null;
  if (n <= listing.length) return listing[n - 1].id;
  return WorkshopItemId(n);
}

String _prompt(String label) {
  stdout.write('$label: ');
  return stdin.readLineSync()?.trim() ?? '';
}
