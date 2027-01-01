# Portainer Manager: project notes

This is a Flutter app (iOS/iPadOS and Android) for managing Portainer CE,
covering standalone Docker environments only. It follows AGH Manager
(`../adguardhome`), so keep the same patterns: Riverpod 3 with the legacy
`StateNotifier` API, go_router, dio, hand-written models, `AsyncView`, and
`SectionCard`/`InfoRow` forms. See `README.md` for the architecture and
`docs/portainer-api.md` for verified API behaviour.

## Hard rules

- **Never write to the production Portainer**: the container `portainer` on
  ports 9000/9443 of this host. At most, read `GET /api/system/status`. All
  writes, seeding and integration tests go to `ptr-test` (`docker compose up -d`,
  port 9100). Its Docker is a `docker:dind` sidecar, added over TCP (`dind`) and over the
  sidecar's own socket (`dind-socket`). Never mount the
  host's `/var/run/docker.sock` into the test stack.
- Passwords, JWTs and access tokens live only in `flutter_secure_storage`,
  under the key `srv_<id>_secret` (Cloudflare Access: `srv_<id>_cf_access`). Never log them: `RedactingLogInterceptor` and
  `redactUrl` exist for this.
- **Merging a new `version` in `pubspec.yaml` to `main` releases it**
  (`release.yml`). Raise it only when a release is wanted.
- Don't use the Portainer or Docker logos. The icon is
  `assets/icon/app_icon.svg`.

## Commands

| Command | What it does |
|---|---|
| `scripts/flutter.sh flutter analyze` / `flutter test` | Run in Docker; no local toolchain |
| `scripts/flutter.sh dart format lib test` | Format; CI fails on unformatted code |
| `PTR_TEST_URL=http://localhost:9100 scripts/flutter.sh flutter test test/integration` | Live API tests against ptr-test |
| `python3 scripts/prepare_platform.py` | Re-apply Android/iOS customisations |

## Decisions

- **Why Flutter rather than Expo:**
  - Portainer's :9443 certificate is self-signed.
  - Logs, stats and events are streamed HTTP.
  - The console needs a real terminal widget (`xterm`).
  - All three are straightforward with dart:io/dio and awkward in Expo Go.
- **Console auth goes in WebSocket upgrade headers.** Portainer 2.45 rejects
  the old `?token=` query parameter. `ExecSocket.connect` takes
  `session.authHeaders()`. In password mode, a refused upgrade triggers one
  re-login and a fresh exec.
- **Password mode logs in again once on a 401.** `PortainerAuthInterceptor` is a
  plain `Interceptor`, not a `QueuedInterceptor`, because the retry passes
  through it again. Concurrent logins are merged in `PortainerSession.login`.
- **Stack create and update return while still deploying** (status 3). The
  detail screen polls every 2 s while `deploying`.
- **"Duplicate / edit" starts from the full inspect data.** `ContainerForm.toPlan`
  replaces only the fields that differ from what the form showed at first, so
  devices, health checks, extra networks and the like survive. Never build an
  edited container from the form alone.
- **"Duplicate / edit" with the same name replaces in place**
  (`ContainerDeployer`). The original is renamed `<name>-old-<ts>`, the new
  container is created and connected, the original is stopped, the new one is
  started and has to stay up for a few seconds, and only then is the old one
  removed. On failure the original gets its name back and is restarted. Compose
  labels, aliases, static IP and MAC go along only when replacing.
- **Image updates are detected by comparing digests** (`features/containers/image_updates.dart`),
  because Portainer CE's `image_status` endpoint is Business Edition only. The
  registry digest comes from Docker's `/distribution` endpoint and is cached
  for 30 min per image reference. Portainer's own container is never updated
  from the app.
- **Updates must not need the app to stay open** (`features/updates/`). iOS
  freezes the app seconds after it is left, and Docker drops a pull whose caller
  is gone. So `UpdateQueue` sends Portainer one recreate with `PullImage: true`
  per container, all at once; Portainer finishes them by itself. The updates are
  written to shared preferences first (`UpdateJournal`), and answers that were
  missed are worked out from the container list (`judgeUpdate`). Never go back to
  a loop that waits for one update before it sends the next.
- **That works only over Portainer's local socket.** Over TCP or an agent,
  Portainer's Docker client gives up after 60 s, pull included. There the app
  still pulls first, one by one (`ContainerUpdater`), and says to keep it open.
- **What Portainer's recreate can't bring back is refused beforehand**: `--rm`
  containers, and a name `<name>-old` that is taken. "Update all" also skips
  containers whose network others share, because those keep the old network id.
- **The stack editor loads the stack itself** (`stackForEditingProvider`) and
  looks again before saving, so it can't overwrite a newer version unasked.
  Portainer stores the `prune` value of every update: always send the saved one.
- **Cloudflare Access** (`core/access_token.dart`): an optional service token
  per server, stored under `srv_<id>_cf_access`. `AccessInterceptor` adds its
  headers to requests to the server's own origin only. With a token, redirects
  are never followed, because dart:io would copy the headers to the new host.
  An HTML answer to an API call is always an error.
- **The data model is `PortainerStack`,** so it doesn't clash with Flutter's
  `Stack` widget.
- **Actions on the Portainer container itself** (stop, kill, remove, recreate)
  show an extra warning, because they cut off the app.
