# Production web image

## Publish a release

Push a **new Git tag** pointing at a reviewed commit that includes the workflow and all application files. A tag never includes uncommitted changes. Use a Docker-compatible tag such as `v1.1.0`.

```sh
git tag -a v1.1.0 -m "Release v1.1.0"
git push origin refs/tags/v1.1.0
```

[Publish public image](../.github/workflows/publish.yml) builds for `linux/amd64`, checks for private files, starts the image with an isolated PostgreSQL 17 server and empty profiles and tests health and web authentication. It publishes the Git tag and `sha-<full commit>` to `ghcr.io/kdurski/ksef-rails` using the repository's `GITHUB_TOKEN` with `contents: read` and `packages: write`. It then verifies that both tags resolve anonymously to the same digest. The image path follows the lowercased GitHub repository name.

**Anyone can download the image and inspect its contents.** Keep credentials, invoices and host settings outside the build context. The image contains the encrypted Rails credentials file. Supply its key, the KSeF profiles and the web password at runtime.

To retry a PostgreSQL-compatible release without moving the Git tag, select **Run workflow** on the default branch and enter the tag. The workflow checks out that tag and records its commit in the image. There is no automatic deployment or floating tag.

## PostgreSQL

The original `v1.0.0` image uses SQLite. Choose a new image built from a tag that includes PostgreSQL support.

Use one PostgreSQL server with a dedicated login role, `ksef` by default. Give the role ownership of `ksef_prod`, `ksef_prod_queue`, `ksef_prod_cache` and `ksef_prod_cable`. Revoke access to these databases from `PUBLIC`. With `CREATEDB` the role can create missing databases on the server. No superuser or role management privilege is needed. Use a separate password and server for development.

## Runtime requirements

The image runs Rails and Thruster on Linux amd64 as UID/GID 1000. Keep server configuration, routing and secrets outside the application repository.

| Setting | Purpose |
| --- | --- |
| `KSEF_HOST` | Hostname used by the browser, without a scheme, port or path. The HTTPS reverse proxy must preserve the host and forward WebSocket upgrades for `/cable`. |
| `SOLID_QUEUE_IN_PUMA=async` | Run the worker, dispatcher and scheduler in Puma. Run one scheduler per set of profiles. |
| TCP port `8080` | Internal HTTP listener behind a TLS-terminating reverse proxy. Restrict access to trusted clients. The application needs outbound HTTPS to KSeF. |
| `PGHOST`, `PGPORT`, `PGUSER` | PostgreSQL host on the database network, port (default 5432) and login role (default `ksef`). |
| `KSEF_DB_PASSWORD_FILE` | Path to the PostgreSQL password file inside the container. |
| `/rails/storage` | Persistent volume for local Active Storage files. |

Mount these files read-only and ensure that UID 1000 can read them.

| Container path | Contents |
| --- | --- |
| `/home/rails/.ksef.yml` | [KSeF profiles](../README.md#configuration). Use `profiles: []` for a check without KSeF requests. |
| `/rails/config/master.key` | Rails key matching the encrypted credentials in the image. |
| `/run/secrets/ksef_db_password` | PostgreSQL password on one line. Set `KSEF_DB_PASSWORD_FILE` to this path. |
| `/run/secrets/ksef_password` | A strong, unique password on one line for HTTP Basic user `ksef`. Override the path with `KSEF_PASSWORD_FILE` if needed. |

Anyone with the web password can select any configured profile. The browser may cache that password after you sign out of KSeF.

## Data and verification

**Every configured profile syncs in the background.** Stop the previous scheduler, including any macOS LaunchAgent, before switching to real profiles. Keep profile IDs, NIPs and API hosts unchanged. To preserve invoice XML and history when moving from SQLite, [import a snapshot locally](../README.md#import-a-previous-sqlite-installation) first. Use a data-only transfer of invoices, sync ranges, quota events and rate limits to the prepared, empty production tables. Reset the corresponding sequences and verify the imported records before starting the scheduler. Keep encrypted backups outside the application host.

The entrypoint runs `db:prepare` before starting Rails. Check that `GET /up` returns HTTP 200 and that `/sessions/new` requires authentication. Verify worker and scheduler heartbeats separately on `ksef_prod_queue`.

```sql
SELECT kind, last_heartbeat_at FROM solid_queue_processes;
```

With a real profile, verify invoice counts, XML availability and **Sync details** after the next 30-minute cycle.
