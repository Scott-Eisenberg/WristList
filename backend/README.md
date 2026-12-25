# Community service

The WristList API uses Python and SQLite. The development server has no third-party dependencies or service charges. Run it on loopback as described in the [app README](../README.md). Use a new database for automated or manual QA. The app never needs a provider API key.

## Prepare a hosted environment

1. Choose a host with Python, a durable filesystem, and an HTTPS domain. Budget for the host, domain, backups, and moderation. SQLite suits a single deployment with durable storage. A horizontally distributed service needs a database and rate-limit design that supports it.
2. Run the WSGI callable under a supported WSGI server, bound to loopback, with an unprivileged service account. For example, install Gunicorn in an environment you manage and start it as follows. Initialize the data directory with restricted permissions and set the service umask to `0077`.

   ```sh
   export WRISTLIST_DATABASE=/var/lib/wristlist/community.sqlite3
   gunicorn --bind 127.0.0.1:8765 --workers 1 --threads 4 backend.wristlist:app
   ```

3. Terminate HTTPS at a reverse proxy and forward only `POST /v1/action`. Set a 2 MiB body limit, request timeouts, and client-IP rate limits before the app. To apply the API’s in-process limits per client, configure the proxy to overwrite `X-WristList-Client-IP` with the actual client IP and set `WRISTLIST_TRUST_LOOPBACK_PROXY=1` on the API process. Enable this only when the upstream is reachable exclusively through that loopback proxy. Configure an encrypted persistent volume, SQLite-consistent backups and restore drills, log redaction, and service health monitoring. Review backup retention against the account deletion policy.
4. Set `WRISTLIST_API_URL` to the HTTPS origin in the Xcode build configuration used for distribution. This resolves the `WristListAPIURL` Info.plist value. The app accepts cleartext only for loopback in Debug. Release builds without an HTTPS origin keep the journal usable offline and show accounts as unavailable.
5. Before public availability, add an account recovery and abuse-handling process and staff the report queue. This implementation uses username and password, with no email verification, password reset, MFA, or moderator dashboard. Verify TLS, device permissions, and privacy disclosures on the intended hosted environment.

## Catalog and moderation

The primary catalog is reviewed organizer data in `catalog.json`. Assign a durable `catalog-…` ID to each edition or weekend, keep it through corrections, and share a series ID only for the same recurring event. The service rejects duplicate IDs and same-series start-date duplicates. Confirm dates and venue against the organizer before publication. Leave the lineup empty when its source is unavailable. Restart the API to load a revised catalog. Retain IDs referenced in journals when auditing changes.

Use the following commands under the service account against the local database. Reports and suggestions are private queues. Treat source links and text as untrusted and verify organizer claims independently.

```sh
python3 -m backend.wristlist --database "$WRISTLIST_DATABASE" --moderation event-requests
python3 -m backend.wristlist --database "$WRISTLIST_DATABASE" --moderation reports
```

An operator can suspend a reported account with `--disable USERNAME` after reviewing the report. Suspension revokes its sessions and hides its profile and activity. Suggestions stay out of discovery until an operator checks and adds them to the catalog.

Ticketmaster’s Discovery API is a potential source of leads and identifiers for ticketed events. It requires an API key and compliance with its terms and quotas. Its coverage and date quality should be audited before integration. MusicBrainz represents festivals and recurring series with separate IDs and can help reconcile historical editions. Neither provider is enabled. The current publishing workflow uses organizer links and accepts user submissions for review. [Ticketmaster Discovery API](https://developer.ticketmaster.com/products-and-docs/apis/discovery-api/v2/) · [Ticketmaster terms](https://www.developer.ticketmaster.com/support/terms-of-use/) · [MusicBrainz event guidelines](https://musicbrainz.org/doc/Style/Event)
