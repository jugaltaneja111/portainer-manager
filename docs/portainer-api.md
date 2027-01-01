# Portainer CE 2.45.1 API notes (verified)

Verified against the disposable `ptr-test` instance (`docker compose up -d`, port 9100),
whose only environment is a `docker:dind` sidecar. Never against production.

## Auth

- `POST /api/auth` `{"Username","Password"}` → `{"jwt": "..."}`. Send `Authorization: Bearer <jwt>`.
- Access tokens: `X-API-Key: ptr_...`. Work for `/api/*` and the Docker proxy. Created with
  `POST /api/users/{id}/tokens` `{"description","password"}` → `rawAPIKey` (shown once).
- No auth / bad JWT → **401**. The app treats 401 in password mode as "log in again once, then retry".
- `GET /api/system/status` is public: `{"Version","InstanceID"}`. Use it for "is this Portainer?".
- `GET /api/system/version` (auth): `ServerVersion`, `ServerEdition` (`CE`), `VersionSupport`, `UpdateAvailable`.
- `GET /api/users/me`: `{Id, Username, Role}`. Role 1 = admin, 2 = standard user.
- **First run (2.45):** `POST /api/users/admin/init` needs an `X-Setup-Token` header with the token
  printed in the server log, unless Portainer runs with `--no-setup-token` (the test stack does).
  Minimum password length is 12.

## Environments

- `GET /api/endpoints` → list. `Type` 1 = Docker (local/TCP), 2 = agent, 4 = edge agent,
  5+ = Kubernetes. `Status` 1 = up, 2 = down. `Snapshots[0]` has the counts from the last snapshot
  (can be stale; e.g. all zero right after creation). `POST /api/endpoints/{id}/snapshot` refreshes.
- Create (seed only): multipart `POST /api/endpoints` with `Name`, `EndpointCreationType=1`, `URL=tcp://host:2375`.
- `GET /api/docker/{envId}/dashboard` → live counts:
  `{"containers":{"running","stopped","healthy","unhealthy","total"},"services","images":{"total","size"},"volumes","networks","stacks"}`.
  Note `total` includes `created` containers that are neither running nor stopped.

## Docker proxy

`/api/endpoints/{envId}/docker/<Docker Engine API path>`, same request/response as the Engine API.
The dind environment reports Docker 27.5.

- **Logs** `containers/{id}/logs?stdout=1&stderr=1&tail=N&timestamps=1&follow=1`. For containers
  created **without** a TTY the body is the multiplexed stream: 8-byte header
  `[stream(1=stdout,2=stderr), 0,0,0, size uint32 big-endian]` then `size` bytes. With a TTY it's raw
  bytes. Decide by `Config.Tty` from inspect.
- **Stats** `containers/{id}/stats?stream=false` (one-shot) or `stream=true` (JSON per second).
  CPU% = Δ`cpu_stats.cpu_usage.total_usage` / Δ`system_cpu_usage` × `online_cpus` × 100 (needs
  `precpu_stats` or two samples). Memory = `memory_stats.usage` − `stats.inactive_file` (cgroup v2).
- **Image pull** `POST images/create?fromImage=X&tag=Y`: newline-delimited JSON progress; registry
  auth goes in `X-Registry-Auth` (base64 JSON). An error arrives as `{"error": ...}` in the stream
  with HTTP 200.
- **Events** `GET events`: long-lived newline-delimited JSON.

## Portainer Docker helpers

- **Recreate**: `POST /api/docker/{envId}/containers/{fullId}/recreate` `{"PullImage": bool}` → new
  container inspect JSON (new ID, same name). Needs the full ID (unknown id → 500).
- Recreate runs detached from the request, pull included: it finishes even if the client is gone
  (`context.TODO()` in `recreate.go`; covered by the live tests). A plain `images/create` through
  the proxy is the opposite: Docker stops the pull when the client goes.
- Steps: pull, stop, rename to `<name>-old`, disconnect networks, create, connect, start, remove the
  old one. If create, connect or start fails, the old one gets its name and networks back and is
  started. Not covered: a failed rename (name taken) leaves it stopped, a `--rm` container is gone
  after the stop, and a new container that starts and then ends is not rolled back.
- Over TCP or an agent each Docker call of Portainer's, the pull included, may take 60 s at most
  (`defaultDockerRequestTimeout`). The local socket has no limit.
- With `PullImage: false` it creates the container from whatever image the tag points to locally.
- Start/stop of a container already in that state → **304**, which the app treats as success.
- Stop/restart wait up to Docker's 10 s stop timeout when PID 1 ignores SIGTERM.

## Image update checks

- Portainer's own `GET /api/docker/{envId}/containers/{id}/image_status` and
  `GET /api/stacks/{id}/images_status` return **404 in CE 2.45.1** (Business Edition only).
- Instead: `GET /api/endpoints/{envId}/docker/distribution/{name:tag}/json` (slashes in the
  name are fine, unescaped) → `{"Descriptor": {"digest": "sha256:…"}}`. The engine sends a
  manifest HEAD, which doesn't count against Docker Hub's pull limit. Bare `nginx` and
  `docker.io/library/nginx` both work.
- The digest is the index (manifest list) digest, the same one the image's `RepoDigests`
  (`nginx@sha256:…`) records after a pull by tag. Equal → up to date; different → update.
- Private registries: Portainer doesn't add credentials to `/distribution`, so they fail
  (`403 … unauthorized` or `500 Head …: denied`) and show as "can't check".
- When a tag moves to another local image, `docker ps` shows the container's `Image` as a
  bare id. The real reference is `Config.Image` from inspect.
- Updating = recreate with `PullImage: true`, see `features/updates/`.

## Console (WebSocket)

1. `POST .../docker/containers/{id}/exec` `{"AttachStdin","AttachStdout","AttachStderr","Tty":true,"Cmd":["sh"]}` → `{Id}`.
2. `ws(s)://host/api/websocket/exec?endpointId={envId}&id={execId}`.
   Auth is an **upgrade header**: `Authorization: Bearer <jwt>` or `X-API-Key`. The old
   `?token=<jwt>` query parameter is **rejected** in 2.45 (non-101).
   Frames are text; send keystrokes as text. Resize: `POST .../docker/exec/{id}/resize?h=&w=`.
- Attach: `/api/websocket/attach?endpointId=&id={containerFullId}` with the same headers.

## Stacks

- `GET /api/stacks` → `{Id, Name, Type (2 = compose), EndpointId, Status, Env:[{name,value}], GitConfig, ...}`.
  `Status` 1 = active, 2 = inactive, 3 = deploying, 4 = error. `DeploymentStatus[]` entries use the
  same codes; an error entry carries `Message` (e.g. "failed to deploy a stack: ...").
- `GET /api/stacks/{id}/file` → `{"StackFileContent"}`.
- Create: `POST /api/stacks/create/standalone/string?endpointId=` `{name, stackFileContent, env}`.
  **Create and update return while the deploy is still running** (`Status` 3); poll `GET /api/stacks/{id}`
  until it is 1 (active) or 4 (error, with the message in `DeploymentStatus`).
  Git: `.../standalone/repository`.
- Update: `PUT /api/stacks/{id}?endpointId=` `{stackFileContent, env, prune, pullImage}`.
  The `prune` that is sent is stored as `Option.Prune` in the stack.
- `POST /api/stacks/{id}/stop|start?endpointId=` → 200; **409 while a deploy is still running**.
- Git: `POST /api/stacks/create/standalone/repository?endpointId=` `{name, repositoryURL,
  repositoryReferenceName ("refs/heads/main"), composeFile, repositoryAuthentication,
  repositoryUsername, repositoryPassword, env, autoUpdate: {interval, webhook (uuid), forcePullImage,
  forceUpdate} | null}`. Redeploy: `PUT /api/stacks/{id}/git/redeploy?endpointId=` `{repositoryReferenceName,
  env, prune, pullImage, repositoryAuthentication...}`. Change git settings (no redeploy):
  `POST /api/stacks/{id}/git?endpointId=` `{repositoryReferenceName, env, prune, autoUpdate,
  repositoryAuthentication}`. Sending `autoUpdate: null` there removes the webhook.
- Webhook: `POST /api/stacks/webhooks/{uuid}` (no auth); 404 when no stack has that id.
- Template compose file: `POST /api/templates/{id}/file` → `{"FileContent"}` (fetched from the
  template's git repo). Custom templates: `GET /api/custom_templates`,
  `GET /api/custom_templates/{id}/file`, `POST /api/custom_templates/create/string`
  `{Title, Description, Note, Logo, FileContent, Platform: 1, Type: 2, Variables: []}`.
- Containers from any compose project carry label `com.docker.compose.project`; a project with no
  matching Portainer stack is "limited" (created outside Portainer).

## Admin

- Registries: `POST /api/registries` `{Name, Type (3 = custom, 6 = Docker Hub, ...), URL,
  Authentication, Username, Password}`; the password is never returned.
- Users: `POST /api/users` `{username, password, role}`; `PUT /api/users/{id}` `{role, newPassword}`;
  own password: `PUT /api/users/{id}/passwd` `{password, newPassword}` → 204.
- Teams: `POST /api/teams` `{name}`; `GET /api/teams/{id}/memberships`;
  `POST /api/team_memberships` `{userID, teamID, role (1 leader, 2 member)}`.
- Settings (`GET/PUT /api/settings`): `SnapshotInterval` ("5m"), `UserSessionTimeout` ("8h"),
  `TemplatesURL`, `LogoURL`, `EdgeAgentCheckinInterval`, `AuthenticationMethod` (1 internal,
  2 LDAP, 3 OAuth), plus LDAP/OAuth blocks the app leaves alone.

## Misc

- `GET /api/templates` → `{"version":"3","templates":[...]}` (74 on a fresh install).
- `POST /api/backup` `{"password":""}` → `application/gzip` download.
- `GET /api/settings` (admin).
