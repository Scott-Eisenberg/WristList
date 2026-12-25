# WristList

WristList is a native festival journal for iPhone, iPad, and Mac. Discover an edition, save it or log attendance, compare it with editions you’ve attended, and keep a private review in your passport.

## Run locally

1. Open `WristList.xcodeproj` in Xcode with the iOS or macOS 26.5 SDK or later.
2. Select the `WristList` scheme and an iPhone Simulator or My Mac. Choose **Product → Run** (⌘R).
3. Choose **Product → Test** (⌘U) to run Swift Testing and XCUIAutomation on the selected destination. Use an iPhone simulator for the interaction tests.

The app uses SwiftUI and SwiftData. The local journal works offline and requires no package installation or API keys. A fresh store starts with an empty personal history. Existing sample editions and earlier searches are accessible under **Passport → Earlier records** when present.

### Run the community API locally

From the repository root, run this with Python 3.9 or later and SQLite with JSON support:

```sh
python3 -m backend.wristlist --database /tmp/wristlist-development.sqlite3
```

Run the app in Debug on **My Mac** or an iPhone simulator. Debug defaults to `http://127.0.0.1:8765`. The Friends tab supports creating an account, finding an opted-in profile, following, blocking, and managing privacy. For activity, create two local test accounts, enable discoverability on each, follow in both directions, then enable a sharing category and sync an edition. A second device or installation can sign in and sync an empty journal to restore it. For an alternate local port, set `WRISTLIST_API_URL` in the Xcode Run action environment.

```sh
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest -v backend.test_wristlist
```

Start an isolated backend on port `18765` for the two `CommunityTransportIntegrationTests` and the `testCommunityAccountSyncAcrossStores` UI test. These tests skip when the service is unavailable.

```sh
wristlist_qa_dir=$(mktemp -d)
python3 -m backend.wristlist --database "$wristlist_qa_dir/community.sqlite3" --port 18765
```

## Festival data

Eight editions are bundled for offline use. The community API serves a larger organizer-sourced catalog from `backend/catalog.json`. Each event has a stable edition ID. Weekends at the same festival are separate editions and have separate attendance, rankings, and reviews. To correct a catalog record, update the matching entry and keep its ID. For bundled editions, keep `FestivalCatalog.swift` aligned with the API. Once the app has a server catalog, it retains those corrections offline and uses the organizer link as provenance.

Users can add, correct, and remove their own editions. A personal edition can omit dates and venue. The editor checks for matching names, years, locations, labels, and overlapping dates before inserting a likely duplicate. Earlier general lookups can be converted into a personal edition without losing their record ID. Signed-in users can submit missing editions and corrections to a private review queue. The service never publishes or fetches a submitted URL automatically.

Source examples include [Insomniac’s 2026 EDC announcement](https://press.insomniac.com/blog/edc-las-vegas-2026-drops-200-artist-lineup-for-30th-anniversary-this-may), [its 2027 EDC announcement](https://press.insomniac.com/blog/insomniac-announces-12-days-of-edc-2027-dusk-till-dawn-in-las-vegas-may-13-24), [Coachella’s lineup](https://www.coachella.com/lineup), and [Ultra’s festival information](https://ultramusicfestival.com/festival-info).

## Data and sharing

Signing in keeps the current SwiftData journal intact. **Friends → Account and privacy → Sync journal** explicitly transfers active journal entries, including private notes. Earlier archive records and the device’s offline profile fields stay local. An empty device can restore an existing account journal. Revision checks reject divergent edits and preserve both copies. Sync remains manual and an offline journal can link to only one account at a time.

By default, accounts are undiscoverable and activity is private. Sharing can be enabled independently for attendance and rankings, reviews and favorite sets, and saved editions and plans. Shared reviews can include notes, favorite sets, and the overall score. Lineup and atmosphere scores stay in the private journal. The server limits shared activity to discoverable mutual follows and excludes personal editions. A block immediately removes both follow directions. Signing out leaves the device journal in place. Account deletion also revokes sessions and removes account data from the application database. Reviews and annual recaps can be exported as text through the system share sheet.

See [the backend setup guide](backend/README.md) for a hosted environment, operational requirements, and the catalog publishing process.
