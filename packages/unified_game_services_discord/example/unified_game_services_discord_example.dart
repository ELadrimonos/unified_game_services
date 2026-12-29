// Advertises a pretend lobby on Discord and prints who joins.
//
//   DISCORD_APP_ID=... dart run example/unified_game_services_discord_example.dart
//
// To test a join on one computer, run Discord and Discord PTB with two
// accounts and start a second copy with `--guest`: it uses the second client
// and only listens.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

// ignore_for_file: implementation_imports, invalid_use_of_visible_for_testing_member
import 'package:unified_game_services_discord/src/discord_provider.dart';
import 'package:unified_game_services_discord/src/discord_types.dart';
import 'package:unified_game_services_discord/src/ipc/platform_connector.dart';
import 'package:unified_game_services_platform_interface/unified_game_services_platform_interface.dart';

Future<void> main(List<String> args) async {
  final appId = Platform.environment['DISCORD_APP_ID'];
  if (appId == null) {
    stderr.writeln('Set DISCORD_APP_ID to your Application ID.');
    exitCode = 64;
    return;
  }
  final guest = args.contains('--guest');
  final discord = DiscordProvider.withConnector(
    applicationId: appId,
    connector: () => connectPlatform(firstClient: guest ? 1 : 0),
  );

  discord.events.listen((event) {
    // A real game passes the token to `joinLobby`.
    if (event is JoinRequestedEvent) print('Joining a friend');
  });
  DiscordJoinRequest? asking;
  discord.joinRequests.listen((request) {
    asking = request;
    print('${request.user.displayName} asks to join: a = accept, r = reject');
  });

  try {
    await discord.signIn();
  } on SignInFailedException catch (e) {
    stderr.writeln(e);
    exitCode = 1;
    return;
  }
  print('Connected to Discord as ${guest ? 'guest' : 'host'}. q = quit');

  var players = 1;
  final id = DateTime.now().microsecondsSinceEpoch;
  Future<void> advertise() => discord.setPresence(
    RichPresence(
      state: 'In lobby',
      partyId: 'lobby-$id',
      partySize: players,
      partyMax: 4,
      joinToken: 'token-$id',
    ),
  );
  if (!guest) await advertise();

  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    switch (line.trim()) {
      case 'a':
        await asking?.accept();
        asking = null;
      case 'r':
        await asking?.reject();
        asking = null;
      case '+' when !guest && players < 4:
        players++;
        await advertise();
      case 'q':
        await discord.dispose();
        return;
    }
  }
}
