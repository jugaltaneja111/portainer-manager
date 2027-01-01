# Portainer Manager

A Flutter app for iPhone, iPad and Android that monitors and administers a
remote **Portainer CE** server (verified against 2.45.1) over its REST API.
It targets feature parity with the Portainer web UI for **standalone Docker**
environments. It has saved server profiles, two login methods (username and
password, or an access token), and in-app health alerts.

It sits alongside AGH Manager (`../adguardhome`, same stack and conventions)
and NPM Manager (`../npm-manager`).

## What it covers

| Area | Features |
|---|---|
| Servers | Several profiles, password or `ptr_…` access token, trust Portainer's self-signed certificate, Cloudflare Access service token, environment switcher |
| Dashboard | Live counts, host info, disk usage, Portainer version and update notice, health banner |
| Containers | Search, filters, group by stack, bulk actions; start, stop, restart, pause, kill, remove, rename; image update check against the registry with an Update button (single or bulk) that carries on when the app is closed; recreate with image pull; duplicate/edit (keeps settings the form doesn't show; replace in place with rollback); create from scratch or a template |
| Logs | Follow, tail size, timestamps, stderr in red, filter, share as a file |
| Stats | Live CPU, memory, network and block I/O charts |
| Console | `docker exec` or attach over WebSocket, xterm terminal, extra key bar (Esc, Tab, Ctrl, arrows) |
| Stacks | Compose editor, Git repositories (with a redeploy webhook), app and custom templates, env vars, redeploy with pull, start/stop/delete; compose projects started outside Portainer are listed as "limited" |
| Images | Used/unused/untagged filters, pull with progress and registry credentials, tag, remove, prune, layer history |
| Volumes / networks | Create, inspect, remove, prune; connect/disconnect containers |
| Admin | Registries, users and teams, own password and access tokens, environments (rename, group, snapshot), Portainer settings, backup download, Docker event feed |

Not supported: Swarm, Kubernetes, Edge-only features, Business Edition
features, OAuth login, push notifications.

## Hard constraints

| Constraint | Detail |
|---|---|
| Unsigned IPA | Must be re-signed (Sideloadly with a free Apple ID) to install on iOS. |
| Free Apple ID | ~7-day expiry, max 3 sideloaded apps, Developer Mode on iOS 16+, **no push notifications**. Health alerts are in-app only. |
| macOS CI minutes | iOS is built only for a release, on hand-pushed tags and on manual runs. |
| Local builds | No local Flutter install is needed: `scripts/flutter.sh` runs everything in the `ghcr.io/cirruslabs/flutter:3.44.0` image, which also has the Android SDK. iOS builds need the GitHub macOS runner. |

## Architecture

```
lib/
  main.dart            bootstrap: SharedPreferences + secure storage + ProviderScope
  app/                 router, shell (bottom nav / iPad rail), theme, providers
                       (profiles, connection, active environment), env_providers
                       (per-environment data), more_screen
  core/                errors (AppError), http_client (PortainerSession: JWT login
                       and re-login, X-API-Key, redacted logging, self-signed TLS),
                       settings, formatters, secure_store, state_tone
  data/
    api/               api_base, portainer_api (/api/...), docker_api (Docker proxy
                       /api/endpoints/{id}/docker/...), exec_socket (console)
    stream/            docker_log_decoder (multiplexed frames), json_lines
    models/            hand-written DTOs (no codegen), json_utils
    repositories/      profile_repository (profiles + secrets + connection test)
  features/            profiles, environments, dashboard, containers, stacks,
                       images, volumes, networks, templates, events, admin,
                       health, updates, settings, common
  widgets/             async view, auto refresh, action runner, code editor,
                       form fields, dialogs, state chips
```

Riverpod data flow: `activeConnectionProvider` builds the dio client for the
selected profile. `activeEnvironmentProvider` picks the remembered (or first
supported) environment. `envData(...)` providers read that environment's Docker
engine. Every change calls `refreshEnvironmentData`.

Verified API behaviour, including how Portainer 2.45 differs from older docs,
is in [`docs/portainer-api.md`](docs/portainer-api.md).

## Development

```bash
scripts/flutter.sh flutter pub get
scripts/flutter.sh flutter analyze
scripts/flutter.sh flutter test
scripts/flutter.sh dart format lib test
```

### Disposable test Portainer

```bash
docker compose up -d        # Portainer 2.45.1 on :9100 (http) / :9543 (https)
                            # login admin / testpass12345, seeded by scripts/seed-test-portainer.sh
PTR_TEST_URL=http://localhost:9100 scripts/flutter.sh flutter test test/integration
docker compose down -v      # wipe it
```

The test Portainer's only Docker is a **`docker:dind` sidecar**, so tests
can never touch the host's real containers. It is also completely separate from
the real Portainer on this host (container `portainer`, ports 9000/9443): never
point integration tests, seeding or experiments at that one.

From an Android emulator the test server is `http://10.0.2.2:9100`. From a
phone it is `http://<this-machine's-LAN-IP>:9100`.

## Behind Cloudflare Access

The app can't show the Access login page, so it uses a service token instead.

1. In Cloudflare, create a token under Zero Trust → Access controls → Service
   credentials → Service Tokens. The secret is shown only once.
2. In the Access application for your Portainer address, add a policy with the
   action **Service Auth** that includes this token.
3. In the app, edit the server, switch on **Use a service token** and enter the
   client ID and client secret. The address has to start with `https://`.

The Portainer login stays separate and is still needed.

## Building and installing

`android/` and `ios/` are committed. They were created with `flutter create`
and then patched by `scripts/prepare_platform.py`, which is idempotent: re-run
it after a Flutter upgrade. It sets:

- **App name:** "PTR Manager" under the icon.
- **Android:** `applicationId` `dev.jugal.ptmanager`, `minSdk` 26, cleartext
  HTTP allowed for LAN servers, and the adaptive icon.
- **iOS:** deployment target 15.0, iPad split-view orientations, and the
  local-network permission text.

`scripts/make_ios_icons.sh` renders `assets/icon/app_icon.svg` into the iOS icon
set. The icon is original: it is not the Portainer or Docker logo.

### Workflows

| Workflow | Trigger | Output |
|---|---|---|
| `ci.yml` | push to `main`, PRs, manual | format check, analyze, test; manual runs also test against a disposable Portainer |
| `android.yml` | push to `main`, `v*` tags, manual | `app-release.apk` |
| `ios-unsigned.yml` | `v*` tags, manual | `PortainerManager-<version>-unsigned.ipa` |
| `release.yml` | a new version on `main`, `v*` tags | tag and GitHub Release with the APK and the unsigned IPA |

**Releasing:** merging a new version to `main` releases it. Nothing has to be
tagged by hand.

1. On your branch, raise `version` in `pubspec.yaml` (both parts, for example
   `0.3.0+5`) and `kAppVersion` in `lib/core/app_info.dart`, and rewrite
   `.github/release-notes.md` with the new version in its first line.
2. Merge to `main`. `release.yml` sees that the version has no tag, runs the
   tests, builds both apps, and then creates the tag and the release together. If
   a build fails there is no tag and no release; fix it, or re-run the workflow.

A push to `main` with a version that is already tagged releases nothing, and
branches and pull requests never release. A `v*` tag pushed by hand still works
when it matches `pubspec.yaml` and is on `main`.

**Android release key:** every APK, whether from CI or a local build, is signed
with one permanent key, so new versions install over old ones. The key lives
only in `~/.android-keys/ptmanager-release.jks`, with its passwords in
`ptmanager-release.env` in the same folder, and in the GitHub secrets below.
**Back up both files.** If they are lost, the next APK can't update the
installed app: you would have to uninstall it (losing saved servers) and
switch to a new key. A local signed build:
`. ~/.android-keys/ptmanager-release.env` followed by the `docker run` command
below, adding `-e PTR_KEYSTORE_PATH=/keys/ptmanager-release.jks -v
~/.android-keys:/keys:ro` and passing the other three `PTR_*` variables.

Android signing works like AGH Manager's. Set the repository secrets
`ANDROID_KEYSTORE_B64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and
`ANDROID_KEY_PASSWORD`. `build.gradle.kts` reads them from the `PTR_KEYSTORE_*`
variables the workflows export. Without the secrets, the APK is debug-signed.

A local APK build (no toolchain needed):

```bash
docker run --rm -v ptmanager-pub-cache:/pub-cache -e PUB_CACHE=/pub-cache \
  -v ptmanager-gradle:/root/.gradle -v "$PWD":/app -w /app \
  ghcr.io/cirruslabs/flutter:3.44.0 flutter build apk --release
# → build/app/outputs/flutter-apk/app-release.apk (fix ownership afterwards: sudo chown -R $USER .)
```

### Sideloading

**iOS/iPadOS**

1. Go to Actions → *iOS unsigned IPA* → *Run workflow*, or push a `v*` tag.
2. Download the IPA.
3. On Windows, open Sideloadly and drop the IPA in. Sign in with your Apple ID
   and start.
4. On the device, trust the developer profile, turn on Developer Mode, and
   re-sign about every 7 days.

**Android:** install the APK. It doesn't expire.

## Connecting to your Portainer

| Address | Notes |
|---|---|
| `https://<lan-ip>:9443` | Turn on "Trust self-signed certificate": Portainer's default certificate is self-signed |
| `http://<lan-ip>:9000` | Plain HTTP: allowed, but the password crosses the network in clear |
| `https://portainer.example.com` | Behind a reverse proxy; subpaths work |

- **Password login:** Portainer sessions last 8 hours by default. The app logs
  in again by itself when a session expires, including for the console.
- **Access token login:** create a token under My account → Access tokens (in
  the app or the web UI). A token never expires until you revoke it.
