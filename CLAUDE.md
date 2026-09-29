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
  port 9100). Its Docker environment is a `docker:dind` sidecar. Never mount the
  host's `/var/run/docker.sock` into the test stack.
- Passwords, JWTs and access tokens live only in `flutter_secure_storage`,
  under the key `srv_<id>_secret`. Never log them: `RedactingLogInterceptor` and
  `redactUrl` exist for this.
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
- **"Duplicate / edit" with the same name replaces in place.** The original is
  renamed `<name>-old-<ts>`, the new container is created and started, and only
  then is the old one removed. On failure it is renamed back and restarted.
- **Image updates are detected by comparing digests** (`features/containers/image_updates.dart`),
  because Portainer CE's `image_status` endpoint is Business Edition only. The
  registry digest comes from Docker's `/distribution` endpoint and is cached
  for 30 min per image reference. "Update" is recreate with `PullImage`.
  Portainer's own container is never updated from the app.
- **The data model is `PortainerStack`,** so it doesn't clash with Flutter's
  `Stack` widget.
- **Actions on the Portainer container itself** (stop, kill, remove, recreate)
  show an extra warning, because they cut off the app.
