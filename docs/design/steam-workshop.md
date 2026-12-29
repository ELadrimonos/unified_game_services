# Steam Workshop (`ISteamUGC`) for `unified_game_services_steam`

Status: **implemented** in `unified_game_services_steam` (unreleased; see its
CHANGELOG). Verified live against appId 480 on macOS arm64 and Windows (x64 build
emulated on ARM64), and on Linux x64 before the API was grouped in
`SteamProvider.workshop` (not re-run since). Not verified: offline behavior, the
cursor query.

The plan below is kept as written, with the final method names. Where it differs from
the code, "Implementation notes" at the end is right. The `spikes/` probes it mentions
are not in the repository, and its line numbers predate the implementation.

Facts below come from the `steamworks` 0.4.10 sources, the Steamworks SDK
(`public/steam/isteamugc.h`) and the public Steamworks docs
(`/doc/features/workshop/implementation`, `/doc/api/ISteamUGC`). Anything not
verified is marked **[ASSUMPTION]**.

## Goal

Add Workshop as a **Steam-specific extra** on `SteamProvider`, not a
`GameCapability`, following `getWebApiAuthTicket` / `clearAchievement`. v1 covers
the whole `ISteamUGC` surface, enough for a Garry's Mod style game: browse,
subscribe, install, mod management, publish and update.

The consuming app (a Flutter puzzle game) reads `steamapps/workshop/content/<appId>`
by hand today and needs a real API.

## Findings that shape the plan

- **Bindings are complete.** `steamworks/lib/src/generated/interfaces/isteam_ugc.dart`
  covers all of `ISteamUGC` (extension at line 1305), reachable through
  `SteamClient.steamUgc` (`steam_client.dart:101`). No `steamworks_gen` run is needed
  for coverage. The interface version matches the SDK (`STEAMUGC_INTERFACE_VERSION021`,
  `isteamugc.h:416`).
- **Struct packing differs per platform.** `isteamugc.h:17-22` wraps the header in
  `pack(4)` or `pack(8)`. The generated structs are `@Packed(8)` (Windows layout).
  The provider already reads `LobbyCreated_t` by hand for this reason
  (`unified_game_services_steam_base.dart:947-960`). **[ASSUMPTION]** Linux/macOS use
  `pack(4)`, so `CreateItemResult_t`, `DownloadItemResult_t`, `ItemInstalled_t`,
  `RemoteStorage*PublishedFileResult_t` and probably `SteamUGCDetails_t` shift.
  `SubmitItemUpdateResult_t` and `SteamUGCQueryCompleted_t` should match on both.
- **Async model exists.** `_awaitCall` (`...base.dart:1336`) bridges call results to
  `Future`. Its fixed 10 s timeout is too short for uploads and downloads.
- **Callbacks without a handler are dropped** (`steamworks/dispatcher.dart:134-136`,
  `:172`), so event handlers must be registered in `_ensureInit` (`...base.dart:156`).
- **Re-initialization is broken today.** `dispose()` calls `SteamApi.shutdown()`
  (`...base.dart:182`) but `SteamClient._instance` and `Dispatcher._instance` are never
  reset (`steam_client.dart:24`, `dispatcher.dart:24`), so a provider created after a
  `dispose` reuses a shut-down client.

## Design decisions (agreed)

1. **Grouped in `SteamProvider.workshop`** (a `SteamWorkshop`). This replaces the
   flat methods first agreed: they were 30 of the provider's 41 own members and hid
   the rest of the Steam extras in autocompletion. The class has no FFI, so web
   exports the same one and `api.txt` covers it.
2. **`WorkshopItemId` is an extension type over `int`** (`PublishedFileId_t` is a numeric u64).
3. **Pagination:** page-based public API (`WorkshopQuery.page`, `WorkshopPage.hasMore`) plus
   an optional opaque `nextCursor`. Confirm cursor behavior in phase 0 before exposing it.
   Outcome: the cursor was not confirmed, so it is not exposed; `queryAll` walks the
   pages instead.
4. **Events go on a separate `Stream<WorkshopEvent>`.** `GameServiceEvent` is `sealed`
   in `platform_interface` and cannot be extended from another package.
5. **v1 is the full API** (see phase 3b).
6. **No base `GameCapability` for now.** Only Steam would implement it (1 of 9
   providers), which fails the "maps to most providers" rule in `CLAUDE.md`. Revisit when
   a second provider (e.g. a mod.io custom provider) exists.

## Phase 0 results (Linux, appId 480, `spikes/steam_workshop/bin/probe_query.dart`)

- Workshop is enabled for 480: an all-items query returned 6419 items (page of 50).
- `SteamUGCQueryCompleted_t`: Steam reports 280 bytes, equal to the generated
  `sizeOf` (277 rounds to 280 under both packs). The 256-byte `nextCursor` is empty
  for page queries.
- **`SteamUGCDetails_t` is pack(4) on Linux, confirmed.** `steamIdOwner` is a valid
  SteamID64 at offset 8156 (pack 4) and garbage at 8160 (pack 8). The generated
  `@Packed(8)` struct therefore reads every field after `description` wrongly on
  Linux. Decoders must read by offset, as planned. Title (offset 24) is unaffected.
- Allocate callback buffers from `paramSize`, not a guess: a 64-byte buffer for the
  280-byte result corrupted the heap (`double free`).
- `SteamUGCDetails_t` real size on Linux is 9772 bytes (pack 4), not the generated
  9784. `fileSize` is at 9484, `totalFilesSize` at 9764.
- **All UGC callbacks are pack(4) on Linux** (`probe_download.dart`, Steam-reported
  size vs generated `sizeOf`):

  | Struct | Steam | Generated | Real layout |
  |---|---|---|---|
  | `DownloadItemResult_t` (3406) | 16 | 24 | appId@0, id@4, result@12 |
  | `ItemInstalled_t` (3405) | 28 | 32 | appId@0, id@4, legacyContent@12, manifestId@20 |
  | `RemoteStorageSubscribePublishedFileResult_t` (1313) | 12 | 16 | result@0, id@4 |

  Reading these with the generated structs puts `publishedFileId` at offset 8 and
  returns garbage. Offset-based decoders are required, not optional.
- Full flow works: `subscribeItem` -> state 9 (subscribed | needsUpdate) ->
  `downloadItem` -> `ItemInstalled_t` + `DownloadItemResult_t` -> state 5
  (subscribed | installed) -> `getItemInstallInfo` returns the folder
  `steamapps/workshop/content/480/<id>`, size on disk and timestamp.
- After `unsubscribeItem` the state stays 5 until the game exits. This confirms
  that unsubscribe is deferred.
- A single pump loop sees many unrelated callbacks (ids 304, 336, 1040011,
  1270010...). The handler registry must ignore unknown ids safely.
- Still to check: offline behavior, cursor query,
  `CreateItemResult_t` and `SubmitItemUpdateResult_t` sizes (need a publish test).

## Phases

| Phase | Scope | Effort |
|---|---|---|
| 0 | Spike on Linux (see below) | 1-2 d |
| 1 | Foundations + read/consume | 4-5 d |
| 2 | Subscribe, download, events | 3 d |
| 3a | Publish core | 4-6 d |
| 3b | Extended API | 8-10 d |
| 4 | Stub, goldens, docs, example | 3 d |

Total about 4-5 weeks. 3b can ship after 3a if needed.

### Phase 0: spike (in `spikes/steam_workshop/`, package untouched)

1. Generate Linux bindings with
   `dart run tool/generate_steamworks.dart --sdk /path/to/sdk -t linux` and compare
   `sizeof`/field offsets of every UGC struct against the published `@Packed(8)` ones.
2. With the Steam client running and appId 480: `getNumSubscribedItems`, one all-items
   query, `getItemState` / `getItemInstallInfo` on a subscribed item.
3. Check offline behavior (Steam in offline mode): which local reads still work and what
   queries return. **[ASSUMPTION]** local reads work offline.
4. Check the cursor query variant and whether `SteamUGCDetails_t` decodes correctly.
5. Check that Workshop is enabled for appId 480. **[ASSUMPTION]**

Exit criteria: a table of struct layouts per platform, and a go/no-go on reading
structs by offset.

### Phase 1: foundations and read/consume

- Internal `UgcBackend` interface (Dart types only) with `FfiUgcBackend` and a test fake.
- Layout-aware struct decoders as top-level `@visibleForTesting` functions.
- `_awaitCall` gets a configurable timeout (`null` = none) and always releases query
  handles (success, `hasFailed`, timeout).
- Guard against using a shut-down client; fix the `dispose` + re-create case with a failing
  test first.
- `EResult` mapping: `NoConnection`/`Timeout`/`ServiceUnavailable` to `NetworkException`,
  everything else to `WorkshopException(eresult)`. Verify numeric values against
  `generated/enums/eresult.dart`.
- Types: `WorkshopItemId`, `WorkshopItemState`, `WorkshopInstallInfo`, `WorkshopItem`,
  `WorkshopQuery`, `WorkshopPage`, enums.
- Methods: `getSubscribedItems`, `getItemState`, `getInstallInfo`,
  `queryItems`, `getItems` (chunked by 50 **[ASSUMPTION]**).
- Note: `GetItemInstallInfo` marks the item as "used" on the user's account; do not call it
  in a loop just to list items.

### Phase 2: subscribe, download, events

- `subscribe`, `unsubscribe` (the item is removed when the game
  exits, not immediately).
- `download` (waits for `DownloadItemResult_t`, filters by appId),
  `getDownloadProgress`, `watchDownload` (polling).
- `events`: `ItemInstalled_t`, `DownloadItemResult_t`, external
  `RemoteStoragePublishedFileSubscribed/Unsubscribed_t`, `UserSubscribedItemsListChanged_t`,
  all registered in `_ensureInit`.

### Phase 3a: publish core

- `create`, `submit`, `publish` (create + submit),
  `delete`.
- `WorkshopItemUpdate`, `WorkshopUploadProgress` (polling `getItemUpdateProgress`),
  `WorkshopPublishResult.needsLegalAgreement`.
- Tags via `SteamParamStringArray` (manual `char**` allocation).
- Limits: title 128 chars, description 8000, metadata 5000 bytes.
- Submit cannot be cancelled (Steam docs); use no timeout and report progress.
- Use `SteamUtils.GetAppID()` as consumer app id when `appId` is null.
- Legal agreement: expose the flag and a helper to open
  `steam://url/CommunityFilePage/<id>`.

### Phase 3b: extended API

Votes, favorites and follows; item and app dependencies; additional previews
(images/videos); key-value tags; children; item statistics; playtime tracking and
playtime sort orders; Workshop EULA; `setItemsDisabledLocally`,
`setSubscriptionsLoadOrder`, `pauseDownloads`, `resumeDownloads`; content descriptors.

### Phase 4: closing

Web stub, `api.txt` (`melos run api:update`), CHANGELOG, README, the
`unified-game-services-steam-setup` skill, an example under `example/`.
Version: minor bump (additive API).

## Publishing requirements (for the docs)

- Workshop enabled in the Steamworks app admin, plus "Enable ISteamUGC for file transfer".
- Steam Cloud quota configured (preview images live there).
- Workshop visibility set in the app admin; "Everyone" requires the Workshop checklist.
- `CreateItem` takes the game's app id, not a separate tool's.
- Items stay hidden until the author accepts the Workshop legal agreement.
- A separate editor app needs "App Publish Permissions".

## Risks

1. Struct layout per platform (largest). Mitigation: phase 0, offset-based readers.
2. Double initialization and `dispose`. Mitigation: guard plus test in phase 1.
3. Lost callbacks. Register handlers in `_ensureInit`; register call results in the same
   tick as the call.
4. Fixed 10 s timeout. Make it configurable.
5. Leak in the `steamworks` dispatcher failure branches (`dispatcher.dart:139-165`).
   Report upstream.
6. Threads and isolates: one isolate owns Steam and the pump.
   `Dispatcher._instance` is per isolate, so a second isolate would steal callbacks
   **[ASSUMPTION]**. Document it.
7. Mapping 50 `SteamUGCDetails_t` (roughly 10 KB each) runs on the caller's isolate
   (UI isolate in Flutter).
8. Without the Steam client, `SteamAPI_Init` fails and `_ensureInit` throws
   `SignInFailedException`. There is no Workshop API in that case.

## Testing without Steam

- Layout decoders tested with hand-built byte buffers for both layouts, on any OS.
- `FakeUgcBackend` injected through a `@visibleForTesting` constructor
  (same idea as the helpers at `...base.dart:23` and `:31`).
- Call-result bridge behind an interface so tests can complete, fail or time out by hand.
- Optional live script in `example/`, gated by `STEAM_LIVE=1`, against appId 480.

## Open questions

- Is `SteamUGCDetails_t` packed per platform, and is the Linux/macOS pack really 4?
  (phase 0)
  **Answered:** yes on Linux and macOS; Windows uses `pack(8)`.
- Does the cursor query behave as expected, and is it worth exposing? (phase 0)
  **Still open;** not exposed.
- Fix the `dispose` problem here with a guard, or upstream in `steamworks`?
  **Answered:** a guard here; the upstream report is still open.
- Should the package offer a no-Steam folder reader, or does the app keep its own?
  **Still open;** the package has none.
- Version number of the release. The plan proposed 0.3.0. **Still open.**

## Implementation notes (what was built, and where it differs from the plan)

- **Layout.** `lib/src/workshop/`: `workshop_models.dart` (public, pure Dart, also
  exported on web), `ugc_layout.dart` (offset decoders and `UgcStructShape`),
  `ugc_backend.dart` (interface), `ffi_ugc_backend.dart` (real SDK),
  `steam_workshop.dart` (public API and logic: chunking, errors, download wait),
  `workshop_validation.dart` and `workshop_errors.dart` (internal helpers).
  On web `SteamProvider.workshop` throws `UnsupportedError`.
- **No `part` files.** A `part` cannot add methods to a class, and an extension
  would not appear in `api.txt` or the stub. The provider only has the `workshop`
  getter.
- **Queries.** `queryAll` streams every page, asks for the next one only when the
  listener needs it, skips items already emitted and stops after three empty pages in
  a row. `getItems` sends up to 4 requests of 50 ids in parallel. Listings return
  shortened descriptions unless `includeLongDescription` is set; `getItems` sets it by
  default.
- **`getUserNames`** was added next to the Workshop, on `SteamProvider`, because items
  only carry the author's Steam ID.
- **Refusals throw.** `setItemsDisabledLocally` and `setSubscriptionsLoadOrder` throw
  `PlatformOperationException` when Steam refuses.
- **SDK version.** The bindings need SDK 1.64: 1.65 removed interfaces they use, and
  `getDownloadedItems` needs a function 1.64 added. With an older library it throws
  `PlatformOperationException`.
- **`_awaitCall` was left alone**, with its 10 s timeout. The Workshop backend has its
  own call bridge, with a timeout per call.
- **Use after `dispose()`.** Callers can keep a `SteamWorkshop`, so every backend
  access is guarded and throws `PlatformOperationException` once disposed.
- **Backend created lazily** when `workshop` is first read, not in `_ensureInit`, so
  providers that never use the Workshop register no handlers. Events before that
  first call are not delivered (documented).
- **Failed call results.** The `steamworks` dispatcher drops a failed call result
  without invoking the handler (`dispatcher.dart:134-136`), which would hang an
  upload forever. The backend polls `IsAPICallCompleted` every 500 ms to turn that
  into an error. **Verified** with `spikes/steam_workshop/bin/probe_consumed.dart`
  (a call consumed by the dispatcher without delivery): `IsAPICallCompleted`
  then returns `completed = true` with the failed flag set, so the poll sees it.
  `GetAPICallFailureReason` is useless for this: it returns `InvalidHandle` for a
  call that is still pending as well. Other calls time out after 30 s.
- **Uploads** have no overall timeout (Steam cannot cancel them). The service
  throws `NetworkException` after `uploadStallTimeout` (15 min) without any
  change in stage or byte counters. The upload may still finish in the Steam
  client: a `dispose()` mid-upload did not stop a 30 MB upload that was already
  handed to it.
- **`dispose()`** aborts every pending call (`_pendingAborts`), so futures fail
  with `PlatformOperationException` instead of hanging and no timer touches the
  shut-down SDK. Verified live: `dispose()` during a 30 MB upload failed the
  future in 5 ms and the process exited. A query handle is not released if the
  request may still be in flight (timeout, dispose).
- **Download wait** listens to `DownloadItemResult_t` and also polls the item
  state every 250 ms, so a missed event cannot hang it.
- **`dispose` fix.** Cannot be fixed here: `SteamClient._instance` and
  `Dispatcher._instance` are private to `steamworks`. A second provider after a
  `dispose` now throws a clear `PlatformOperationException` instead of calling
  into a shut-down SDK. Reporting upstream is still open.
- **Workshop EULA** is not wrapped: `ISteamUGC` in the bundled bindings has no
  `GetWorkshopEULAStatus`.
- **Follows** have no write API in `ISteamUGC`; the followed list is readable with
  `WorkshopQuery.user(list: WorkshopUserList.followed)`.
- **Live results (appId 480, Linux x64)**, `example/workshop_live.dart --publish`:
  queries (all items, details by id, text search, user list), subscribe, download,
  install info, unsubscribe, create + upload (private, with folder, tags,
  metadata, key/value tags), read back, update title, favorite/unfavorite, vote
  read, playtime start/stop, app dependency add/read/remove, delete. All ok.
  An app cannot depend on itself (Steam refuses the call). This run predates the
  grouping in `SteamProvider.workshop`.
- **Live results (appId 480, macOS arm64 and Windows x64 build emulated on ARM64)**:
  the full `example/workshop_live.dart --publish` passes on the current version.
- **Still open:** offline behavior, the cursor query variant (not exposed), votes and
  item dependencies on items the account does not own (not run live, to avoid
  changing other people's items), upstream report of the dispatcher leak and
  `_instance` issues, the release version number.
