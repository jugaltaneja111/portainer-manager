# Portainer Manager 0.3.0

- **Updates carry on without the app.** "Update" and "Update all" hand the whole
  list to Portainer, which downloads the images and replaces the containers by
  itself. Close the app once it says that Portainer has the list.
- **A page for updates** shows what is running, what is done and what failed, also
  after the app was closed. Failed ones have a "Try again" button.
- If a new container can't start, Portainer puts the original back. Containers
  that could not be brought back (`--rm`, or a leftover `<name>-old`) are refused
  before anything is touched.
- "Update all" skips containers whose network others share, such as a VPN
  container, because the others would lose it.
- Environments that Portainer reaches over TCP or an agent still need the app to
  stay open, and the app says so.

Android: install over the current app. iPhone and iPad: the IPA is unsigned and
has to be signed first, for example with Sideloadly.
