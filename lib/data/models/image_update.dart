/// Whether a container runs the newest image its tag points to in the
/// registry. Portainer CE has no endpoint for this (its `image_status` is
/// Business Edition only), so the app compares digests itself.
enum ImageUpdateState {
  /// The running image's digest matches the registry's.
  upToDate,

  /// The registry (or a newer local pull) has a different image for the tag.
  available,

  /// Pinned by digest (`image@sha256:…`): it can't change, so nothing to check.
  pinned,

  /// Couldn't tell: a locally built image, a private registry that needs
  /// credentials, a network error. [ImageUpdate.reason] says which.
  unknown,
}

class ImageUpdate {
  const ImageUpdate(this.state, {this.reason});

  final ImageUpdateState state;
  final String? reason;

  bool get isAvailable => state == ImageUpdateState.available;
}

/// The registry's answer for one image reference, cached by the app.
class RegistryDigest {
  const RegistryDigest({this.digest, this.error, required this.checkedAt});

  final String? digest;
  final String? error;
  final DateTime checkedAt;
}

/// True for what `docker ps` shows when a container's tag has since moved to
/// another image: the bare image id instead of the name.
bool looksLikeImageId(String image) =>
    image.startsWith('sha256:') || RegExp(r'^[0-9a-f]{12,64}$').hasMatch(image);

/// Compares the digests of the image a container runs ([localDigests], its
/// `RepoDigests`) with [remote], the registry's digest for [reference].
/// [remote] null means the check hasn't finished.
ImageUpdate? evaluateImageUpdate({
  required String reference,
  required List<String> localDigests,
  required RegistryDigest? remote,
}) {
  if (reference.contains('@')) {
    return const ImageUpdate(ImageUpdateState.pinned);
  }
  if (localDigests.isEmpty) {
    return const ImageUpdate(
      ImageUpdateState.unknown,
      reason: 'Built locally or never pushed, so there is no registry copy.',
    );
  }
  if (remote == null) return null;
  final digest = remote.digest;
  if (digest == null) {
    return ImageUpdate(ImageUpdateState.unknown, reason: remote.error);
  }
  final local = localDigests.map((entry) => entry.split('@').last).toSet();
  return local.contains(digest)
      ? const ImageUpdate(ImageUpdateState.upToDate)
      : const ImageUpdate(ImageUpdateState.available);
}
