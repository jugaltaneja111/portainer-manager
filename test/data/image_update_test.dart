import 'package:flutter_test/flutter_test.dart';
import 'package:ptmanager/data/models/models.dart';

import 'api_test.dart' show apiWith;
import '../support/stub_adapter.dart';

void main() {
  final checked = DateTime(2026, 9, 29);
  RegistryDigest remote(String digest) =>
      RegistryDigest(digest: digest, checkedAt: checked);

  group('evaluateImageUpdate', () {
    test('matching digest is up to date', () {
      final update = evaluateImageUpdate(
        reference: 'nginx:alpine',
        localDigests: const ['nginx@sha256:aaa'],
        remote: remote('sha256:aaa'),
      );
      expect(update?.state, ImageUpdateState.upToDate);
    });

    test('different digest means an update is available', () {
      final update = evaluateImageUpdate(
        reference: 'alpine:3.20',
        localDigests: const ['alpine@sha256:old'],
        remote: remote('sha256:new'),
      );
      expect(update?.isAvailable, isTrue);
    });

    test('any of several repo digests counts', () {
      final update = evaluateImageUpdate(
        reference: 'ghcr.io/me/app:1',
        localDigests: const ['me/app@sha256:x', 'ghcr.io/me/app@sha256:y'],
        remote: remote('sha256:y'),
      );
      expect(update?.state, ImageUpdateState.upToDate);
    });

    test('pinned by digest is never checked', () {
      final update = evaluateImageUpdate(
        reference: 'nginx@sha256:aaa',
        localDigests: const ['nginx@sha256:aaa'],
        remote: null,
      );
      expect(update?.state, ImageUpdateState.pinned);
    });

    test('locally built image is unknown', () {
      final update = evaluateImageUpdate(
        reference: 'myapp:latest',
        localDigests: const [],
        remote: null,
      );
      expect(update?.state, ImageUpdateState.unknown);
    });

    test('pending check gives null; registry error is unknown', () {
      expect(
        evaluateImageUpdate(
          reference: 'redis:7',
          localDigests: const ['redis@sha256:a'],
          remote: null,
        ),
        isNull,
      );
      final failed = evaluateImageUpdate(
        reference: 'redis:7',
        localDigests: const ['redis@sha256:a'],
        remote: RegistryDigest(error: 'denied', checkedAt: checked),
      );
      expect(failed?.state, ImageUpdateState.unknown);
      expect(failed?.reason, 'denied');
    });
  });

  test('looksLikeImageId', () {
    expect(looksLikeImageId('sha256:bf8527eb54c3'), isTrue);
    expect(looksLikeImageId('bf8527eb54c3'), isTrue);
    expect(looksLikeImageId('nginx:alpine'), isFalse);
    expect(looksLikeImageId('registry:5000/app'), isFalse);
  });

  test('registryDigest reads the distribution descriptor', () async {
    final (api, adapter) = apiWith((options) => jsonBody({
          'Descriptor': {
            'mediaType': 'application/vnd.oci.image.index.v1+json',
            'digest': 'sha256:df22',
          },
        }));
    final digest = await api.docker(2).registryDigest('ghcr.io/me/app:1');
    expect(digest, 'sha256:df22');
    expect(adapter.lastRequest.path,
        '/api/endpoints/2/docker/distribution/ghcr.io/me/app:1/json');
  });
}
