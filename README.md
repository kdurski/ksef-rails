# KSeF

KSeF client with a Rails web interface for browsing locally synced invoices and an experimental terminal interface.

## Project Status

- Terminal UI based on RatatuiRuby for previewing invoices
- Rails Web UI backed by PostgreSQL and Solid Queue.
- Both interfaces use the same KSeF client and invoice parser.

## Current Capabilities (TUI)

- Token-based authentication with KSeF API.
- Interactive invoice list and detail view.
- Debug/API inspection views.
- Profile-based configuration from `~/.ksef.yml`.

## Current Capabilities (Web)

- Profile-based sign-in and session handling.
- Monthly dashboard with purchase totals, top suppliers, latest invoices and a six-month chart of invoice counts.
- Local invoice list, date filters, CSV export and invoice details.
- Automatic history and recurring updates for received invoices, with per-profile progress and optional manual sync.
- XML downloads and browser-generated PDFs from stored documents.
- Invoice previews show sale dates or billing periods, payment and bank details, and expandable notes and KSeF metadata. Copy the KSeF ID or an account number with **Copy**.
- Payment status reflects what the issuer reported at issue time. **Unknown** means the invoice does not confirm payment.
- An asterisk marks calculated line amounts. The preview uses the reported amounts first and rounds VAT calculated from a rate to two decimal places. Invoice totals always come from the stored summary.
- The list marks corrections with an amber **Correction** badge. In the preview, click the original invoice number or KSeF ID to open it in the active profile, even outside the list date range. Unsynced originals show their ID without a link.
- Corrections show differences for unambiguous before/after pairs.

## Web PDF Notes

- The PDF download button uses the official [KSeF browser generator 1.1.54](https://github.com/CIRFMF/ksef-pdf-generator/releases/tag/1.1.54). The bundle header records its source commit, build commands and license notices.
- The generated bundle is vendored in `vendor/javascript/ksef_pdf_generator.js` and pinned through importmap.
- No extra JavaScript build step is required in app development to use this PDF feature.

## Requirements

- Ruby 4.0.10 and Bundler 4.1.3
- PostgreSQL with a login role that owns the application databases.
- Access to KSeF API credentials (NIP + token).

## Install Dependencies

Use the Ruby version in `.tool-versions`, then install the locked dependencies:

```bash
asdf install
gem install bundler -v 4.1.3
bundle install
```

If asdf does not list Ruby 4.0.10, update the Ruby plugin with `asdf plugin update ruby` and rerun `asdf install`.

Building the TUI gem from source on macOS requires Rust (`cargo`) and Xcode Command Line Tools.
The lockfile includes `rb_sys` 0.9.130, which fixes the empty library identifier that can prevent `ratatui_ruby` from loading on macOS.
If an older build is already installed, rebuild it after installing dependencies:

```bash
bundle pristine ratatui_ruby
bundle exec ruby -r ratatui_ruby -e 'puts "Extension loads OK"'
```

## Configuration

Create `~/.ksef.yml`:

```yaml
settings:
  locale: "en"
  default_host: "api.ksef.mf.gov.pl"
  max_retries: 3
  open_timeout: 10
  read_timeout: 15
  write_timeout: 10

default_profile: "Production"
profiles:
  - name: "Production"
    nip: "1111111111"
    token: "prod-token"
  - name: "Test"
    nip: "2222222222"
    token: "test-token"
    host: "api-test.ksef.mf.gov.pl"
```

## PostgreSQL

Development uses `ksef_dev`, `ksef_dev_queue`, `ksef_dev_cache` and `ksef_dev_cable`. Tests run against `ksef_test` and disposable parallel test databases. Production has a separate PostgreSQL server and password.

Rails defaults to `ksef` on `127.0.0.1:5432`. Set `PGHOST`, `PGPORT` or `PGUSER` to override these defaults. If needed, create the role once as a database administrator and set its password at the prompt.

```sh
createuser --login --createdb --no-superuser --no-createrole --pwprompt ksef
```

Save the password on one line in `~/.config/ksef/db_password` with mode `0600`, or point `KSEF_DB_PASSWORD_FILE` at a different file. This works with the macOS LaunchAgent. When no password file is configured or present, libpq can use its usual credentials. Keep database passwords out of Git. The role needs `CREATEDB` to create missing databases and parallel test databases. If an administrator creates the databases, make `ksef` the owner and revoke `PUBLIC` access to the application databases.

### Import a previous SQLite installation

Stop the web process and workers, including the macOS service if it is running. Keep the original databases until the import has been verified. Run this once against empty development tables.

```sh
umask 077
snapshot=$(mktemp -d "$PWD/storage/pre-postgres.XXXXXXXX")/primary.sqlite3
sqlite3 storage/development.sqlite3 ".backup '$snapshot'"
SKIP_TEST_DATABASE=1 bin/rails db:prepare
bin/rails runner script/import_sqlite.rb "$snapshot"
```

The importer verifies invoices including XML, sync ranges, quota events and rate limits in one PostgreSQL transaction. It skips logins, API logs and transient Solid data. Sign in again after restarting. Avoid running two schedulers for the same profiles.

## Production web image

[Release and runtime instructions](doc/deployment.md) cover publishing the Linux image to GHCR, mounting secrets and preserving PostgreSQL data. Maintain server configuration separately. Production requires a separate web password before profile selection.

## Run the web app in development

Check the profiles in `~/.ksef.yml` before starting. **Development syncs every configured profile, including any pointing at production KSeF**, even when nobody is signed in. Use test profiles only if you want to avoid production requests. Give each profile a stable, unique `id`. When omitted, the ID is derived from the profile name.

```bash
bin/dev
```

Open [localhost:3000](http://localhost:3000) and select a profile. `bin/dev` prepares the development databases, then starts Rails, the Tailwind watcher and `bin/jobs`. Solid Queue runs sign-in and sync jobs. Solid Cable delivers login status across processes. Running only `bin/rails server` leaves jobs waiting for a worker.

The app stores invoice data and XML in `ksef_dev`. Treat database backups as sensitive. The web session requires a configured profile and expires with the KSeF access token. Local records are scoped by profile ID, host and NIP.

### Run at login on macOS

With the project's Ruby installed through asdf and dependencies installed, stop any foreground `bin/dev` for this checkout, then run the following as your macOS user.

```bash
PORT=4000 bin/macos-service install
```

Open [localhost:4000](http://localhost:4000). The `local.ksef.dev` LaunchAgent starts `bin/dev` immediately and at login. It restarts the stack if it exits. Closing Terminal or locking the screen leaves it running. Sync pauses during sleep and stops at logout. **Every configured profile continues to sync in the background**, including production profiles.

```bash
bin/macos-service status
bin/macos-service restart
bin/macos-service stop     # Until you start it again or log back in
bin/macos-service start
```

Process output goes to `log/launchd.log`. Treat it as sensitive. The installer records the checkout path, asdf paths and port in `~/Library/LaunchAgents/local.ksef.dev.plist`. To change them, stop the service and run the install command again. To uninstall, stop the service and remove that plist.

### Dashboard

Use the arrows or select a bar to change months. **View invoices** and **Export CSV** use the same KSeF storage dates as the dashboard. Amber dots mark months with unchecked dates through yesterday. Open **Sync details** to see progress.

The dashboard reads only local summaries for the active profile. It includes signed corrections and shows gross, net and VAT totals separately per currency. A dash means an amount is missing or invalid. Invoices without a currency count toward volume only. The supplier ranking groups by NIP, falling back to the seller name when the NIP is missing.

### Syncing invoices

- Every 30 minutes the scheduler queues two jobs per configured profile. The first refreshes received invoices from 30 days ago through today. The second fills unchecked dates back to [1 January 2022](https://ksef.podatki.gov.pl/informacje-ogolne-ksef-20/podstawy-prawne-oraz-kluczowe-terminy/), newest first, in windows of up to 99 days. Both run without a web login.
- The first run after upgrading checks existing profiles too. Previously saved invoices are reused, but their presence alone cannot prove that a date range was fully checked. PostgreSQL tracks coverage by profile ID, KSeF host and NIP. A range counts once every page succeeds, even if it contains no invoices. History resumes from the saved page after a quota pause or on the next scheduled run after an interruption.
- **Invoices** shows automatically refreshed progress for the active profile across all dates. The first bar counts calendar days checked through yesterday. Today's invoices are part of the rolling refresh. The second bar counts XML files saved for invoices discovered so far. More invoices may appear as older dates are checked. Retry times use Warsaw time.
- The list defaults to the current month through today. Use the arrows beside **KSeF storage dates** to move one month at a time, or open the selector and pick a year and month. Months are available from January 2022 through the current month. For a custom range or the last 30 days, the arrows use the month of the end date as their starting point. Choose **View all dates** to see all locally saved invoices.
- To recheck specific dates now, select a range and confirm **Sync selected dates**. This queues a job for the signed-in profile. Reload the list to see newly saved invoices.
- Filters use the KSeF permanent storage date in Warsaw time. Records missing that timestamp use the issue date. The list, CSV export, invoice details and downloads read from PostgreSQL. Opening them never contacts KSeF.
- The sync job and TUI follow all metadata pages. If KSeF truncates the result, they continue from the last storage timestamp and deduplicate by KSeF number. The job saves each page so the web list and CSV can show partial results while it waits for quota.
- XML downloads are queued when the list finishes or pauses for quota. While XML is pending, the summary and CSV are available. Line items and XML/PDF downloads appear once XML has been saved.

### KSeF request limits

Sync jobs read `GET /v2/rate-limits` after authentication and cache the effective limits in PostgreSQL for 15 minutes. If discovery is unavailable, the app uses the last known limits or the [published defaults](https://github.com/CIRFMF/ksef-api/blob/main/limity/limity-api.md).

| Request group | Per second | Per minute | Per hour |
| --- | ---: | ---: | ---: |
| Individual XML downloads | 8 | 16 | 64 |
| Metadata queries | 8 | 16 | 20 |

These are rolling windows. Each attempt counts, including retries. Workers share counters across profiles with the same KSeF host and NIP. Authentication and global limits apply across NIPs on the same host, assuming one outbound IP. The API reports ceilings, so this app tracks its own usage. Other applications can consume the same allowance.

When the hourly metadata limit exceeds two, the history job leaves two requests available for recent invoices. The worker can wait up to about a second to reuse a session. For longer pauses Solid Queue schedules the next job when capacity returns, with a one-second margin. HTTP 429 defers the affected requests according to `Retry-After` (60 seconds if missing). Rate limiting does not mark a document as failed.

## Run TUI

From project root:

```bash
rake tui
```

Pass a profile ID or name to select it explicitly.

```bash
rake "tui[Test]"
```

You can also use the `PROFILE` environment variable.

```bash
PROFILE=Test rake tui
```

The task argument takes priority over `PROFILE`. If neither is set, the app uses the configured current or default profile. An unknown explicit profile stops startup before any connection. If your shell does not auto-activate bundle context, use `bundle exec rake tui`.

## Keyboard Shortcuts

| Key | Action |
| --- | --- |
| `c` | Connect to KSeF |
| `r` | Refresh invoices |
| `p` | Profile selector |
| `Shift+D` | Debug view |
| `L` | Toggle locale |
| `Enter` | Open details |
| `Esc` | Back |
| `q` | Quit |

## Screenshots

### Main View (Disconnected)

![Main TUI view before connecting to KSeF](doc/tui-main-empty.png)

### Invoice List (Connected)

![Invoice list after connecting to KSeF](doc/tui-invoices-list.png)

### Profile Selector

![Profile selection dialog](doc/tui-profile-selector.png)

### Invoice Detail

![Detailed view of selected invoice](doc/tui-invoice-detail.png)

### Debug View

![Debug/API logs view](doc/tui-debug-view.png)

## Tests

Run the Rails suite and the separate system tests (headless Chrome):

```bash
bin/rails test
bin/rails test:system
```

## Roadmap

- Complete Rails Web UI
- Add notifications for new invoices  
  - email notifications
  - SMS notifications
- Add monitoring and alerts for failed syncs.

## License

MIT - see `LICENSE`.
