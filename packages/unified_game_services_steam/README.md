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

Steam-specific extras beyond these capabilities: the Workshop (`ISteamUGC`),
Web API auth tickets and more; see below.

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
per-platform bindings with [`tool/README.md`](tool/README.md) and a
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

The whole `ISteamUGC` Workshop API is available through
`SteamProvider.workshop` (a `SteamWorkshop`). It is not part of the unified
interface, because no other provider has an equivalent. Local reads are
synchronous; anything that talks to Steam returns a `Future`.

```dart
final steam = GameServices.provider<SteamProvider>()!;
await steam.signIn();

// Browse (50 items per page, pages start at 1).
final page = await steam.workshop.queryItems(
  const WorkshopQuery(sort: WorkshopSort.rankedByTrend, trendDays: 7),
);
print('${page.totalMatching} items, more: ${page.hasMore}');

// Or walk the pages; the next one is requested only when needed.
await for (final item in steam.workshop.queryAll().take(120)) {
  print(item.title);
}

// Subscribe and wait until the files are on disk.
final item = page.items.first;
await steam.workshop.subscribe(item.id);
final install = await steam.workshop.download(item.id);
print(install.folder); // .../steamapps/workshop/content/<appId>/<id>

// What the player already has (local, synchronous).
for (final id in steam.workshop.getSubscribedItems()) {
  if (steam.workshop.getItemState(id).isReadyToUse) { /* load it */ }
}

// Publish a private item and follow the upload.
final result = await steam.workshop.publish(
  WorkshopItemUpdate(
    title: 'My level',
    visibility: WorkshopVisibility.private,
    contentFolder: '/path/to/level',
    previewFile: '/path/to/preview.png',
    tags: const ['level'],
  ),
  onProgress: (p) => print('${p.stage} ${p.fraction}'),
);
if (result.needsLegalAgreement) {
  // The item stays hidden until the author accepts the Workshop agreement.
  print(result.legalAgreementUri); // steam://url/CommunityFilePage/<id>
}
```

Also available on `steam.workshop`: `getItems`, user lists
(`WorkshopQuery.user`), `unsubscribe`, `watchDownload`, `events`, `submit`,
`delete`, votes, favorites, item and app dependencies, playtime tracking,
`setItemsDisabledLocally`, `setSubscriptionsLoadOrder`, `pauseDownloads` and
`resumeDownloads`.

Things to know:

- **Requirements.** Enable the Workshop for the app in the Steamworks admin,
  set the Steam Cloud quota (preview images live there) and the Workshop
  visibility. Test with Spacewar (appId 480). Items stay hidden until their
  author accepts the Workshop legal agreement.
- **Descriptions.** Listings return only the beginning of each description. Pass
  `includeLongDescription: true`, or use `getItems`, for the full text.
- **Unsubscribing is deferred.** Steam removes the files when the game exits,
  so an unsubscribed item can still report as installed.
- **Errors.** A Steam result code becomes `WorkshopException` (with `eresult`);
  no connection, timeout and service-unavailable become `NetworkException`.
  A request Steam refuses outright throws `PlatformOperationException`. Calls that talk to Steam time out after 30 s with `NetworkException`.
  `download` waits up to 10 minutes by default (`timeout:`, `null`
  waits forever) and also throws `NetworkException`; the timeout does not
  cancel anything, Steam keeps downloading.
- **Uploads** cannot be cancelled, so there is no overall timeout. Instead
  `submit` and `publish` throw `NetworkException` when
  nothing changes for `uploadStallTimeout` (15 minutes by default, `null`
  disables it); Steam may still finish the upload, so check the item before
  retrying. Exceptions thrown by `onProgress` are ignored. If
  `publish` fails after the item was created, the empty item
  remains: use `onCreated` to get its id and retry with `submit` or
  remove it.
- **`dispose()`** fails every pending Workshop call with
  `PlatformOperationException` and closes `workshop.events`. A
  `SteamWorkshop` you kept throws the same exception afterwards. An upload
  already handed to the Steam client may still complete there.
- **Struct layouts.** `ISteamUGC` structs are `pack(4)` on Linux and
  macOS, but the `steamworks` bindings read them as `pack(8)`, so this package
  decodes them by offset. Windows does use `pack(8)`. Verified on Linux x64,
  macOS arm64 and Windows (x64 build).
- **One isolate** owns Steam and its callbacks; do not call the Workshop API
  from another isolate.
- The Workshop EULA calls are not wrapped: the bundled `steamworks` bindings
  do not expose them.
- Without the Steam client running, nothing works: initialization fails.

## Agent skills

- [Steam setup](skills/unified-game-services-steam-setup/SKILL.md) — a
  self-contained guide for agents configuring the 0.2.0 facade, native runtime,
  app ID, lifecycle, security, and real-runtime verification.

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

