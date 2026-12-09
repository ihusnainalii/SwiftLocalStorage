# Testing iCloud sync in the demo

The demo syncs **notes** through your private iCloud with `CloudKitSyncAdapter`. The catalog
cache stays on each device. Sync is off in the default build, because it needs your own Apple
developer team and iCloud container.

## One-time setup

1. In Xcode, open `SwiftLocalStorageDemo.xcodeproj` and select the **SwiftLocalStorageDemo** target.
2. **Signing & Capabilities:**
   - set your **Team**;
   - add **iCloud**, tick **CloudKit**, and create or select a container, for example
     `iCloud.com.yourname.SwiftLocalStorageDemo`;
   - add **Background Modes** and tick **Remote notifications**, so changes arrive while the app
     runs.
3. **Build Settings:** set `SLS_CLOUDKIT_CONTAINER` to the same container identifier.
4. Build and run. In **Settings → iCloud sync**, the toggle is now enabled.

The CloudKit schema (one record type, `SLSRecord`) is created automatically in the development
environment on the first save.

## Scenarios

Use two devices or simulators signed in to the **same Apple ID** (Settings → Apple Account), with
sync turned on in both. "A" and "B" are the two devices.

| # | Do | Expect |
|---|---|---|
| 1 | Create a note on A | It appears on B (pull to refresh or **Sync now** if it hasn't arrived after a few seconds) |
| 2 | Edit it on B | A shows the edit |
| 3 | Delete it on A | It disappears on B |
| 4 | Turn on airplane mode on A, edit note X on A and B, then reconnect A | Both end with the later edit (last writer wins) |
| 5 | Delete note Y on A while editing Y on B (offline), then reconnect | Y comes back with B's edit (an edit beats a delete) |
| 6 | Create a note while offline, then reconnect | It uploads |
| 7 | Change the catalog cache on A | Nothing changes on B (the cache is device-local) |
| 8 | Turn sync off on A, create a note, turn it on again | The note uploads |
| 9 | Sign out of iCloud on A | Status shows an account change; A keeps its notes and stops syncing |
| 10 | Delete the app's data in Settings → Apple Account → iCloud → Manage Storage | The next sync re-creates the zone and uploads A's notes again |

Watch the **Inspector** tab: sync applies show up as live changes, like local writes.

## Before shipping an app

- In the CloudKit Console, **deploy the schema to production**. Production containers don't create
  record types on the fly.
- Remember that the sync API is a **preview** (`@_spi(SwiftLocalStorageSync)`) and may still change.
