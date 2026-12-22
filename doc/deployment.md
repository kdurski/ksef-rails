# Production web image

## Publish a release

Push a **new Git tag** pointing at a reviewed commit that includes the workflow and all application files. A tag never includes uncommitted changes. Use a Docker-compatible tag such as `v1.0.0`.

```sh
git tag -a v1.0.0 -m "Release v1.0.0"
git push origin refs/tags/v1.0.0
```

[Publish private image](../.github/workflows/publish.yml) builds for `linux/amd64`, starts the image offline with empty profiles, checks health and web authentication, then pushes the Git tag and `sha-<full commit>` to `ghcr.io/kdurski/ksef-rails`. The image path follows the lowercased GitHub repository name. To retry an existing release without moving the Git tag, select **Run workflow** on the default branch and enter the tag. The workflow checks out that tag and records its commit in the image. There is no automatic deployment or floating tag. The workflow uses the repository's `GITHUB_TOKEN` with `contents: read` and `packages: write`.

Before the first release, provision the package privately and grant this repository write access under **Manage Actions access**. A [package created by a workflow](https://docs.github.com/en/packages/managing-github-packages-using-github-actions-workflows/publishing-and-installing-a-package-with-github-actions) can inherit the repository's public visibility. The workflow stops before pushing if it cannot verify that the package is private. After publishing, it rechecks visibility and compares both tags' digests. Keep all credentials, invoice data and host-specific settings outside Git.

## Runtime requirements

The image runs Rails and Thruster on Linux amd64 as UID/GID 1000. Keep server configuration, routing and secrets outside the application repository.

| Setting | Purpose |
| --- | --- |
| `KSEF_HOST` | Hostname used by the browser, without a scheme, port or path. The HTTPS reverse proxy must preserve the host and forward WebSocket upgrades for `/cable`. |
| `SOLID_QUEUE_IN_PUMA=async` | Run the worker, dispatcher and scheduler in Puma. Run one scheduler per set of profiles. |
| TCP port `8080` | Internal HTTP listener behind a TLS-terminating reverse proxy. Restrict access to trusted clients. The application needs outbound HTTPS to KSeF. |
| `/rails/storage` | Writable, persistent local storage for the primary, queue, cache and cable SQLite databases. |

Mount these files read-only and ensure that UID 1000 can read them.

| Container path | Contents |
| --- | --- |
| `/home/rails/.ksef.yml` | [KSeF profiles](../README.md#configuration). Use `profiles: []` for a check without KSeF requests. |
| `/rails/config/master.key` | Rails key matching the encrypted credentials in the image. |
| `/run/secrets/ksef_password` | A strong, unique password on one line for HTTP Basic user `ksef`. Override the path with `KSEF_PASSWORD_FILE` if needed. |

Anyone with the web password can select any configured profile. The browser may cache that password after you sign out of KSeF.

## Data and verification

**Every configured profile syncs in the background.** Stop the previous scheduler, including any macOS LaunchAgent, before switching to real profiles. Keep profile IDs, NIPs and API hosts unchanged. To retain invoice XML and history progress, restore a [consistent SQLite backup](https://www.sqlite.org/backup.html) of the main database into a new volume at `/rails/storage/production.sqlite3` before first startup. Keep encrypted backups off the host.

The default entrypoint runs `db:prepare` before starting Rails. Check that `GET /up` returns HTTP 200 and that `/sessions/new` requires authentication. Verify worker and scheduler heartbeats separately by running this command inside the container.

```sh
sqlite3 /rails/storage/production_queue.sqlite3 'SELECT kind, last_heartbeat_at FROM solid_queue_processes;'
```

With a real profile, verify invoice counts, XML availability and **Sync details** after the next 30-minute cycle.
