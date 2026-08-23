import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixa/pixa.dart';
import 'package:pixa/src/cache_key.dart';
import 'package:pixa/src/runtime/runtime_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('cache key canonical encoding separates ambiguous values and types', () {
    final List<(PixaCacheKey, PixaCacheKey)> formerlyColliding =
        <(PixaCacheKey, PixaCacheKey)>[
          (
            PixaCacheKey.fromParts(<Object?>['a\nb']),
            PixaCacheKey.fromParts(<Object?>['a', 'b']),
          ),
          (
            PixaCacheKey.fromParts(<Object?>[
              <Object?>['a,b'],
            ]),
            PixaCacheKey.fromParts(<Object?>[
              <Object?>['a', 'b'],
            ]),
          ),
          (
            PixaCacheKey.fromParts(<Object?>[
              <String, Object?>{'a': 'b&c=d'},
            ]),
            PixaCacheKey.fromParts(<Object?>[
              <String, Object?>{'a': 'b', 'c': 'd'},
            ]),
          ),
          (
            PixaCacheKey.fromParts(<Object?>[1]),
            PixaCacheKey.fromParts(<Object?>['1']),
          ),
        ];

    for (final (PixaCacheKey first, PixaCacheKey second) in formerlyColliding) {
      expect(first, isNot(second));
    }
  });

  test('cache key canonical encoding sorts maps by encoded keys', () {
    final PixaCacheKey first = PixaCacheKey.fromParts(<Object?>[
      <Object?, Object?>{'b': 2, 'a': 1},
    ]);
    final PixaCacheKey second = PixaCacheKey.fromParts(<Object?>[
      <Object?, Object?>{'a': 1, 'b': 2},
    ]);

    expect(first, second);
  });

  test('request equality mirrors canonical cache-key value semantics', () {
    PixaRequest request(Object? value) => PixaRequest.network(
      'https://images.test/equality.png',
      decoderOptions: <String, Object?>{'value': value},
    );

    final PixaRequest ordered = request(<String, Object?>{'b': 2, 'a': 1});
    final PixaRequest reordered = request(<String, Object?>{'a': 1, 'b': 2});
    expect(ordered, reordered);
    expect(ordered.cacheKey, reordered.cacheKey);
    expect(ordered.hashCode, reordered.hashCode);

    final List<(PixaRequest, PixaRequest)> typeDistinct =
        <(PixaRequest, PixaRequest)>[
          (request(1), request(1.0)),
          (request(-0.0), request(0.0)),
          (request(Uint8List.fromList(<int>[1, 2])), request(<int>[1, 2])),
        ];
    for (final (PixaRequest first, PixaRequest second) in typeDistinct) {
      expect(first, isNot(second));
      expect(first.cacheKey, isNot(second.cacheKey));
    }
  });

  test('cache key snapshots ordered non-List iterables', () {
    Iterable<Object?> parts() sync* {
      yield 'network';
      yield <String, Object?>{'width': 20};
    }

    expect(
      PixaCacheKey.fromParts(parts()),
      PixaCacheKey.fromParts(<Object?>[
        'network',
        <String, Object?>{'width': 20},
      ]),
    );
  });

  test('cache key rejects unsupported nondeterministic values', () {
    expect(
      () => PixaCacheKey.fromParts(<Object?>[
        <String>{'a', 'b'},
      ]),
      throwsA(
        isA<ArgumentError>().having(
          (ArgumentError error) => error.message,
          'message',
          contains('Set<String>'),
        ),
      ),
    );
  });

  test('runtime hash pair exposes the first 128 bits of SHA-256', () {
    final Uint8List bytes = Uint8List.fromList(utf8.encode('pixa'));
    final PixaRuntimeHashPair pair = PixaRuntimeBridge.cacheKeyHashPair(bytes);

    expect(PixaRuntimeBridge.uint64Hex(pair.primary), '164fb963c3f92416');
    expect(PixaRuntimeBridge.uint64Hex(pair.secondary), 'bf647e7f0875c5ab');
    expect(
      PixaRuntimeBridge.hashHex(bytes),
      '164fb963c3f92416bf647e7f0875c5ab',
    );
    expect(PixaCacheKey.fromParts(<Object?>['pixa']).value, hasLength(32));
  });

  test('header vary lookup is case-insensitive', () {
    final PixaRequest first = PixaRequest(
      source: PixaSource.network(Uri.parse('https://images.test/a.png')),
      headers: <String, String>{'X-Variant': 'one'},
      headersPolicy: PixaHeadersPolicy(varyHeaders: <String>{'x-variant'}),
    );
    final PixaRequest second = PixaRequest(
      source: PixaSource.network(Uri.parse('https://images.test/a.png')),
      headers: <String, String>{'X-Variant': 'two'},
      headersPolicy: PixaHeadersPolicy(varyHeaders: <String>{'X-VARIANT'}),
    );

    expect(first.cacheKey, isNot(second.cacheKey));
  });

  test(
    'URI userInfo is redacted and cryptographically partitions identity',
    () {
      final PixaRequest first = PixaRequest.network(
        'https://alice:alpha@images.test/a.png',
      );
      final PixaRequest second = PixaRequest.network(
        'https://alice:bravo@images.test/a.png',
      );

      expect(first.cacheKey, isNot(second.cacheKey));
      expect(first.source.safeLabel, isNot(contains('alice')));
      expect(first.source.safeLabel, isNot(contains('alpha')));
      expect(first.cacheKey.debugLabel, isNot(contains('alpha')));
      expect(first.source.cacheMaterial.toString(), isNot(contains('alpha')));
    },
  );

  test('custom asset bundle instances have process-scoped identities', () {
    final AssetBundle firstBundle = _TestAssetBundle();
    final AssetBundle secondBundle = _TestAssetBundle();

    final PixaRequest first = PixaRequest.asset(
      'images/a.png',
      bundle: firstBundle,
    );
    final PixaRequest sameBundle = PixaRequest.asset(
      'images/a.png',
      bundle: firstBundle,
    );
    final PixaRequest second = PixaRequest.asset(
      'images/a.png',
      bundle: secondBundle,
    );

    expect(first.cacheKey, sameBundle.cacheKey);
    expect(first.cacheKey, isNot(second.cacheKey));
  });

  test('fallback network credentials cryptographically partition identity', () {
    final PixaRequest first = PixaRequest(
      source: PixaSource.bytes(Uint8List(1), id: 'primary'),
      sources: <PixaSource>[
        PixaSource.network(
          Uri.parse('https://alice:alpha@fallback.test/a.png?token=one'),
        ),
      ],
    );
    final PixaRequest second = PixaRequest(
      source: PixaSource.bytes(Uint8List(1), id: 'primary'),
      sources: <PixaSource>[
        PixaSource.network(
          Uri.parse('https://alice:bravo@fallback.test/a.png?token=two'),
        ),
      ],
    );

    expect(first.cacheKey, isNot(second.cacheKey));
    expect(first.sources.single.safeLabel, isNot(contains('alice')));
    expect(first.sources.single.safeLabel, isNot(contains('alpha')));
    expect(
      first.sources.single.cacheMaterial.toString(),
      isNot(contains('one')),
    );
  });

  test(
    'runtime plugin URI identity covers authority and secret partitions',
    () {
      PixaRequest request(String locator) => PixaRequest(
        source: PixaSource.runtimePlugin(
          sourceKind: 'signed',
          locator: locator,
        ),
      );

      final PixaRequest baseline = request(
        'https://alice:alpha@media.test:8443/a.png?v=1&token=one',
      );
      final List<PixaRequest> variants = <PixaRequest>[
        request('http://alice:alpha@media.test:8443/a.png?v=1&token=one'),
        request('https://alice:alpha@other.test:8443/a.png?v=1&token=one'),
        request('https://alice:alpha@media.test:9443/a.png?v=1&token=one'),
        request('https://alice:alpha@media.test:8443/b.png?v=1&token=one'),
        request('https://alice:alpha@media.test:8443/a.png?v=2&token=one'),
        request('https://alice:bravo@media.test:8443/a.png?v=1&token=one'),
        request('https://alice:alpha@media.test:8443/a.png?v=1&token=two'),
      ];

      for (final PixaRequest variant in variants) {
        expect(variant.cacheKey, isNot(baseline.cacheKey));
      }
      expect(baseline.source.safeLabel, isNot(contains('alice')));
      expect(baseline.source.safeLabel, isNot(contains('alpha')));
      expect(
        baseline.source.cacheMaterial.toString(),
        isNot(contains('alpha')),
      );
      expect(baseline.source.cacheMaterial.toString(), isNot(contains('one')));
    },
  );

  test('video frame URI identity covers port and userInfo without leakage', () {
    final PixaRequest first = PixaRequest.videoFrame(
      'https://alice:alpha@media.test:8443/movie.mp4?token=one',
      timestamp: const Duration(seconds: 1),
    );
    final PixaRequest otherPort = PixaRequest.videoFrame(
      'https://alice:alpha@media.test:9443/movie.mp4?token=one',
      timestamp: const Duration(seconds: 1),
    );
    final PixaRequest otherUserInfo = PixaRequest.videoFrame(
      'https://alice:bravo@media.test:8443/movie.mp4?token=one',
      timestamp: const Duration(seconds: 1),
    );

    expect(first.cacheKey, isNot(otherPort.cacheKey));
    expect(first.cacheKey, isNot(otherUserInfo.cacheKey));
    expect(first.source.safeLabel, isNot(contains('alice')));
    expect(first.source.safeLabel, isNot(contains('alpha')));
    expect(first.source.cacheMaterial.toString(), isNot(contains('alpha')));
  });
}

final class _TestAssetBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async => ByteData(0);
}
