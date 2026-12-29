# unified_game_services_steam

Steam provider for
[`unified_game_services`](https://pub.dev/packages/unified_game_services),
backed by the pure-Dart
[`steamworks`](https://pub.dev/packages/steamworks) FFI bindings — no Flutter
dependency.

## Capabilities

| Capability | Steam API |
|------------|-----------|
| achievements | `ISteamUserStats` (set/clear, enumerate) |
| stats | `ISteamUserStats` (int stats) |
| leaderboards | find / upload / download (async) |
| cloudSave | `ISteamRemoteStorage` |
| friends | `ISteamFriends` |
| presence | `ISteamFriends` rich presence |
| identityTokens | `ISteamUser` Web API auth ticket |
| lobbies | `ISteamMatchmaking` |
| invitations | `ISteamMatchmaking` lobby invites and "Join game" |

Steam-specific extras beyond these capabilities: the
[Workshop](#steam-workshop) (`ISteamUGC`), Web API auth tickets, user and game
names and more; see [Steam-specific API](#steam-specific-api).

## Platform support — desktop only

Steam is backed by `dart:ffi`, so it runs **only on Windows, macOS and Linux**.
It is **not** supported on Android, iOS or web — build each store target for the
platform it ships on.

| Platform | Behaviour |
|----------|-----------|
| Windows / macOS / Linux | Full support. |
| Web | The package entry point exports an **inert stub** on web (`if (dart.library.io)` selects the real FFI provider). Importing the package never breaks `flutter build web` / `dart compile js`, but every member throws `UnsupportedError` — do **not** register Steam on web. |
| Android / iOS | `dart:ffi` compiles, but the Steamworks runtime lib does not exist there, so the constructor throws `UnsupportedError` — do **not** register Steam on mobile. |

To keep the FFI code out of a mobile/web bundle entirely (not just inert), use a
per-platform entry point that never imports this package for those targets — see
the [per-store builds section](https://pub.dev/packages/unified_game_services#per-store-builds-steam-only-epic-only-)
in the facade README.

## Native library — not bundled (important)

Steam is **not zero-config**, and this is inherent to Steamworks, not this
package: pub.dev ships Dart source only, and Valve's license forbids
redistributing the SDK, so the native `steam_api` library is **never delivered
with the package**. Every Steamworks integration (Unity, Godot, …) requires you
to add the native lib yourself.

### One-time dev setup

The transitive `steamworks` package bundles the official redistributables. Copy
the right one into your project and write a dev `steam_appid.txt` with:

```sh
dart run unified_game_services_steam:setup --app-id 480
```

Then make the dynamic loader find it at runtime (it does **not** search the
working directory on macOS/Linux):

| OS | What to do |
|----|------------|
| Windows | Keep `steam_api64.dll` next to the executable / run dir (searched automatically). |
| macOS | `DYLD_LIBRARY_PATH="$PWD" dart run …` or copy `libsteam_api.dylib` to `/usr/local/lib`. |
| Linux | `LD_LIBRARY_PATH="$PWD" dart run …`, copy `libsteam_api.so` to `/usr/local/lib`, or set an rpath. |

In an IDE, set the run config's **working directory** and add the
`DYLD_LIBRARY_PATH`/`LD_LIBRARY_PATH` **environment variable**.

Also: the **Steam client** must be running and logged in (the signed-in user is
the identity — Steam has no username/password login).

### Steamworks SDK version

The bindings in `steamworks` 0.4.10 target Steamworks SDK **1.64**. Use the native
library from that version, in development and in the build you ship:

- **1.65** removed interfaces the bindings need, so sign-in fails.
- **Older versions** lack `GetDownloadedItems`, which 1.64 added, so
  `workshop.getDownloadedItems()` throws `PlatformOperationException`.

The libraries that `setup` copies from `steamworks` 0.4.10 include that function on
Windows, macOS and Linux. If you still get the exception, the loader is finding an
older copy, for example one left in `/usr/local/lib`. Replace it by running `setup`
again, or with the library from SDK 1.64, downloaded from the Steamworks site.

### Production

For a shipped build, distribute the native lib with your app (next to the
executable) under your own Steamworks agreement, and bake the app id into code
(`SteamProvider(appId: …)`, which calls `RestartAppIfNecessary`). **Do not ship
`steam_appid.txt`** — it is a development-only override.

**Never commit the native lib (`steam_api64.dll` / `libsteam_api.dylib` /
`libsteam_api.so`) or `steam_appid.txt` to source control.** Valve's license
does not permit redistributing the SDK; each build copies the redistributable
out of the local pub cache and ships it under your own Steamworks agreement.
(This repo keeps them `.gitignore`d for exactly this reason.)

### Cross-platform bindings

The published `steamworks` ships **Windows** bindings; the same Dart bindings
also work on macOS/Linux for the core API. If you hit ABI issues, regenerate
per-platform bindings from SDK 1.64 with [`tool/README.md`](tool/README.md) and a
`dependency_overrides` entry.

## Install

```yaml
dependencies:
  unified_game_services: ^0.2.2
  unified_game_services_steam: ^0.2.1
```

## Usage

```dart
import 'package:unified_game_services/unified_game_services.dart';
import 'package:unified_game_services_steam/unified_game_services_steam.dart';

// 480 = Spacewar test app
final services = GameServices.initialize(
  providers: [SteamProvider(appId: 480)],
);

await services.signIn();
await services.unlockAchievement('ACH_WIN_ONE_GAME');
await services.submitScore(leaderboardId: 'Feet Traveled', score: 1500);
final board = await services.getLeaderboard('Feet Traveled');
```

### Handling init failures

`signIn()` (first call initializes Steam) maps native init errors to
`SignInFailedException`, keeping the native message and the original error in
`cause`. One case is special: if the game was not launched through the Steam
client, Steam relaunches it and asks this process to quit
(`SteamAPI_RestartAppIfNecessary`). That surfaces as
`SteamRestartRequiredException` (a `SignInFailedException` subclass, Steam-only,
not part of the unified interface). The provider never calls `exit()` itself —
do it in your app:

```dart
try {
  await services.signIn();
} on SteamRestartRequiredException {
  // Steam is already relaunching the game; flush state, then quit.
  exit(0);
} on SignInFailedException catch (e) {
  // e.g. Steam client not running, missing steam_appid.txt.
  print(e.message);
}
```

### One provider per process

Keep one `SteamProvider` for the lifetime of the app. The `steamworks` package
cannot initialize again after a shutdown: once a provider that initialized Steam is
disposed, `signIn()` on a new one in the same process throws
`PlatformOperationException`, and so does any other call that needs Steam.

### Lobbies, invitations and identity tokens

These are part of the unified API, so call them through the facade:

- **Lobbies** — `createLobby`, `joinLobby`, `leaveLobby`, `getLobby`,
  `findLobbies`, `updateLobby` and `setMemberData`. `findLobbies` returns only
  public lobbies, and only the owner can call `updateLobby`.
- **Invitations** — `sendInvitation(lobby, userId)` invites a Steam user. Incoming
  invites and "Join game" clicks arrive as `InvitationReceivedEvent` and
  `JoinRequestedEvent`.
- **Identity token** — `getIdentityToken()` returns a Web API auth ticket as hex.
  It is cancelled after 2 minutes, so verify it right away. Use
  `getWebApiAuthTicket()` to control its lifetime.

See [Lobbies and parties](https://pub.dev/packages/unified_game_services#lobbies-and-parties)
in the facade README for examples.

### Steam-specific API

Beyond the unified API (reach via
`GameServices.provider<SteamProvider>()`):

- `clearAchievement(id)` — clear a single achievement.
- `resetAllStats(includeAchievements: true)` — reset for re-testing.
- `getSteamId64()` — the signed-in user's 64-bit Steam ID
  (`SteamUser()->GetSteamID().ConvertToUint64()`) as a raw `int`.
- `getWebApiAuthTicket({identity})` → `SteamAuthTicket` — request a Web API
  auth ticket for server-side account linking (see below).
- `cancelAuthTicket(handle)` — release a ticket once your backend consumed it.
- `getUserNames(steamIds)` and `getGameName(appId)` — names for Steam IDs and app
  ids (see below).
- `workshop` — the [Steam Workshop](#steam-workshop).

### User and game names

`getUserNames` returns the display names of any Steam IDs, friends or not. IDs that
do not resolve within `timeout` (5 seconds by default) are missing from the map:

```dart
final steam = GameServices.provider<SteamProvider>()!;
final page = await steam.workshop.queryItems();
final names = await steam.getUserNames(page.items.map((i) => i.ownerSteamId));
for (final item in page.items) {
  print('${item.title} by ${names[item.ownerSteamId] ?? 'unknown'}');
}
```

`getGameName` returns the store name of an app id, such as `extra['gameId']` in a
friend's profile, or `null` when it cannot be resolved. It calls the public Steam
Store API over HTTPS and caches the result.

### Link a Steam account to your own backend ("Steam OAuth")

Steam has no OAuth, but it offers an equivalent: a Web API **auth ticket** your
server verifies against Valve. Use it to bind a Steam account to a row in your
own database with anti-spoof trust.

Two tiers, pick by how much trust you need:

- **Local only** — `getSteamId64()` returns the steamID64 directly (same value
  as `PlayerProfile.id`). Fine to display or cache locally, but a client can
  lie about it, so never trust it on a server as proof of identity.
- **Server-verified** — `getWebApiAuthTicket()` returns a `SteamAuthTicket`.
  Send its `.hex` to your backend; only Valve can confirm it maps to a real
  steamID64.

```dart
final steam = GameServices.provider<SteamProvider>()!;
await steam.signIn();

// 1. Client: get a ticket and send the hex to your server.
final ticket = await steam.getWebApiAuthTicket();
await http.post(myBackendUri, body: {'ticket': ticket.hex});
steam.cancelAuthTicket(ticket.handle); // release when your server is done

// 2. Server: verify with your publisher Web API key + app id.
//    GET https://api.steampowered.com/ISteamUserAuth/AuthenticateUserTicket/v1/
//        ?key=<WEB_API_KEY>&appid=<APPID>&ticket=<hex>
//    → response carries the *verified* steamid; store it on the user row.
```

The verified steamID64 is the link key — the client cannot forge it. This is
the recommended path for "log in / link with Steam" against your own service.

### Steam Workshop

`SteamProvider.workshop` (a `SteamWorkshop`) wraps Steam's `ISteamUGC` API:
browse, subscribe, download and publish. It is specific to Steam and not part of
the unified interface. The Workshop API and `getUserNames` were added after
0.2.1; see the [changelog](CHANGELOG.md).

Local reads are synchronous; anything that talks to Steam returns a `Future`.
The examples below use this variable:

```dart
final workshop = GameServices.provider<SteamProvider>()!.workshop;
```

#### Requirements

- Enable the Workshop for your app in the Steamworks admin, set its visibility,
  and set a Steam Cloud quota (preview images are stored there).
- Use the native library from [SDK 1.64](#steamworks-sdk-version).
- Run the Steam client. The first read of `workshop` initializes Steam, so it
  throws like `signIn()` when Steam is not available.
- Test with Spacewar (appId 480), whose Workshop is enabled.

#### Browse

`queryItems` returns one page of 50 items; pages start at 1.

```dart
const query = WorkshopQuery(sort: WorkshopSort.rankedByTrend, trendDays: 7);
final page = await workshop.queryItems(query);
print('${page.totalMatching} items, more: ${page.hasMore}');

final second = await workshop.queryItems(query.copyWith(page: 2));
```

`queryAll` streams the items of every page and requests each page only when it is
needed:

```dart
await for (final item in workshop.queryAll().take(120)) {
  print(item.title);
}
```

`WorkshopQuery.user` reads one of a user's lists, the player's own by default. For
another user pass `accountId`, the low 32 bits of their SteamID64:

```dart
final favorites = await workshop.queryItems(
  const WorkshopQuery.user(list: WorkshopUserList.favorited),
);
```

`getItems` fetches items by id. It sends up to 4 requests of 50 ids in parallel,
keeps the order of the ids and leaves out the ones Steam does not know:

```dart
final items = await workshop.getItems([WorkshopItemId.parse('123456789')]);
```

- Listings return only the beginning of each description. Pass
  `includeLongDescription: true` for the full text. `getItems` returns it in full
  by default; if you give it your own `query`, set the flag there too.
- `WorkshopQuery.copyWith` cannot reset a field to `null`; build a new query for
  that.
- Items carry their author as `ownerSteamId`. Use
  [`getUserNames`](#user-and-game-names) to show a name.

#### Subscribe and download

`download` completes when the files are on disk:

```dart
Future<void> install(WorkshopItemId id) async {
  await workshop.subscribe(id);
  workshop.watchDownload(id).listen((p) => print(p.fraction));
  final info = await workshop.download(id);
  print(info.folder); // .../steamapps/workshop/content/<appId>/<id>
}
```

`download` waits up to 10 minutes by default (`timeout: null` waits forever). The
timeout does not cancel anything: Steam keeps downloading.

At startup, load what the player already has:

```dart
for (final id in workshop.getSubscribedItems()) {
  if (workshop.getItemState(id).isReadyToUse) {
    print(workshop.getInstallInfo(id)?.folder);
  }
}
```

`unsubscribe` is deferred: Steam deletes the files when the game exits, so the
item can still report as installed until then.

#### Publish

`publish` creates an item and uploads its content. To update an existing item, call
`submit` with its id; only the fields you set change.

```dart
WorkshopItemId? created;
try {
  final result = await workshop.publish(
    const WorkshopItemUpdate(
      title: 'My level',
      visibility: WorkshopVisibility.private,
      contentFolder: '/path/to/level',
      previewFile: '/path/to/preview.png',
      tags: ['level'],
    ),
    onCreated: (id) => created = id,
    onProgress: (p) => print('${p.stage} ${p.fraction}'),
  );
  if (result.needsLegalAgreement) {
    // The item stays hidden until the author accepts the Workshop agreement.
    print(result.legalAgreementUri);
  }
} catch (e) {
  // The empty item remains if the upload failed: retry with `submit`, or
  // remove it with `delete`.
  print('Upload failed for ${created?.value}: $e');
}
```

- If `publish` fails after creating the item, an empty item remains. Keep the id
  from `onCreated`. A missing `contentFolder` or `previewFile` is one such failure:
  paths are checked after the item is created.
- Steam cannot cancel an upload, so there is no overall timeout. `submit` and
  `publish` throw `NetworkException` when nothing changes for
  `uploadStallTimeout` (15 minutes by default, `null` disables it). Steam may still
  finish the upload, so check the item before retrying.
- Exceptions thrown by `onProgress` are ignored.

#### Events

`workshop.events` is separate from the unified `events` stream. Its handlers
register the first time `workshop` is read; earlier events are not delivered.

```dart
workshop.events.listen((event) {
  switch (event) {
    case WorkshopItemInstalled(:final id):
      print('installed or updated: ${id.value}');
    case WorkshopDownloadFinished(:final id, :final success):
      print('download of ${id.value} finished, ok: $success');
    case WorkshopItemSubscribed(:final id):
      print('subscribed: ${id.value}');
    case WorkshopItemUnsubscribed(:final id):
      print('unsubscribed: ${id.value}');
    case WorkshopSubscriptionsChanged():
      print(workshop.getSubscribedItems());
  }
});
```

#### Errors

| Exception | When |
|-----------|------|
| `WorkshopException` | Steam answered with an error code: see `eresult`, `isNotFound`, `isAccessDenied` and `isLimitExceeded`. |
| `NetworkException` | No connection, service unavailable, or a timeout: 30 s for most calls, `timeout` for `download`, `uploadStallTimeout` for uploads. |
| `PlatformOperationException` | Steam refused the request, the provider was disposed, or the native library is too old. |
| `ArgumentError` | An update breaks a Steam limit (title 128 characters, description 8000, metadata 5000 bytes), has an invalid tag, or points to a missing file. |

`WorkshopException` extends `PlatformOperationException`, so catch it first:

```dart
Future<void> subscribeTo(WorkshopItemId id) async {
  try {
    await workshop.subscribe(id);
  } on WorkshopException catch (e) {
    print(e.isNotFound ? 'The item is gone.' : 'Steam error ${e.eresult}');
  } on NetworkException {
    print('Steam is not reachable.');
  } on PlatformOperationException catch (e) {
    print(e.message);
  }
}
```

#### Other methods

| Methods | Purpose |
|---------|---------|
| `create`, `submit`, `delete` | Create an empty item, update an item, delete it for good. |
| `getDownloadProgress` | One progress snapshot, or `null` when nothing is downloading. |
| `getDownloadedItems` | Items Steam has downloaded for this app. Needs SDK 1.64. |
| `vote`, `getVote` | Vote an item up or down, read the player's vote. |
| `favorite`, `unfavorite` | Manage the player's favorites. |
| `addDependency`, `removeDependency` | Make an item require another item. |
| `addAppDependency`, `removeAppDependency`, `getAppDependencies` | Make an item require an app or DLC. |
| `startPlaytimeTracking`, `stopPlaytimeTracking` | Record playtime, which feeds the playtime sort orders. |
| `setItemsDisabledLocally`, `setSubscriptionsLoadOrder` | Manage subscribed items on this machine. |
| `pauseDownloads`, `resumeDownloads` | Pause every Workshop download until resumed or the game exits. |

#### Limitations

- **Dispose.** `dispose()` fails pending Workshop calls with
  `PlatformOperationException` and closes `events`. A `SteamWorkshop` you kept
  throws the same exception afterwards. An upload already handed to the Steam
  client may still complete there.
- **Isolates.** Use the Workshop from the isolate that owns the provider.
- **Web.** `workshop` throws `UnsupportedError`, like the rest of the provider.
- **Workshop EULA.** Not covered: the `steamworks` bindings do not expose those
  calls.
- **Struct layouts.** `ISteamUGC` structs are `pack(4)` on Linux and macOS, but the
  `steamworks` bindings read them as `pack(8)`, so this package decodes them by
  offset.
- **Tested platforms.** The full live check
  ([`example/workshop_live.dart`](example/workshop_live.dart) with `--publish`)
  passed on macOS arm64 and on Windows (x64 build, emulated on ARM64). Linux x64
  passed on an earlier revision, before the API was grouped in `workshop`, and has
  not been re-run since.

## Agent skills

- [Steam setup](skills/unified-game-services-steam-setup/SKILL.md) — a
  self-contained guide for agents configuring the facade, native runtime, app ID,
  lifecycle, security, and real-runtime verification.

The package-root `skills/` directory is distributed automatically with the Dart
package; no separate skill publishing step is required.

## Examples & tooling

- [`example/interactive_login.dart`](example/interactive_login.dart) — live
  Spacewar (480) playground.
- [`example/workshop_live.dart`](example/workshop_live.dart) — live Workshop
  check against Spacewar (480); `--publish` creates and deletes a private item.
- [`tool/generate_steamworks.dart`](tool/README.md) — regenerate bindings + copy
  the native lib (`melos run steam:gen`).

## License

MIT — see the [LICENSE](LICENSE) file.

This is an independent, unofficial library, not affiliated with or endorsed by
Valve. **Steam** and **Steamworks** are trademarks of Valve Corporation.

This provider is a thin wrapper over the BSD-3-Clause
[`steamworks`](https://github.com/aeb-dev/steamworks) FFI bindings (© 2022 Ahmet
Enes Bayraktar). It bundles **no** Valve SDK or native binary: Valve's license
forbids redistributing the Steamworks SDK, so the native library is copied out
of your local pub cache at setup time and you must ship it under your own
Steamworks agreement. Full third-party credits and trademark notices are in the
repository's `NOTICE.md`.

