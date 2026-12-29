# Changelog

## 0.3.0

- **Steam Workshop (`ISteamUGC`)** through `SteamProvider.workshop`, a `SteamWorkshop` (Steam-specific, not part of the unified interface):
  - Browse: `queryItems` (all items or a user's lists with `WorkshopQuery.user`; sort, text search, tags, key/value tags, trend window, playtime stats, language, cache) in pages of 50, `queryAll` (a stream over every page), `getItems` (up to 4 requests in parallel). Listings return shortened descriptions unless `includeLongDescription` is set; `getItems` returns them in full by default.
  - Consume: `subscribe`, `unsubscribe`, `download`, `getDownloadProgress`, `watchDownload`, `getSubscribedItems`, `getItemState`, `getInstallInfo`, `getDownloadedItems`, `events`.
  - Publish: `create`, `submit`, `publish` (progress, legal-agreement flag), `delete`.
  - Extended: votes, favorites, item and app dependencies, playtime tracking, `setItemsDisabledLocally`, `setSubscriptionsLoadOrder`, `pauseDownloads`, `resumeDownloads`.
  - Errors: `WorkshopException` (Steam result code), `NetworkException`, and `PlatformOperationException` when Steam refuses a request. Every timeout is a `NetworkException`, including `download`'s (default 10 minutes, does not cancel Steam's download).
  - `getDownloadedItems` throws `PlatformOperationException` when the `steam_api` library predates SDK 1.64, which added the function. Use the SDK the `steamworks` bindings target (1.64 for 0.4.10): 1.65 removed interfaces they need.
  - Uploads have no overall timeout (Steam cannot cancel them); `uploadStallTimeout` (default 15 minutes) throws `NetworkException` when stage and byte counters stop changing.
  - `dispose()` fails pending Workshop calls with `PlatformOperationException` and closes `workshop.events`, instead of leaving them hanging. A `SteamWorkshop` used after that throws too.
  - UGC structs are decoded by offset: they are `pack(4)` on Linux and macOS, but the `steamworks` bindings read them as `pack(8)`. Verified against Spacewar (480) on macOS arm64 and Windows (x64 build emulated on ARM64, `pack(8)`), and on Linux x64 before the API was grouped in `SteamProvider.workshop`.
  - Not covered: Workshop EULA (missing from the `steamworks` bindings).
- `getUserNames`: display names for any Steam IDs, friends or not (for example the owners of Workshop items).
- Fix: using a new `SteamProvider` after another one was disposed in the same process now throws a clear `PlatformOperationException` on the first call that needs Steam, instead of calling into a shut-down Steamworks SDK. The `steamworks` package cannot re-initialize.
- Docs: the pubspec `documentation` URL now points to the Steam page of the website.

## 0.2.1

- `getCurrentPlayer`, `signIn` and `getFriends` return richer profiles: the 184x184 avatar as PNG (`avatarBytes`), `Level N` as `title`, `presence` mapped from Steam rich presence, and `extra` with `steamId`, `personaState`, `steamLevel`, `nickname`, `gameId`, `lobbyId` and the raw `richPresence` map.
- Limitation: Steam only exposes a friend's rich presence while they play the same app id as your game; friends in other games get `presence == null` (use `extra['gameId']` and `getGameName`).
- `getFriends` requests friends' rich presence and waits up to 5 s for avatars Steam is still loading.
- `events` emits `FriendPresenceChangedEvent` when a friend comes online or offline, changes status, game, name, avatar or rich presence.
- Add `SteamProvider.getGameName(appId)` (Steam-specific): resolves an app id to its store name through the public Store API, cached.
- Docs: `SteamProvider(appId: ...)` relaunches the app through Steam when it was not started by Steam. For local development leave `appId` null and use `steam_appid.txt`.

## 0.2.0

- `getPlayerScore()` returns the signed-in player's entry and global rank (one-entry `globalAroundUser` window); it used to throw `CapabilityNotSupportedException`.
- `getStats()` returns the integer stats declared in the facade's `UnifiedStatTable` (Steamworks cannot enumerate stats; empty without a table); it used to throw `CapabilityNotSupportedException`.
- Docs: add the public `unified-game-services-steam-setup` agent skill for
  runtime setup, facade wiring, lifecycle, security, and live-vs-mock validation;
  link it from the README and align installation examples with 0.2.0.
- Fix: `getStat`, `setStat` and `incrementStat` now map the key through `resolveStatId`, so `UnifiedStatTable` mappings apply; `StatUpdatedEvent` carries the resolved id.
- Fix: the web stub now declares `getSteamId64` (throws `UnsupportedError`), matching the native `SteamProvider` API.
- **Breaking:** removed `SteamProvider.registerWith(...)`; construct the provider (`SteamProvider(...)`) and pass it to `GameServices.initialize(providers: [...])`.
- **Lobbies and invitations** via `ISteamMatchmaking` (`lobbies`, `invitations`):
  create (lobby or party), join, leave, get, find, update, member data, invite,
  lobby events, and `InvitationReceivedEvent` / `JoinRequestedEvent` from Steam
  invites and "Join game". `Lobby.joinToken` is the lobby's Steam id.
  - `findLobbies` returns public lobbies worldwide (Steam does not search
    friends-only or private lobbies).
  - Steam cannot read a lobby's type or list a member's data keys, so the
    provider stores two reserved entries (`ugs_vis` in lobby data, `ugs_md` in
    member data) and hides them from `Lobby.data` / `LobbyMember.data`.
  - Linux and macOS: `LobbyCreated_t` is read by hand, because Steam packs
    callback structs to 4 bytes there and the generated struct assumes 8.
  - `dispose()` leaves the lobbies it joined so other members see the player go
    right away.
- **Identity token:** `getIdentityToken()` (`identityTokens`) returns a Steam Web
  API auth ticket as hex for `ISteamUserAuth/AuthenticateUserTicket`. The ticket
  handle is cancelled 2 minutes after the call, so verify it right away. Use
  `getWebApiAuthTicket()` for control over the handle.
- `example/interactive_login.dart`: options 12 to 20 (identity token and
  lobbies, including inviting a friend from a numbered list).
- Verified on Linux against a live Steam client (lobbies, invitations to
  friends, identity ticket).
- Implements the new `providerId` contract of `unified_game_services_platform_interface` 0.2.0; version aligned with the workspace.

## 0.1.0

Initial release.

- Steam provider backed by the pure-Dart Steamworks FFI bindings
  (`package:steamworks`). Desktop only; web builds get a conditional-export
  stub that throws `UnsupportedError`.
- Achievements, leaderboards, stats, cloud save (Remote Storage), friends and
  rich presence.
- Steam-specific account-linking API: `getSteamId64()`,
  `getWebApiAuthTicket()` (returns `SteamAuthTicket`) and `cancelAuthTicket()`
  for backend verification via the Steam Web API `AuthenticateUserTicket`.
- Init errors from `steamworks` are mapped: `SteamInitializationError` keeps its
  native message in `SignInFailedException`; `SteamRestartAppIfNecessaryError`
  becomes `SteamRestartRequiredException` (Steam-specific, extends
  `SignInFailedException`). Requires `steamworks ^0.4.10`.
- All Steam async call-results carry a 10s timeout so operations fail with
  `NetworkException` instead of hanging when Steam never replies.
- `dart run unified_game_services_steam:setup` copies the Steamworks
  redistributable and writes `steam_appid.txt` for local development.
