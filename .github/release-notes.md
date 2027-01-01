# Portainer Manager 0.2.0

- **Duplicate / edit** keeps every setting the form doesn't show: devices, extra
  networks, health checks, capabilities, stack labels and more. If the new
  container can't start, the original is put back.
- **Updates** download the image first and show progress, so a slow one is no
  longer reported as failed.
- **The stack editor** opens the current file, asks before replacing a newer
  version, and keeps the saved prune setting.
- **Cloudflare Access:** a server can have a service token, so the app works at an
  address behind an Access login.

Android: install over the current app. iPhone and iPad: the IPA is unsigned and
has to be signed first, for example with Sideloadly.
