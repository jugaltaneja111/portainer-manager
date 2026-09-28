#!/bin/sh
# Runs flutter/dart inside the Flutter Docker image, so no local toolchain is
# needed. The SDK in the image only works as root, so the container runs as
# root and hands everything under the project back to you when it exits.
#   scripts/flutter.sh flutter analyze
#   scripts/flutter.sh flutter test
# A named volume keeps the pub cache between runs.
set -e
exec docker run --rm \
  -e PUB_CACHE=/pub-cache -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
  ${PTR_TEST_URL:+-e PTR_TEST_URL="$PTR_TEST_URL" --network host} \
  -v ptmanager-pub-cache:/pub-cache \
  -v "$(cd "$(dirname "$0")/.." && pwd)":/app -w /app \
  ghcr.io/cirruslabs/flutter:3.44.0 \
  sh -c '"$@"; rc=$?; chown -R "$HOST_UID:$HOST_GID" /app; exit $rc' flutter-sh "$@"
