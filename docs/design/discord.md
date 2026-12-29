# Discord provider: presence and lobby invites over IPC

Status: implemented; see "Verified" for what was tried live. Extends the Discord section of
[lobbies.md](lobbies.md).

## Intent

PC games should offer the Fortnite-style party flow: a player in a lobby is
joinable from Discord, friends join with one click, and the game opens if it was
closed. The lobby itself keeps living in a lobby provider (PlayFab, Steam or a
custom one); Discord only advertises it and delivers joins.

## What the player sees

| Action in Discord | What the game receives |
|---|---|
| Host sends a game invite in a chat; a friend accepts | Friend: `JoinRequestedEvent(joinToken)` |
| Friend clicks "Join" on the host's activity | Friend: `JoinRequestedEvent(joinToken)` |
| Friend clicks "Ask to Join" | Host: `DiscordJoinRequest`, then accept or reject |
| Friend accepts while the game is closed | Discord launches it, then `JoinRequestedEvent` |

Not possible in this tier: an in-game list of Discord friends with an "Invite"
button. Friends data over RPC needs Discord's approval. That belongs to a later
Social SDK tier. In-game invites remain available through the lobby provider's
own `sendInvitation` where it supports them (e.g. Steam).

## Approaches

1. **Pure-Dart IPC (chosen).** Talks to the local Discord client. No binaries to
   ship; desktop only, which matches the target. Discord recommends the Social
   SDK for new projects, but IPC itself is not marked deprecated.
2. **Social SDK over FFI.** Adds friends, mobile and direct invites, at the cost
   of a redistributed native library, bindings and account linking. Later tier.
3. **Existing Dart IPC package (`dart_ipc`).** Saves the Windows pipe code but
   adds `package:win32` and a third-party dependency to a small transport.

## Package

`unified_game_services_discord`, `providerId` `discord`, capability `presence`
only. It does not advertise `lobbies`, so it never becomes the default lobby
provider. Web gets a stub through a conditional export; Android and iOS throw
`UnsupportedError`, like Steam.

Unified members:

- `signIn`: connect, handshake, subscribe to join events. The `READY` user backs
  `getCurrentPlayer`. No OAuth. Fails with `SignInFailedException` when Discord
  is not running, so games treat it as optional.
- `setPresence` / `clearPresence`: map `RichPresence` to `SET_ACTIVITY`.
- `events`: emits `JoinRequestedEvent`.

Discord-only members, on `DiscordProvider`:

- `setActivity(RichPresence, {assets, buttons})` for images and buttons.
- `joinRequests`: stream of `DiscordJoinRequest` (`user`, `accept()`, `reject()`).
  Kept off the sealed `GameServiceEvent` hierarchy: a new subtype would break
  consumers' exhaustive switches.
- `registerLaunchCommand({command, steamAppId})`: explicit opt-in that lets
  Discord open a closed game. Writes `HKCU\Software\Classes\discord-<appId>` on
  Windows and a `.desktop` file plus `xdg-mime` on Linux. On macOS the host
  declares the URL scheme in its `Info.plist`, so the method throws
  `UnsupportedError`.

## Facade: `advertiseLobby`

Party size must follow the lobby, or Discord shows stale numbers. Today each game
would wire that by hand, so the facade gains:

```dart
final lobby = await GameServices.createLobby(on: playfab);
final ad = await GameServices.advertiseLobby(
  lobby,
  presence: const RichPresence(state: 'In lobby', details: 'Ranked'),
);

GameServices.events.whereType<JoinRequestedEvent>().listen((e) async {
  final joined = await GameServices.joinLobby(e.joinToken, on: playfab);
  await GameServices.advertiseLobby(joined, presence: inLobby);
});

await ad.stop(); // clears presence
```

It fills `partyId`, `partySize`, `partyMax` and `joinToken`, republishes on
`LobbyEvent`s for that lobby, and stops on `LobbyClosedEvent`. A new call replaces
the previous one. Presence fans out as usual, so other providers benefit too.

It listens only to the events of the provider that owns the lobby, never to the
merged stream: that would count as a listener on Discord and swallow a held join
(see "Early joins").

## Behaviour

- **Full lobby:** the join secret is omitted.
- **Party id:** sent as a hash of `partyId`. On Steam `lobby.id` equals
  `joinToken`, and the party id must not reveal the secret.
- **Limits:** the join secret, party id and `state` hold at most 128 characters,
  and `state` at least 2. A longer token throws `ArgumentError`; it is never
  truncated.
- **Early joins:** when Discord launches the game, the join can arrive before the
  game listens. The provider holds the latest one until `events` has a listener,
  for at most 180 seconds.
- **Rate limit:** updates are coalesced, latest wins, at most 5 per 20 seconds.
- **Reconnect:** if Discord closes, retry with backoff and republish the last
  activity.
- **Trust:** join tokens come from outside the game. The lobby provider validates
  them; the Discord provider passes them through as opaque strings.

## Transport

Frames are two little-endian uint32 values (opcode, length) followed by JSON,
written as a single buffer. Try `discord-ipc-0` to `9`.

- macOS and Linux: Unix socket through `dart:io`, under `XDG_RUNTIME_DIR`,
  `TMPDIR`, `TMP`, `TEMP`, then `/tmp`. Flatpak and Snap subpaths are included.
- Windows: named pipe through FFI to `kernel32`, off the main isolate so reads
  never block the game.

The transport is an interface, so tests use a fake.

## Verified

On 2026-12-29, Discord for macOS, with the application owner's account:

- The handshake, `SET_ACTIVITY` and subscribing to `ACTIVITY_JOIN` and
  `ACTIVITY_JOIN_REQUEST` all succeed without OAuth.
- `party.privacy: 1` is accepted. Its effect on the button is not yet checked.
- Buttons next to a join secret fail: `5005 secrets cannot currently be sent
  with buttons`.
- A party id equal to the secret fails: `5005 secrets cannot match the party id`.
- The join secret takes 128 characters (not bytes) and rejects 129. The party id
  and `state` reject 129 too, and `state` rejects a single character.
- `CLOSE_ACTIVITY_REQUEST` is an invalid command. `CLOSE_ACTIVITY_JOIN_REQUEST`
  is recognised.

- An account that does not own the app can publish the activity and send a game
  invite from a chat. Accepting it delivers `ACTIVITY_JOIN` with the full secret
  to the other account's game. No OAuth on either side.
- The join arrived twice in that test (double click or duplicate, unknown), so
  the provider drops a repeated token within 2 seconds.
- Two players publishing the same party id see "joined" instead of "Join".
- After joining, the guest must publish the party too (`advertiseLobby`): the
  invite then stays on "joined" and shows 2 of 4. When the guest clears its
  presence, the same invite can be accepted again. Invites to a party that is
  gone show the game as ended.
- Discord accepts the activity without an error even when the player's activity
  sharing is off; the game cannot tell.

- With `party.privacy: 0` the profile offers "Ask to Join". The request reaches
  the host as `ACTIVITY_JOIN_REQUEST`. After `SEND_ACTIVITY_JOIN_INVITE` the
  friend gets a game invite in the direct messages, and accepting it delivers
  `ACTIVITY_JOIN`.

Between Linux and macOS, one account on each: invites deliver the join in both
directions, and "Ask to Join" from Linux to a macOS host works end to end.

On Linux, with the native Arch package (client 1.0.177, socket at
`$XDG_RUNTIME_DIR/discord-ipc-0`):

- Closed-game launch works. After `registerLaunchCommand`, pressing "Join" makes
  Discord start the game. The join arrived before the game listened to `events`,
  2 seconds after connecting, and was held until then.
- With activity sharing off, a guest still receives joins, but nobody sees its
  activity, not even on its own profile.
- Vesktop, an unofficial client, accepts the handshake, the subscriptions and the
  activity. Joins through it were not tried.

On Windows 11 (ARM64, in a virtual machine) with Discord 1.0.9275, against a
macOS client:

- The named-pipe transport passes its tests and works with the real client.
- Invites deliver the join in both directions.
- "Ask to Join" with Windows as host works, both accepted and rejected. After a
  rejection the other player sees nothing, and can ask again.
- After quitting and reopening Discord, the provider reconnects by itself: the
  activity comes back and joins arrive again.
- Closed-game launch works with a compiled `.exe` that registered itself, from a
  path with a space. The join arrived within a second of connecting.

The host's own profile only shows the size its game publishes, while the invite
card counts the accounts in the party. With the real facade and client and a
simulated lobby provider, `advertiseLobby` moved the host from 1 to 2 of 4 when
a member joined and back when they left, as echoed by Discord.

With a real PlayFab title, `advertiseLobby` followed a second player joining and
leaving. The join token was 108 characters long, within Discord's 128. How fast
the host sees a change depends on the provider's polling.

Still open: the button shown with `party.privacy: 1`, a real Steam lobby through
`advertiseLobby`, the Flatpak and Snap socket paths, closed-game launch on macOS and through Steam,
and Windows on x64.

## Tests

Unit tests for framing (split and merged frames), handshake, presence mapping,
coalescing, reconnect, held joins and join replies against a fake transport; a
Unix-socket integration test; facade tests for `advertiseLobby` with fake
providers. Live checks go in `tool/smoke_test.dart`.

## Out of scope

Friends list, direct invites from the game, voice, chat, spectate, mobile.

## Order

1. Verification spike (throwaway).
2. Package with the Unix transport, presence and joins.
3. Windows transport.
4. `advertiseLobby` in the facade.
5. `registerLaunchCommand`, example, README, `ProviderId.discord`, `api.txt`.
