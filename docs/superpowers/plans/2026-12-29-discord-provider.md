# Discord Provider Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let PC games advertise a lobby on Discord and receive joins, including when the game was closed.

**Architecture:** A pure-Dart `DiscordProvider` talks to the local Discord client over IPC through a swappable transport (Unix socket or Windows named pipe). It owns presence and join events only. The facade's `advertiseLobby` keeps presence in step with a lobby owned by another provider.

**Tech Stack:** Dart ^3.12.0, `dart:io`, `dart:ffi` + `package:ffi`, `package:crypto`, `package:test`.

**Spec:** `docs/design/discord.md`

## Global Constraints

- Pure Dart: no `flutter:` dependency, no `package:flutter/*`, no `package:win32`.
- Package `unified_game_services_discord`; `providerId` is `discord`; `capabilities` is exactly `{GameCapability.presence}`.
- Desktop only. Web resolves to a stub; the constructor throws `UnsupportedError` on web, Android and iOS.
- Do not add subtypes to the sealed `GameServiceEvent`.
- Join tokens are opaque, at most 128 characters, never truncated and never logged.
- Errors surface as `GameServiceException` subtypes, except invalid arguments (`ArgumentError`).
- No client secret, token or Application ID in the repository.
- `melos run analyze`, `format-check` and `api:check` pass at the end of every task from Task 2 on.
- Work on a new branch `feat/discord-provider` from `main`. Never stage `.idea/`, `pubspec.lock` changes unrelated to the task, or `Claude outputs/`.

## Review Focus

1. Discord closed or not installed: `signIn` fails fast with `SignInFailedException`; the game keeps running (Task 3).
2. Discord restarts mid-game: presence returns without the game acting (Task 4).
3. Accented or emoji text: frame length counts UTF-8 bytes, not characters (Task 2).
4. The advertised lobby fills up: the join secret disappears, then returns when a member leaves (Tasks 3 and 6).
5. A join arrives before the game listens: delivered once, and not swallowed by `advertiseLobby` (Tasks 4 and 6).

## Files

Under `packages/unified_game_services_discord/`:

| File | Responsibility |
|---|---|
| `lib/unified_game_services_discord.dart` | Exports; web stub by conditional export |
| `lib/src/discord_types.dart` | `DiscordAssets`, `DiscordButton`, `DiscordJoinRequest` (web-safe) |
| `lib/src/discord_provider.dart` | Provider: lifecycle, presence, events |
| `lib/src/discord_provider_web.dart` | Stub with the same public members |
| `lib/src/ipc/frame_codec.dart` | Encode and decode frames |
| `lib/src/ipc/ipc_transport.dart` | Transport interface and platform choice |
| `lib/src/ipc/unix_transport.dart` | macOS and Linux socket |
| `lib/src/ipc/windows_transport.dart` | Named pipe over `kernel32` |
| `lib/src/ipc/rpc_client.dart` | Handshake, nonces, dispatch events |
| `lib/src/activity_mapper.dart` | `RichPresence` to the activity JSON |
| `lib/src/launch_registration.dart` | Closed-game launch registration |

---

### Task 1: Verification spike (gate)

Throwaway code in `spikes/discord_ipc/`, not a workspace member and not committed. Needs the user's Application ID (from `DISCORD_APP_ID`) and two accounts, one of them **not** an app tester.

- [ ] **Step 1:** Write a script that connects to the Unix socket, handshakes, subscribes to `ACTIVITY_JOIN` and `ACTIVITY_JOIN_REQUEST`, sends `SET_ACTIVITY` with a party of `[1, 4]` and a join secret, and prints every reply with the secret redacted.
- [ ] **Step 2:** Run it with each account and record the answers in a "Verified" section of `docs/design/discord.md`:
  - Do both commands work without OAuth, for the non-tester too?
  - Does an invite sent from a chat reach the other account as `ACTIVITY_JOIN`?
  - Which reject command works: `CLOSE_ACTIVITY_REQUEST` or `CLOSE_ACTIVITY_JOIN_REQUEST`?
  - What makes Discord show "Join" rather than "Ask to Join"?
  - Are `buttons` accepted next to `secrets`?
- [ ] **Step 3:** Measure a real PlayFab `ConnectionString` in bytes, if a title is available. Otherwise record it as unverified.
- [ ] **Step 4: Gate.** If non-testers are blocked, stop and return to the user. Otherwise update later tasks where an answer differs, then commit only the design doc: `docs(discord): record IPC verification results`.

---

### Task 2: Package, frames and Unix transport

**Files:** Create the package (`pubspec.yaml`, `analysis_options.yaml`, `.pubignore`, `LICENSE`, `CHANGELOG.md`, `README.md`, following `unified_game_services_steam`), `frame_codec.dart`, `ipc_transport.dart`, `unix_transport.dart`. Modify the root `pubspec.yaml` workspace list. Test: `test/frame_codec_test.dart`, `test/unix_transport_test.dart`.

**Interfaces — Produces:**
```dart
enum IpcOpcode { handshake, frame, close, ping, pong } // wire values 0..4
class IpcFrame { final IpcOpcode opcode; final Map<String, Object?> payload; }
Uint8List encodeFrame(IpcFrame frame);
class FrameDecoder { List<IpcFrame> add(List<int> chunk); }

abstract interface class IpcTransport {
  Stream<List<int>> get input;       // done when Discord disconnects
  Future<void> send(Uint8List frame); // one buffer, one write
  Future<void> close();
}
typedef IpcConnector = Future<IpcTransport> Function();
Future<IpcTransport> connectUnix({Map<String, String>? environment});
List<String> unixSocketPaths(Map<String, String> environment);
```

- [ ] **Step 1: Write failing tests**
  - `encodes opcode and length as little-endian uint32`: a handshake frame starts `[0,0,0,0]`, then the body length.
  - `length counts UTF-8 bytes`: with payload `{'s': 'ñ🎮'}` the length equals `utf8.encode(jsonEncode(payload)).length`.
  - `decodes a frame split at every byte offset` and `decodes two frames in one chunk`.
  - `rejects a length above 1 MiB or an unknown opcode` with `FormatException`.
  - `socket paths follow XDG_RUNTIME_DIR, TMPDIR, TMP, TEMP, /tmp`, with ids 0 to 9 per directory, plus `app/com.discordapp.Discord` and `snap.discord` under each.
  - `connects to the first live socket`: bind a `ServerSocket` at `discord-ipc-3` in a temporary directory and exchange one frame.
  - `throws SocketException when none exists`.
- [ ] **Step 2:** Run `dart test` in the package. Expected: FAIL, undefined names.
- [ ] **Step 3:** Implement the interfaces above. Dependencies: `crypto: ^3.0.7`, `ffi: ^2.2.0`, `meta: ^1.19.0`, `unified_game_services_platform_interface: ^0.2.1`. Platforms: linux, macos, windows. Version `0.1.0`.
- [ ] **Step 4:** Run `dart test`. Expected: PASS.
- [ ] **Step 5:** Commit `feat(discord): IPC framing and Unix transport`.

---

### Task 3: Sign-in and presence

**Files:** Create `rpc_client.dart`, `activity_mapper.dart`, `discord_types.dart`, `discord_provider.dart`, `discord_provider_web.dart`, the entry point. Modify `unified_id_table.dart` in the platform interface. Test: `test/fake_transport.dart`, `test/activity_mapper_test.dart`, `test/discord_provider_test.dart`.

**Interfaces — Consumes:** Task 2. **Produces:**
```dart
class DiscordAssets { final String? largeImage, largeText, smallImage, smallText; }
class DiscordButton { final String label; final Uri url; }

class DiscordProvider extends UnifiedGameServicesPlatform {
  DiscordProvider({required String applicationId});
  @visibleForTesting
  DiscordProvider.withConnector({required String applicationId, required IpcConnector connector});
  static bool get isSupported;
  Future<void> setActivity(RichPresence presence,
      {DiscordAssets? assets, List<DiscordButton> buttons = const []});
}

class RpcClient {
  static Future<RpcClient> connect(IpcTransport transport, String applicationId);
  Map<String, Object?> get user;
  Stream<({String event, Map<String, Object?> data})> get dispatches;
  Future<void> get done;
  Future<Map<String, Object?>> command(String cmd, {Map<String, Object?>? args, String? evt});
  Future<void> close();
}
Map<String, Object?> activityJson(RichPresence p,
    {DiscordAssets? assets, List<DiscordButton> buttons = const []});
```
Also `static const String discord = 'discord';` on `ProviderId`. No `ProviderIdMap` argument: Discord has no achievement, leaderboard or stat ids.

- [ ] **Step 1: Write failing tests**
  - Mapper: `state`, `details`, `timestamps.start` in epoch milliseconds, `party.size == [2, 4]`, `secrets.join == 'tok'`.
  - Mapper: `party.id` is the SHA-256 hex of `partyId`, and never equals `joinToken` when both inputs are equal.
  - Mapper: `omits secrets when partySize >= partyMax`; `omits party when size or max is missing`.
  - Mapper: `drops buttons while a join secret is present`; more than 2 buttons throws `ArgumentError`.
  - Mapper: a 128-character token passes, also with non-ASCII text; a 129-character token throws `ArgumentError` whose text does not contain the token.
  - Provider: `signIn` sends `{"v":1,"client_id":applicationId}`, subscribes to both join events, and returns a profile with the `READY` user's id and name, plus the CDN avatar URL when there is an avatar.
  - Provider: a failing connector, a CLOSE frame during handshake, or 5 seconds of silence throws `SignInFailedException`.
  - Provider: `setPresence` sends `SET_ACTIVITY` with the process `pid` and emits `PresenceChangedEvent`; `clearPresence` sends a null activity.
  - Provider: `setPresence` before `signIn` throws `NotSignedInException`; an `ERROR` reply throws `PlatformOperationException` with its code.
  - Provider: a PING frame is answered with a PONG carrying the same payload.
- [ ] **Step 2:** Run `dart test`. Expected: FAIL.
- [ ] **Step 3:** Implement. Correlate replies by `nonce`. The web stub mirrors every public member and throws, as `steam_provider_web.dart` does.
- [ ] **Step 4:** Run `dart test`. Expected: PASS. Run `dart compile js` on a file importing the entry point. Expected: it compiles.
- [ ] **Step 5:** Run `melos run api:update`, review the diff, commit `feat(discord): sign-in and rich presence`.

---

### Task 4: Joins, rate limit and reconnect

**Files:** Modify `discord_provider.dart`, `discord_provider_web.dart`, `discord_types.dart`. Test: `test/joins_test.dart`, `test/reconnect_test.dart`. Add dev dependency `fake_async`.

**Interfaces — Produces:**
```dart
class DiscordJoinRequest { final PlayerProfile user; Future<void> accept(); Future<void> reject(); }
Stream<DiscordJoinRequest> get joinRequests; // on DiscordProvider, broadcast
```

- [ ] **Step 1: Write failing tests**
  - `ACTIVITY_JOIN` emits `JoinRequestedEvent(joinToken: secret, providerId: 'discord')`.
  - `the same token twice within 2 seconds emits one event`; after that it emits again.
  - `holds the latest join until events has a listener`, delivers it once, and drops it after 180 seconds.
  - `ACTIVITY_JOIN_REQUEST` emits a request; `accept` sends `SEND_ACTIVITY_JOIN_INVITE` with `user_id`; `reject` sends `CLOSE_ACTIVITY_JOIN_REQUEST`. A second reply throws `StateError`.
  - `ten rapid updates send at most 5 in 20 seconds and end on the last one`; every superseded call completes normally.
  - `reconnects after a disconnect and republishes the last activity`, with delays of 1, 2, 4… up to 30 seconds. While disconnected, `setPresence` stores the value and completes.
  - `signOut and dispose stop reconnecting`; `dispose` closes both streams.
- [ ] **Step 2:** Run `dart test`. Expected: FAIL.
- [ ] **Step 3:** Implement. Flush the held join from the broadcast controller's `onListen`, in a microtask so the new listener receives it.
- [ ] **Step 4:** Run `dart test`. Expected: PASS.
- [ ] **Step 5:** Update `api.txt`, commit `feat(discord): join events, rate limit and reconnect`.

---

### Task 5: Windows transport

**Files:** Create `windows_transport.dart`. Modify `ipc_transport.dart`. Test: `test/windows_transport_test.dart` (`@TestOn('windows')`).

**Interfaces — Produces:** `Future<IpcTransport> connectWindows({String prefix = r'\\.\pipe\discord-ipc-'});` and `Future<IpcTransport> connectPlatform();`, the default connector.

- [ ] **Step 1:** Write failing tests against a pipe created with `CreateNamedPipeW` under a random prefix: round trip, server close ends `input`, no pipe throws, and `close` completes while idle.
- [ ] **Step 2:** Implement with `CreateFileW`, `PeekNamedPipe`, `ReadFile`, `WriteFile`, `CloseHandle`. One worker isolate owns the handle: it polls `PeekNamedPipe` every 50 ms and reads only the available bytes. A blocking `ReadFile` would also block writes on the same synchronous handle.
- [ ] **Step 3:** Run `dart test` **on Windows**. Expected: PASS. Without a Windows machine, leave this unchecked and say in the README that Windows is untested.
- [ ] **Step 4:** Commit `feat(discord): Windows named-pipe transport`.

---

### Task 6: `advertiseLobby` in the facade

**Files:** Create `packages/unified_game_services/lib/src/lobby_advertisement.dart`. Modify `unified_game_services_base.dart`, `game_services.dart`, the entry point. Test: `packages/unified_game_services/test/advertise_lobby_test.dart`.

**Interfaces — Produces:**
```dart
class LobbyAdvertisement {
  Lobby get lobby;                                  // latest snapshot
  bool get isActive;
  MultiProviderOperationResult<void> get lastResult;
  Future<void> update(RichPresence presence);
  Future<void> stop();                              // idempotent; clears presence
}
// On UnifiedGameServices, and static on GameServices:
Future<LobbyAdvertisement> advertiseLobby(Lobby lobby, {required RichPresence presence});
```

- [ ] **Step 1: Write failing tests** with fake lobby and presence providers
  - Publishes `partyId: lobby.id`, `partySize: lobby.size`, `partyMax: lobby.maxMembers`, `joinToken: lobby.joinToken`, keeping the caller's `state` and `details`.
  - Republishes when a member joins or leaves; ignores events of other lobbies.
  - `LobbyClosedEvent` clears presence and sets `isActive` to false.
  - A second call replaces the first without clearing presence in between.
  - `never listens to a provider that does not own the lobby`: the presence fake's `events` listener count stays 0.
  - Throws `CapabilityNotSupportedException` when no provider has presence.
  - `dispose` on the facade stops the advertisement.
- [ ] **Step 2:** Run `dart test`. Expected: FAIL.
- [ ] **Step 3:** Implement, subscribing to `_lobbyOwner(lobby).events` only.
- [ ] **Step 4:** Run `dart test`. Expected: PASS.
- [ ] **Step 5:** Update `api.txt`, commit `feat: advertiseLobby keeps presence in step with a lobby`.

---

### Task 7: Closed-game launch

**Files:** Create `launch_registration.dart`. Modify the provider and stub. Test: `test/launch_registration_test.dart`.

**Interfaces — Produces:** on `DiscordProvider`, `Future<void> registerLaunchCommand({String? command, int? steamAppId});`. Defaults to `Platform.resolvedExecutable`; passing both arguments throws `ArgumentError`.

- [ ] **Step 1: Write failing tests** with an injected process runner and home directory
  - Linux: `~/.local/share/applications/discord-<appId>.desktop` contains `Exec=<command> %u`, `NoDisplay=true` and `MimeType=x-scheme-handler/discord-<appId>;`, then `xdg-mime default` runs.
  - Windows: writes `HKCU\Software\Classes\discord-<appId>` with an empty `URL Protocol` and `shell\open\command`, through `reg add` with an argument list, never a shell string.
  - Steam: Linux uses `xdg-open steam://rungameid/<id>`; Windows uses the `SteamExe` value from `HKCU\Software\Valve\Steam`.
  - A path with spaces is quoted; a command with a line break and a non-numeric application id throw `ArgumentError`.
  - macOS throws `UnsupportedError` that mentions `CFBundleURLTypes`.
- [ ] **Step 2:** Run (FAIL), implement, run again (PASS).
- [ ] **Step 3:** Update `api.txt`, commit `feat(discord): register the game for launch on join`.

---

### Task 8: Docs, example and live check

**Files:** Create `example/lobby_invites.dart`, `tool/smoke_test.dart`. Modify the package README, root `README.md`, `CLAUDE.md`, `docs/design/lobbies.md` (status), changelogs.

- [ ] **Step 1:** Write the example: create a lobby, `advertiseLobby`, handle `JoinRequestedEvent` and `joinRequests`.
- [ ] **Step 2:** Write the smoke test, reading `DISCORD_APP_ID`. Run it with two accounts: chat invite, "Join", accept and reject, and Discord restart.
- [ ] **Step 3:** Check closed-game launch on each OS available. List in the README exactly which were tested.
- [ ] **Step 4:** Document portal setup, the macOS `Info.plist` entry, the 128-character limit and the lack of a Discord friends list.
- [ ] **Step 5:** Run `melos run analyze`, `format-check`, `test` and `api:check`. Expected: all pass. Commit `docs(discord): README, example and smoke test`.

Publishing and version bumps are not part of this plan.
