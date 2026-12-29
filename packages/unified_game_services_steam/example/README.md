# Steam examples

## Real integration playground (Spacewar / appId 480)

`interactive_login.dart` initializes Steam with the public **Spacewar** test app
(appId `480`) and lets you exercise achievements, scores, leaderboards and
friends against the real Steam backend from a menu.

Options 21-26 cover the Steam Workshop: your subscribed items, browse and
search, subscribe and download with progress, unsubscribe, publish an item from
a folder (private by default) and delete one of your own. Options 25 and 26
write to Spacewar's real Workshop, so keep the visibility on `private` and
delete what you create. Workshop events print as `[workshop] ...` while you
use the menu.

```sh
dart run example/interactive_login.dart
```

> Steam has **no username/password login**. The identity is whoever is signed
> into the running Steam client; `signIn()` just warms that player's stats and
> returns their profile.

## Workshop live check

`workshop_live.dart` runs the Workshop API against a real Steam client. It
queries, then subscribes to, downloads and unsubscribes from one small public item.
With `--publish` it also creates a private item, updates it and deletes it.

```sh
STEAM_LIVE=1 dart run example/workshop_live.dart [--publish] [--app 480]
```

## Requirements

1. **Steam client running** and logged in.
2. **Steamworks native library** beside the executable for your OS:
   `steam_api64.dll` (Windows), `libsteam_api.so` (Linux) or
   `libsteam_api.dylib` (macOS). The easiest way to get it (and the per-platform
   bindings) is:
   ```sh
   melos run steam:gen -- --sdk /path/to/steamworks_sdk
   ```
   which copies the lib into `example/` and writes `steam_appid.txt`. You can
   also copy the lib manually from the Steamworks SDK
   (`redistributable_bin/<platform>/`). Use SDK 1.64; see
   [Steamworks SDK version](../README.md#steamworks-sdk-version).
3. **`steam_appid.txt`** containing `480` in the working directory (the gen tool
   writes this; otherwise create it yourself).

The published `steamworks` package ships Windows bindings; Linux/macOS need the
regenerated bindings + a `dependency_overrides` entry — see
[`../tool/README.md`](../tool/README.md).

## Spacewar test content

| Kind | Ids |
|------|-----|
| Achievements | `ACH_WIN_ONE_GAME`, `ACH_WIN_100_GAMES`, `ACH_TRAVEL_FAR_ACCUM`, `ACH_TRAVEL_FAR_SINGLE` |
| Leaderboards | `Feet Traveled`, `Quickest Win` |

Use menu option **7** (reset all stats + achievements) to start fresh between
runs. Reference: <https://partner.steamgames.com/doc/sdk/api/example>.
