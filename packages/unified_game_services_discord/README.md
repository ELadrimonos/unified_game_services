# unified_game_services_discord

Discord provider for
[`unified_game_services`](https://pub.dev/packages/unified_game_services): show a
lobby on the player's Discord profile, invite friends from a chat, and join with
one click, even when the game is closed.

Pure Dart. It talks to the Discord client running on the player's computer, so
there is no native library to ship and no login screen.

| | Windows | Linux | macOS | Android, iOS, web |
|---|---|---|---|---|
| Presence, invites, joins | ✅ invites and Ask to Join verified | ✅ invites and Ask to Join verified | ✅ invites and Ask to Join verified | not supported |
| Opening a closed game | ✅ verified | ✅ verified | through `Info.plist`, not yet tried | not supported |

On Linux this was checked with Discord's native package, not with Flatpak or
Snap. On Windows, with Windows 11 on ARM64.

On web the package compiles, but the constructor throws. Check
`DiscordProvider.isSupported` before creating it.

## Setup

1. Create an application in the
   [Developer Portal](https://discord.com/developers/applications). Its name is
   the game name players see.
2. Copy the **Application ID** from "General Information". It is public. This
   package never needs the client secret or a bot token, so do not ship them.

```yaml
dependencies:
  unified_game_services: ^0.2.2
  unified_game_services_discord: ^0.1.0
```

## Lobby invites

The lobby lives in a provider with lobbies (PlayFab, Steam or your own). Discord
only advertises it:

```dart
GameServices.initialize(providers: [
  playfab,
  if (DiscordProvider.isSupported)
    DiscordProvider(applicationId: '123456789012345678'),
]);

// Friends who accept an invite or press "Join" arrive here.
GameServices.events
    .where((e) => e is JoinRequestedEvent)
    .cast<JoinRequestedEvent>()
    .listen((e) async {
      final lobby = await GameServices.joinLobby(e.joinToken, on: playfab);
      await GameServices.advertiseLobby(lobby, presence: inLobby);
    });

await GameServices.signIn();

final lobby = await GameServices.createLobby(on: playfab);
await GameServices.advertiseLobby(
  lobby,
  presence: const RichPresence(state: 'In lobby', details: 'Ranked'),
);
```

The player sends the invite from Discord, with the **+** button next to the
message box. `advertiseLobby` keeps the party size up to date.

Discord does not tell the host that a friend joined. If you call `setPresence`
yourself instead, publish the new `partySize` whenever your lobby changes;
otherwise the host's profile stays at 1 of 4 while the invite card shows 2 of 4.

`signIn` reports a failure for Discord when it is not running. Treat it as
optional and carry on.

### Ask to Join

```dart
GameServices.provider<DiscordProvider>()?.joinRequests.listen((request) async {
  final ok = await askPlayer('Let ${request.user.displayName} in?');
  await (ok ? request.accept() : request.reject());
});
```

After `accept`, Discord sends the friend a game invite in their direct messages,
and they join by pressing its button. After `reject`, Discord tells them nothing.

`DiscordProvider(publicParty: true)` marks the party as public instead. Its
effect on the button has not been checked.

### Opening a closed game

Call this on every start, on Windows and Linux:

```dart
await discord.registerLaunchCommand();                 // this executable
await discord.registerLaunchCommand(steamAppId: 480);  // or through Steam
```

On macOS, declare the scheme in the app's `Info.plist`:

```xml
<key>CFBundleURLTypes</key>
<array>
  <dict>
    <key>CFBundleURLSchemes</key>
    <array><string>discord-YOUR_APPLICATION_ID</string></array>
  </dict>
</array>
```

The join arrives as a `JoinRequestedEvent` after `signIn`. The provider keeps it
until something listens to `events`, for up to 180 seconds.

## Images and buttons

```dart
await discord.setActivity(
  const RichPresence(state: 'In the menu'),
  assets: const DiscordAssets(largeImage: 'cover', largeText: 'Season 2'),
  buttons: [DiscordButton(label: 'Website', url: Uri.parse('https://…'))],
);
```

## Limits

- **Join tokens hold 128 characters.** With a longer one Discord shows nothing:
  `setPresence` and `advertiseLobby` report an `ArgumentError` in their result
  (`lastResult`). Pass `advertiseLobby(..., joinToken: code)` with a short code
  that your server maps to the real token.
- **No buttons while people can join.** Discord rejects both together, so the
  buttons are left out.
- **5 updates per 20 seconds.** Faster ones collapse into the latest.
- **Texts need 2 to 128 characters.**
- **Activity sharing can be off.** Discord then shows nothing and reports no
  error, so the game cannot tell. Players find it in Discord's settings, under
  activity privacy, and per server.
- **No Discord friends list and no invites sent from inside the game.** Discord
  requires its approval for that data.

## Example

[`example/unified_game_services_discord_example.dart`](example/unified_game_services_discord_example.dart)
advertises a pretend lobby and explains how to test joins with two accounts on
one computer.
