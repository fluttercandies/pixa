import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixa/pixa_plugins.dart';
import 'package:pixa/pixa_debug.dart';
import 'package:pixa/pixa.dart';
import 'package:pixa/src/image_format.dart';
import 'package:pixa/src/pipeline.dart';

const PixaVersionConstraint _compatiblePixa1 = PixaVersionConstraint(
  minimumInclusive: '1.0.0',
  maximumExclusive: '2.0.0',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'PixaProvider without progress callback avoids runtime progress drain',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-no-progress-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));
      final int before = Pixa.pipeline.schedulerStats().runtimeProgressEvents;
      final PixaProvider provider = PixaProvider(
        request: PixaRequest.bytes(
          _minimalGif(),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        return ui.instantiateImageCodec(_minimalGif());
      });
      final Completer<ImageInfo> imageCompleter = Completer<ImageInfo>();
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          if (!imageCompleter.isCompleted) {
            imageCompleter.complete(image);
          }
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object result = await Future.any<Object>(<Future<Object>>[
        imageCompleter.future,
        errorCompleter.future,
      ]).timeout(const Duration(seconds: 5));
      completer.removeListener(listener);
      if (result is ImageInfo) {
        result.dispose();
      }

      expect(result, isA<ImageInfo>());
      expect(Pixa.pipeline.schedulerStats().runtimeProgressEvents, before);
    },
  );

  test('PixaProvider rejects decoded image bomb dimensions', () async {
    final Directory cacheRoot = await Directory.systemTemp.createTemp(
      'pixa-provider-test-',
    );
    addTearDown(() => cacheRoot.delete(recursive: true));
    await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));
    final PixaProvider provider = PixaProvider(
      request: PixaRequest(
        source: PixaSource.custom('oversized', () async => _minimalGif()),
        cachePolicy: const PixaCachePolicy.noStore(),
        limits: const PixaRequestLimits(maxDecodedPixels: 100),
      ),
    );
    final ImageStreamCompleter completer = provider.loadImage(provider, (
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) async {
      getTargetSize!(1000, 1000);
      throw StateError('decode limit should throw before codec creation');
    });
    final Completer<Object> errorCompleter = Completer<Object>();
    final ImageStreamListener listener = ImageStreamListener(
      (ImageInfo image, bool synchronousCall) {
        fail('oversized decoded image should not produce an ImageInfo');
      },
      onError: (Object error, StackTrace? stackTrace) {
        if (!errorCompleter.isCompleted) {
          errorCompleter.complete(error);
        }
      },
    );

    completer.addListener(listener);
    final Object error = await errorCompleter.future.timeout(
      const Duration(seconds: 5),
    );
    completer.removeListener(listener);

    expect(error, isA<PixaFailure>());
    final PixaFailure failure = error as PixaFailure;
    expect(failure.stage, PixaStage.decode);
    expect(failure.retryability, PixaRetryability.notRetryable);
    expect(failure.safeMessage, contains('max decoded pixels 100'));
  });

  test(
    'PixaProvider preserves source ratio for non-fill codec targets',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-fit-target-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));

      final List<
        ({
          String name,
          BoxFit? fit,
          PixaTargetSize target,
          int? width,
          int? height,
        })
      >
      cases =
          <
            ({
              String name,
              BoxFit? fit,
              PixaTargetSize target,
              int? width,
              int? height,
            })
          >[
            (
              name: 'cover',
              fit: BoxFit.cover,
              target: const PixaTargetSize(width: 200, height: 200),
              width: 200,
              height: null,
            ),
            (
              name: 'contain',
              fit: BoxFit.contain,
              target: const PixaTargetSize(width: 200, height: 200),
              width: null,
              height: 200,
            ),
            (
              name: 'fill',
              fit: BoxFit.fill,
              target: const PixaTargetSize(width: 200, height: 200),
              width: 200,
              height: 200,
            ),
            (
              name: 'fit-width',
              fit: BoxFit.fitWidth,
              target: const PixaTargetSize(width: 200, height: 200),
              width: 200,
              height: null,
            ),
            (
              name: 'fit-height',
              fit: BoxFit.fitHeight,
              target: const PixaTargetSize(width: 200, height: 200),
              width: null,
              height: 200,
            ),
            (
              name: 'scale-down',
              fit: BoxFit.scaleDown,
              target: const PixaTargetSize(width: 200, height: 200),
              width: null,
              height: 200,
            ),
            (
              name: 'default-scale-down',
              fit: null,
              target: const PixaTargetSize(width: 200, height: 200),
              width: null,
              height: 200,
            ),
            (
              name: 'none',
              fit: BoxFit.none,
              target: const PixaTargetSize(width: 200, height: 200),
              width: null,
              height: null,
            ),
            (
              name: 'none-single-width',
              fit: BoxFit.none,
              target: const PixaTargetSize(width: 200),
              width: null,
              height: null,
            ),
            (
              name: 'none-single-height',
              fit: BoxFit.none,
              target: const PixaTargetSize(height: 200),
              width: null,
              height: null,
            ),
            (
              name: 'single-width',
              fit: BoxFit.cover,
              target: const PixaTargetSize(width: 200),
              width: 200,
              height: null,
            ),
            (
              name: 'single-height',
              fit: BoxFit.cover,
              target: const PixaTargetSize(height: 200),
              width: null,
              height: 200,
            ),
            (
              name: 'no-upscale',
              fit: BoxFit.cover,
              target: const PixaTargetSize(width: 800, height: 1600),
              width: null,
              height: null,
            ),
          ];

      for (final testCase in cases) {
        final ui.TargetImageSize target = await _captureEngineTarget(
          id: testCase.name,
          target: testCase.target,
          fit: testCase.fit,
          intrinsicWidth: 400,
          intrinsicHeight: 800,
        );
        expect(target.width, testCase.width, reason: testCase.name);
        expect(target.height, testCase.height, reason: testCase.name);
      }
    },
  );

  test(
    'PixaProvider validates pixels using the fit-aware codec target',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-fit-limit-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));
      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom('fit-limit', () async => _minimalGif()),
          targetSize: const PixaTargetSize(width: 200, height: 200),
          fit: BoxFit.cover,
          cachePolicy: const PixaCachePolicy.noStore(),
          limits: const PixaRequestLimits(maxDecodedPixels: 60000),
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        getTargetSize!(400, 800);
        throw StateError('fit-aware pixel limit should reject before decoding');
      });
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          fail('fit-aware pixel limit should not produce an image');
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object error = await errorCompleter.future.timeout(
        const Duration(seconds: 5),
      );
      completer.removeListener(listener);

      expect(error, isA<PixaFailure>());
      expect((error as PixaFailure).safeMessage, contains('200x400'));
    },
  );

  test(
    'PixaProvider validates single-axis targets with Flutter codec rounding',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-codec-rounding-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));
      final List<
        ({
          String name,
          PixaTargetSize target,
          int intrinsicWidth,
          int intrinsicHeight,
          int width,
          int height,
        })
      >
      cases =
          <
            ({
              String name,
              PixaTargetSize target,
              int intrinsicWidth,
              int intrinsicHeight,
              int width,
              int height,
            })
          >[
            (
              name: 'width-floor',
              target: const PixaTargetSize(width: 2),
              intrinsicWidth: 3,
              intrinsicHeight: 2,
              width: 2,
              height: 1,
            ),
            (
              name: 'height-round',
              target: const PixaTargetSize(height: 1),
              intrinsicWidth: 4,
              intrinsicHeight: 3,
              width: 1,
              height: 1,
            ),
          ];

      for (final testCase in cases) {
        final PixaProvider provider = PixaProvider(
          request: PixaRequest(
            source: PixaSource.custom(
              'codec-rounding-${testCase.name}',
              () async => _minimalGif(),
            ),
            targetSize: testCase.target,
            fit: BoxFit.cover,
            cachePolicy: const PixaCachePolicy.noStore(),
            limits: PixaRequestLimits(
              maxDecodedPixels: testCase.width * testCase.height,
            ),
          ),
        );
        ui.TargetImageSize? captured;
        final ImageStreamCompleter completer = provider.loadImage(provider, (
          ui.ImmutableBuffer buffer, {
          ui.TargetImageSizeCallback? getTargetSize,
        }) async {
          captured = getTargetSize!(
            testCase.intrinsicWidth,
            testCase.intrinsicHeight,
          );
          throw StateError('codec callback reached');
        });
        final Completer<Object> errorCompleter = Completer<Object>();
        final ImageStreamListener listener = ImageStreamListener(
          (ImageInfo image, bool synchronousCall) {
            fail('codec rounding test should not produce an image');
          },
          onError: (Object error, StackTrace? stackTrace) {
            if (!errorCompleter.isCompleted) {
              errorCompleter.complete(error);
            }
          },
        );

        completer.addListener(listener);
        final Object error = await errorCompleter.future.timeout(
          const Duration(seconds: 5),
        );
        completer.removeListener(listener);

        expect(error, isA<StateError>(), reason: testCase.name);
        expect(captured?.width, testCase.target.width, reason: testCase.name);
        expect(captured?.height, testCase.target.height, reason: testCase.name);
      }
    },
  );

  test('PixaProvider emits decode failure timing span', () async {
    final Directory cacheRoot = await Directory.systemTemp.createTemp(
      'pixa-provider-decode-test-',
    );
    addTearDown(() => cacheRoot.delete(recursive: true));
    final List<PixaEvent> events = <PixaEvent>[];
    await Pixa.configure(
      PixaConfig(
        cacheRootPath: cacheRoot.path,
        observers: <PixaObserver>[PixaCallbackObserver(events.add)],
      ),
    );
    final PixaProvider provider = PixaProvider(
      request: PixaRequest(
        source: PixaSource.custom('decode-failure', () async => _minimalGif()),
        cachePolicy: const PixaCachePolicy.noStore(),
      ),
    );
    final ImageStreamCompleter completer = provider.loadImage(provider, (
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) async {
      throw StateError('decoder failed');
    });
    final Completer<Object> errorCompleter = Completer<Object>();
    final ImageStreamListener listener = ImageStreamListener(
      (ImageInfo image, bool synchronousCall) {
        fail('decode failure should not produce an ImageInfo');
      },
      onError: (Object error, StackTrace? stackTrace) {
        if (!errorCompleter.isCompleted) {
          errorCompleter.complete(error);
        }
      },
    );

    completer.addListener(listener);
    await errorCompleter.future.timeout(const Duration(seconds: 5));
    completer.removeListener(listener);

    final int startIndex = events.indexWhere(
      (PixaEvent event) => event.name == 'decode.start',
    );
    final int failureIndex = events.indexWhere(
      (PixaEvent event) => event.name == 'decode.failure',
    );

    expect(startIndex, isNonNegative);
    expect(failureIndex, greaterThan(startIndex));
    final PixaEvent start = events[startIndex];
    expect(start.attributes['backend'], 'engine');
    expect(start.attributes['execution'], 'flutter');
    expect(start.attributes['selector'], 'pixa-display-decoder-v1');
    final PixaEvent failure = events[failureIndex];
    expect(failure.stage, PixaStage.decode);
    expect(failure.attributes['backend'], 'engine');
    expect(failure.attributes['execution'], 'flutter');
    expect(failure.attributes['selector'], 'pixa-display-decoder-v1');
    expect(failure.durationMicros, isNotNull);
    expect(failure.durationMicros, greaterThanOrEqualTo(0));
  });

  test(
    'PixaProvider rejects unknown payload before Flutter engine decode',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-unknown-format-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final List<PixaEvent> events = <PixaEvent>[];
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          observers: <PixaObserver>[PixaCallbackObserver(events.add)],
        ),
      );
      var engineDecodeCalls = 0;
      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'unknown-format',
            () async => Uint8List.fromList('not an image'.codeUnits),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        engineDecodeCalls += 1;
        throw StateError(
          'unknown payload must not reach Flutter engine decode',
        );
      });
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          fail('unknown payload should not produce an ImageInfo');
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object error = await errorCompleter.future.timeout(
        const Duration(seconds: 5),
      );
      completer.removeListener(listener);

      expect(engineDecodeCalls, 0);
      expect(error, isA<PixaFailure>());
      final PixaFailure failure = error as PixaFailure;
      expect(failure.stage, PixaStage.decode);
      expect(failure.retryability, PixaRetryability.notRetryable);
      expect(failure.safeMessage, contains('supported image signature'));
    },
  );

  test(
    'PixaProvider rejects mismatched built-in MIME before Flutter engine decode',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-mismatched-format-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));
      var engineDecodeCalls = 0;
      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'mismatched-format',
            () async => Uint8List.fromList('not a png'.codeUnits),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
          decoderOptions: const <String, Object?>{'mimeType': 'image/png'},
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        engineDecodeCalls += 1;
        throw StateError(
          'mismatched built-in MIME must not reach Flutter engine decode',
        );
      });
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          fail('mismatched built-in MIME should not produce an ImageInfo');
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object error = await errorCompleter.future.timeout(
        const Duration(seconds: 5),
      );
      completer.removeListener(listener);

      expect(engineDecodeCalls, 0);
      expect(error, isA<PixaFailure>());
      final PixaFailure failure = error as PixaFailure;
      expect(failure.stage, PixaStage.decode);
      expect(failure.retryability, PixaRetryability.notRetryable);
      expect(failure.safeMessage, contains('supported image signature'));
    },
  );

  test(
    'PixaProvider rejects plugin output with no display backend before engine',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-plugin-unknown-format-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final List<PixaEvent> events = <PixaEvent>[];
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          plugins: const <PixaPlugin>[_UnknownTranscodePlugin()],
          observers: <PixaObserver>[PixaCallbackObserver(events.add)],
        ),
      );
      var engineDecodeCalls = 0;
      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'plugin-unknown-format',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
          decoderOptions: const <String, Object?>{
            'mimeType': 'image/pixa-unknown-transcode',
          },
          pluginExecutionPolicy:
              const PixaPluginExecutionPolicy.runtimeFirstWithDart(),
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        engineDecodeCalls += 1;
        throw StateError(
          'plugin output without a display backend must not reach engine decode',
        );
      });
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          fail('unsupported plugin output should not produce an ImageInfo');
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object error = await errorCompleter.future.timeout(
        const Duration(seconds: 5),
      );
      completer.removeListener(listener);

      expect(engineDecodeCalls, 0);
      expect(error, isA<PixaFailure>());
      final PixaFailure failure = error as PixaFailure;
      expect(failure.stage, PixaStage.decode);
      expect(failure.retryability, PixaRetryability.notRetryable);
      expect(failure.safeMessage, contains('Unsupported image format'));
      final PixaEvent event = events.singleWhere(
        (PixaEvent event) => event.name == 'decode.failure',
      );
      expect(event.stage, PixaStage.decode);
      expect(event.failure, isNot(same(failure)));
      expect(event.failure?.requestId, failure.requestId);
      expect(event.failure?.stage, failure.stage);
      expect(event.failure?.safeMessage, failure.safeMessage);
      expect(event.failure?.retryability, failure.retryability);
      expect(event.failure?.originalError, isNull);
      expect(event.failure?.stackTrace, isNull);
      expect(event.attributes['backend'], 'engine');
      expect(event.attributes['execution'], 'flutter');
    },
  );

  test(
    'PixaProvider displays plugin decoder output using output MIME route',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-plugin-gif-output-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final List<PixaEvent> events = <PixaEvent>[];
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          plugins: const <PixaPlugin>[_GifTranscodePlugin()],
          observers: <PixaObserver>[PixaCallbackObserver(events.add)],
        ),
      );
      var engineDecodeCalls = 0;
      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'plugin-gif-output',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
          decoderOptions: const <String, Object?>{
            'mimeType': 'image/pixa-gif-transcode',
          },
          pluginExecutionPolicy:
              const PixaPluginExecutionPolicy.runtimeFirstWithDart(),
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        engineDecodeCalls += 1;
        return ui.instantiateImageCodec(_minimalGif());
      });
      final Completer<ImageInfo> imageCompleter = Completer<ImageInfo>();
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          if (!imageCompleter.isCompleted) {
            imageCompleter.complete(image);
          }
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object result = await Future.any<Object>(<Future<Object>>[
        imageCompleter.future,
        errorCompleter.future,
      ]).timeout(const Duration(seconds: 5));
      completer.removeListener(listener);
      if (result is ImageInfo) {
        result.dispose();
      }

      expect(result, isA<ImageInfo>());
      expect(engineDecodeCalls, 1);
      final PixaEvent start = events.singleWhere(
        (PixaEvent event) => event.name == 'decode.start',
      );
      expect(start.attributes['backend'], 'engine');
      expect(start.attributes['execution'], 'flutter');
    },
  );

  test(
    'PixaProvider displays cached plugin decoder output using payload route',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-plugin-gif-cache-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final List<PixaEvent> events = <PixaEvent>[];
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          plugins: const <PixaPlugin>[_GifTranscodePlugin()],
          observers: <PixaObserver>[PixaCallbackObserver(events.add)],
        ),
      );
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom(
          'plugin-gif-cache',
          () async => _minimalGif(),
        ),
        cachePolicy: const PixaCachePolicy(mode: PixaCacheMode.memoryOnly),
        decoderOptions: const <String, Object?>{
          'mimeType': 'image/pixa-gif-transcode',
        },
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithDart(),
      );
      var engineDecodeCalls = 0;

      Future<Object> loadOnce() async {
        final PixaProvider provider = PixaProvider(request: request);
        final ImageStreamCompleter completer = provider.loadImage(provider, (
          ui.ImmutableBuffer buffer, {
          ui.TargetImageSizeCallback? getTargetSize,
        }) async {
          engineDecodeCalls += 1;
          return ui.instantiateImageCodec(_minimalGif());
        });
        final Completer<ImageInfo> imageCompleter = Completer<ImageInfo>();
        final Completer<Object> errorCompleter = Completer<Object>();
        final ImageStreamListener listener = ImageStreamListener(
          (ImageInfo image, bool synchronousCall) {
            if (!imageCompleter.isCompleted) {
              imageCompleter.complete(image);
            }
          },
          onError: (Object error, StackTrace? stackTrace) {
            if (!errorCompleter.isCompleted) {
              errorCompleter.complete(error);
            }
          },
        );
        completer.addListener(listener);
        final Object result = await Future.any<Object>(<Future<Object>>[
          imageCompleter.future,
          errorCompleter.future,
        ]).timeout(const Duration(seconds: 5));
        completer.removeListener(listener);
        if (result is ImageInfo) {
          result.dispose();
        }
        return result;
      }

      final Object first = await loadOnce();
      final Object second = await loadOnce();

      expect(first, isA<ImageInfo>());
      expect(second, isA<ImageInfo>());
      expect(engineDecodeCalls, 2);
      expect(
        events.where((PixaEvent event) => event.name == 'plugin.decoder.start'),
        hasLength(1),
      );
      expect(
        events.map((PixaEvent event) => event.name),
        containsAll(<String>[
          'cache.decoder.memory.write',
          'cache.decoder.memory.hit',
        ]),
      );
    },
  );

  test(
    'PixaProvider rejects plugin output with mismatched built-in MIME before engine',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-plugin-bad-gif-output-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          plugins: const <PixaPlugin>[_InvalidGifTranscodePlugin()],
        ),
      );
      var engineDecodeCalls = 0;
      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'plugin-bad-gif-output',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
          decoderOptions: const <String, Object?>{
            'mimeType': 'image/pixa-invalid-gif-transcode',
          },
          pluginExecutionPolicy:
              const PixaPluginExecutionPolicy.runtimeFirstWithDart(),
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        engineDecodeCalls += 1;
        throw StateError(
          'mismatched plugin output MIME must not reach Flutter engine decode',
        );
      });
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          fail('mismatched plugin output should not produce an ImageInfo');
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object error = await errorCompleter.future.timeout(
        const Duration(seconds: 5),
      );
      completer.removeListener(listener);

      expect(engineDecodeCalls, 0);
      expect(error, isA<PixaFailure>());
      final PixaFailure failure = error as PixaFailure;
      expect(failure.stage, PixaStage.decode);
      expect(failure.retryability, PixaRetryability.notRetryable);
      expect(failure.safeMessage, contains('supported image signature'));
    },
  );

  test(
    'PixaProvider suppresses pipeline cancel errors after last listener removal',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-pipeline-cancel-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));

      final FlutterExceptionHandler? previousOnError = FlutterError.onError;
      final List<Object> cancelErrors = <Object>[];
      final List<Object> unexpectedErrors = <Object>[];
      FlutterError.onError = (FlutterErrorDetails details) {
        final Object exception = details.exception;
        if (exception is PixaFailure && exception.stage == PixaStage.cancel) {
          cancelErrors.add(exception);
          return;
        }
        unexpectedErrors.add(exception);
      };
      addTearDown(() {
        FlutterError.onError = previousOnError;
      });

      final Completer<void> fetchStarted = Completer<void>();
      final Completer<Uint8List> pendingBytes = Completer<Uint8List>();
      final List<Object> listenerErrors = <Object>[];
      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom('pipeline-cancel', () async {
            fetchStarted.complete();
            return pendingBytes.future;
          }),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        throw StateError('cancelled provider load must not decode');
      });
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          fail('cancelled provider load should not produce an image');
        },
        onError: (Object error, StackTrace? stackTrace) {
          listenerErrors.add(error);
        },
      );

      completer.addListener(listener);
      await fetchStarted.future.timeout(const Duration(seconds: 5));
      completer.removeListener(listener);
      pendingBytes.complete(_minimalGif());
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(listenerErrors, isEmpty);
      expect(cancelErrors, isEmpty);
      expect(unexpectedErrors, isEmpty);
    },
  );

  test(
    'PixaProvider keeps shared in-flight load alive while duplicate consumer remains',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-shared-inflight-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final List<PixaEvent> events = <PixaEvent>[];
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          observers: <PixaObserver>[PixaCallbackObserver(events.add)],
        ),
      );

      final Completer<void> fetchStarted = Completer<void>();
      final Completer<Uint8List> pendingBytes = Completer<Uint8List>();
      var loaderCalls = 0;
      var decodeCalls = 0;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('shared-visible-image', () async {
          loaderCalls += 1;
          if (!fetchStarted.isCompleted) {
            fetchStarted.complete();
          }
          return pendingBytes.future;
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      Future<ui.Codec> decode(
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        decodeCalls += 1;
        return ui.instantiateImageCodec(_minimalGif());
      }

      final PixaProvider firstProvider = PixaProvider(request: request);
      final PixaProvider secondProvider = PixaProvider(request: request);
      final ImageStreamCompleter firstCompleter = firstProvider.loadImage(
        firstProvider,
        decode,
      );
      final ImageStreamCompleter secondCompleter = secondProvider.loadImage(
        secondProvider,
        decode,
      );
      final List<Object> firstErrors = <Object>[];
      final List<Object> secondErrors = <Object>[];
      final Completer<ImageInfo> secondImage = Completer<ImageInfo>();
      final ImageStreamListener firstListener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          image.dispose();
          fail('cancelled duplicate consumer should not receive an image');
        },
        onError: (Object error, StackTrace? stackTrace) {
          firstErrors.add(error);
        },
      );
      final ImageStreamListener secondListener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          if (!secondImage.isCompleted) {
            secondImage.complete(image);
          } else {
            image.dispose();
          }
        },
        onError: (Object error, StackTrace? stackTrace) {
          secondErrors.add(error);
        },
      );

      firstCompleter.addListener(firstListener);
      secondCompleter.addListener(secondListener);
      await fetchStarted.future.timeout(const Duration(seconds: 5));
      firstCompleter.removeListener(firstListener);
      await Future<void>.delayed(Duration.zero);
      pendingBytes.complete(_minimalGif());
      final ImageInfo image = await secondImage.future.timeout(
        const Duration(seconds: 5),
      );
      secondCompleter.removeListener(secondListener);
      image.dispose();

      expect(loaderCalls, 1);
      expect(decodeCalls, 1);
      expect(firstErrors, isEmpty);
      expect(secondErrors, isEmpty);
      expect(
        events.where((PixaEvent event) => event.name == 'scheduler.coalesced'),
        hasLength(1),
      );
      final PixaEvent cancel = events.singleWhere(
        (PixaEvent event) =>
            event.name == 'request.cancel' &&
            event.attributes['remainingListeners'] == 1,
      );
      expect(cancel.attributes['started'], isTrue);
      expect(
        events.where((PixaEvent event) => event.name == 'runtime.cancel'),
        isEmpty,
      );
    },
  );

  test(
    'equal providers resolved through Flutter ImageCache fan out progress to every consumer',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-progress-fanout-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final ImageCache imageCache = PaintingBinding.instance.imageCache;
      imageCache.clear();
      imageCache.clearLiveImages();
      addTearDown(() {
        imageCache.clear();
        imageCache.clearLiveImages();
      });
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));

      final Completer<void> fetchStarted = Completer<void>();
      final Completer<Uint8List> pendingBytes = Completer<Uint8List>();
      var loaderCalls = 0;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('shared-progress-image', () async {
          loaderCalls += 1;
          if (!fetchStarted.isCompleted) {
            fetchStarted.complete();
          }
          return pendingBytes.future;
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      final List<PixaProgress> firstProgress = <PixaProgress>[];
      final List<PixaProgress> secondProgress = <PixaProgress>[];
      final PixaProvider first = PixaProvider(
        request: request,
        onProgress: firstProgress.add,
      );
      final PixaProvider second = PixaProvider(
        request: request,
        onProgress: secondProgress.add,
      );
      final ImageStream firstStream = first.resolve(ImageConfiguration.empty);
      final Completer<ImageInfo> firstImage = Completer<ImageInfo>();
      final ImageStreamListener firstListener = ImageStreamListener((
        ImageInfo image,
        bool synchronousCall,
      ) {
        if (!firstImage.isCompleted) {
          firstImage.complete(image);
        } else {
          image.dispose();
        }
      });
      firstStream.addListener(firstListener);
      await fetchStarted.future.timeout(const Duration(seconds: 5));

      final ImageStream secondStream = second.resolve(ImageConfiguration.empty);
      final Completer<ImageInfo> secondImage = Completer<ImageInfo>();
      final ImageStreamListener secondListener = ImageStreamListener((
        ImageInfo image,
        bool synchronousCall,
      ) {
        if (!secondImage.isCompleted) {
          secondImage.complete(image);
        } else {
          image.dispose();
        }
      });
      secondStream.addListener(secondListener);

      pendingBytes.complete(_minimalGif());
      final List<ImageInfo> images = await Future.wait<ImageInfo>(
        <Future<ImageInfo>>[firstImage.future, secondImage.future],
      ).timeout(const Duration(seconds: 5));
      firstStream.removeListener(firstListener);
      secondStream.removeListener(secondListener);
      for (final ImageInfo image in images) {
        image.dispose();
      }

      expect(loaderCalls, 1);
      expect(firstProgress, isNotEmpty);
      expect(secondProgress, isNotEmpty);
      expect(
        secondProgress.any(
          (PixaProgress progress) => progress.stage == PixaStage.complete,
        ),
        isTrue,
      );
    },
  );

  test(
    'removed image stream consumer stops receiving shared progress',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-progress-detach-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final ImageCache imageCache = PaintingBinding.instance.imageCache;
      imageCache.clear();
      imageCache.clearLiveImages();
      addTearDown(() {
        imageCache.clear();
        imageCache.clearLiveImages();
      });
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));

      final Completer<void> fetchStarted = Completer<void>();
      final Completer<Uint8List> pendingBytes = Completer<Uint8List>();
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('detached-progress-image', () async {
          fetchStarted.complete();
          return pendingBytes.future;
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      final List<PixaProgress> removedProgress = <PixaProgress>[];
      final List<PixaProgress> activeProgress = <PixaProgress>[];
      final ImageStream removedStream = PixaProvider(
        request: request,
        onProgress: removedProgress.add,
      ).resolve(ImageConfiguration.empty);
      final ImageStream activeStream = PixaProvider(
        request: request,
        onProgress: activeProgress.add,
      ).resolve(ImageConfiguration.empty);
      final ImageStreamListener removedListener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) => image.dispose(),
      );
      final Completer<ImageInfo> activeImage = Completer<ImageInfo>();
      final ImageStreamListener activeListener = ImageStreamListener((
        ImageInfo image,
        bool synchronousCall,
      ) {
        if (!activeImage.isCompleted) {
          activeImage.complete(image);
        } else {
          image.dispose();
        }
      });

      removedStream.addListener(removedListener);
      activeStream.addListener(activeListener);
      await fetchStarted.future.timeout(const Duration(seconds: 5));
      removedStream.removeListener(removedListener);
      final int progressCountAtRemoval = removedProgress.length;

      pendingBytes.complete(_minimalGif());
      final ImageInfo image = await activeImage.future.timeout(
        const Duration(seconds: 5),
      );
      activeStream.removeListener(activeListener);
      image.dispose();

      expect(removedProgress, hasLength(progressCountAtRemoval));
      expect(
        activeProgress.any(
          (PixaProgress progress) => progress.stage == PixaStage.complete,
        ),
        isTrue,
      );
    },
  );

  test(
    'synchronous cache-hit self-removal does not retain progress subscription',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-progress-sync-remove-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final ImageCache imageCache = PaintingBinding.instance.imageCache;
      imageCache.clear();
      imageCache.clearLiveImages();
      addTearDown(() {
        imageCache.clear();
        imageCache.clearLiveImages();
      });
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));

      final Completer<void> fetchStarted = Completer<void>();
      final Completer<Uint8List> pendingBytes = Completer<Uint8List>();
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('sync-remove-progress', () async {
          fetchStarted.complete();
          return pendingBytes.future;
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      final ui.Image cachedImage = await createTestImage(width: 1, height: 1);
      addTearDown(cachedImage.dispose);
      final PixaProvider seedProvider = PixaProvider(request: request);
      imageCache.putIfAbsent(
        seedProvider,
        () => OneFrameImageStreamCompleter(
          SynchronousFuture<ImageInfo>(ImageInfo(image: cachedImage.clone())),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final List<PixaProgress> removedProgress = <PixaProgress>[];
      final ImageStream removedStream = PixaProvider(
        request: request,
        onProgress: removedProgress.add,
      ).resolve(ImageConfiguration.empty);
      late final ImageStreamListener removedListener;
      var removedSynchronously = false;
      removedListener = ImageStreamListener((
        ImageInfo image,
        bool synchronousCall,
      ) {
        removedSynchronously = synchronousCall;
        image.dispose();
        removedStream.removeListener(removedListener);
      });
      removedStream.addListener(removedListener);
      expect(removedSynchronously, isTrue);

      expect(imageCache.evict(seedProvider), isTrue);
      final List<PixaProgress> activeProgress = <PixaProgress>[];
      final ImageStream activeStream = PixaProvider(
        request: request,
        onProgress: activeProgress.add,
      ).resolve(ImageConfiguration.empty);
      final Completer<ImageInfo> activeImage = Completer<ImageInfo>();
      final ImageStreamListener activeListener = ImageStreamListener((
        ImageInfo image,
        bool synchronousCall,
      ) {
        if (!activeImage.isCompleted) {
          activeImage.complete(image);
        } else {
          image.dispose();
        }
      });
      activeStream.addListener(activeListener);
      await fetchStarted.future.timeout(const Duration(seconds: 5));
      pendingBytes.complete(_minimalGif());
      final ImageInfo image = await activeImage.future.timeout(
        const Duration(seconds: 5),
      );
      activeStream.removeListener(activeListener);
      image.dispose();

      expect(removedProgress, isEmpty);
      expect(activeProgress, isNotEmpty);
    },
  );

  test(
    'synchronous cached error self-removal does not retain progress subscription',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-progress-sync-error-remove-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final ImageCache imageCache = PaintingBinding.instance.imageCache;
      imageCache.clear();
      imageCache.clearLiveImages();
      addTearDown(() {
        imageCache.clear();
        imageCache.clearLiveImages();
      });
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));

      final Completer<void> fetchStarted = Completer<void>();
      final Completer<Uint8List> pendingBytes = Completer<Uint8List>();
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('sync-error-remove-progress', () async {
          fetchStarted.complete();
          return pendingBytes.future;
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      final _TestImageStreamCompleter cachedErrorCompleter =
          _TestImageStreamCompleter();
      final ImageStreamCompleterHandle keepAlive = cachedErrorCompleter
          .keepAlive();
      final ImageStreamListener seedErrorListener = ImageStreamListener((
        ImageInfo image,
        bool synchronousCall,
      ) {
        fail('cached error seed must not produce an image');
      }, onError: (Object error, StackTrace? stackTrace) {});
      cachedErrorCompleter.addListener(seedErrorListener);
      cachedErrorCompleter.reportError(
        exception: StateError('cached image failure'),
        stack: StackTrace.empty,
        silent: true,
      );
      cachedErrorCompleter.removeListener(seedErrorListener);
      final PixaProvider seedProvider = PixaProvider(request: request);
      imageCache.putIfAbsent(seedProvider, () => cachedErrorCompleter);
      keepAlive.dispose();

      final List<PixaProgress> removedProgress = <PixaProgress>[];
      final ImageStream removedStream = PixaProvider(
        request: request,
        onProgress: removedProgress.add,
      ).resolve(ImageConfiguration.empty);
      late final ImageStreamListener removedListener;
      var removedSynchronously = false;
      removedListener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          image.dispose();
          fail('cached error stream must not produce an image');
        },
        onError: (Object error, StackTrace? stackTrace) {
          removedSynchronously = true;
          removedStream.removeListener(removedListener);
        },
      );
      removedStream.addListener(removedListener);
      expect(removedSynchronously, isTrue);

      expect(imageCache.evict(seedProvider), isTrue);
      final List<PixaProgress> activeProgress = <PixaProgress>[];
      final ImageStream activeStream = PixaProvider(
        request: request,
        onProgress: activeProgress.add,
      ).resolve(ImageConfiguration.empty);
      final Completer<ImageInfo> activeImage = Completer<ImageInfo>();
      final ImageStreamListener activeListener = ImageStreamListener((
        ImageInfo image,
        bool synchronousCall,
      ) {
        if (!activeImage.isCompleted) {
          activeImage.complete(image);
        } else {
          image.dispose();
        }
      });
      activeStream.addListener(activeListener);
      await fetchStarted.future.timeout(const Duration(seconds: 5));
      pendingBytes.complete(_minimalGif());
      final ImageInfo image = await activeImage.future.timeout(
        const Duration(seconds: 5),
      );
      activeStream.removeListener(activeListener);
      image.dispose();

      expect(removedProgress, isEmpty);
      expect(activeProgress, isNotEmpty);
    },
  );

  test(
    'cached image bound after listener registration is not synchronous',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-initial-listener-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final ImageCache imageCache = PaintingBinding.instance.imageCache;
      imageCache.clear();
      imageCache.clearLiveImages();
      addTearDown(() {
        imageCache.clear();
        imageCache.clearLiveImages();
      });
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));

      final PixaRequest request = PixaRequest(
        source: PixaSource.custom(
          'initial-listener-cache-hit',
          () async => _minimalGif(),
        ),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      final ui.Image cachedImage = await createTestImage(width: 1, height: 1);
      addTearDown(cachedImage.dispose);
      final PixaProvider provider = PixaProvider(
        request: request,
        onProgress: (_) {},
      );
      imageCache.putIfAbsent(
        provider,
        () => OneFrameImageStreamCompleter(
          SynchronousFuture<ImageInfo>(ImageInfo(image: cachedImage.clone())),
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final ImageStream stream = ImageStream();
      bool? synchronousCall;
      final ImageStreamListener listener = ImageStreamListener((
        ImageInfo image,
        bool synchronous,
      ) {
        synchronousCall = synchronous;
        image.dispose();
      });
      stream.addListener(listener);
      provider.resolveStreamForKey(ImageConfiguration.empty, stream, provider, (
        Object error,
        StackTrace? stackTrace,
      ) {
        fail('cached image resolution failed: $error');
      });

      expect(synchronousCall, isFalse);
      stream.removeListener(listener);
    },
  );

  test('equal provider resolution promotes queued request priority', () async {
    final Directory cacheRoot = await Directory.systemTemp.createTemp(
      'pixa-provider-priority-promotion-',
    );
    addTearDown(() => cacheRoot.delete(recursive: true));
    final ImageCache imageCache = PaintingBinding.instance.imageCache;
    imageCache.clear();
    imageCache.clearLiveImages();
    addTearDown(() {
      imageCache.clear();
      imageCache.clearLiveImages();
    });
    final Completer<String> secondStarted = Completer<String>();
    var startEvents = 0;
    await Pixa.configure(
      PixaConfig(
        cacheRootPath: cacheRoot.path,
        networkConcurrency: 1,
        observers: <PixaObserver>[
          PixaCallbackObserver((PixaEvent event) {
            if (event.name != 'scheduler.start') {
              return;
            }
            startEvents += 1;
            if (startEvents == 2 && !secondStarted.isCompleted) {
              secondStarted.complete(event.request!.sourceLabel);
            }
          }),
        ],
      ),
    );

    final Completer<Uint8List> blockerBytes = Completer<Uint8List>();
    final Completer<void> blockerStarted = Completer<void>();
    final PixaPipelineHandle blockerHandle = Pixa.pipeline.startLoad(
      PixaRequest(
        source: PixaSource.custom('provider-priority-blocker', () {
          blockerStarted.complete();
          return blockerBytes.future;
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      ),
    );
    final Future<void> blockerDrain = _drainPipelineHandle(blockerHandle);
    await blockerStarted.future.timeout(const Duration(seconds: 5));

    final PixaRequest lowPriorityRequest = PixaRequest(
      source: PixaSource.custom(
        'provider-priority-target',
        () async => _minimalGif(),
      ),
      cachePolicy: const PixaCachePolicy.noStore(),
      priority: PixaPriority.low,
    );
    final ImageStream lowPriorityStream = PixaProvider(
      request: lowPriorityRequest,
    ).resolve(ImageConfiguration.empty);
    final ImageStreamListener lowPriorityListener = ImageStreamListener(
      (ImageInfo image, bool synchronousCall) => image.dispose(),
    );
    lowPriorityStream.addListener(lowPriorityListener);
    await _waitForQueueDepth(1);

    final PixaPipelineHandle normalHandle = Pixa.pipeline.startLoad(
      PixaRequest(
        source: PixaSource.custom(
          'provider-priority-normal',
          () async => _minimalGif(),
        ),
        cachePolicy: const PixaCachePolicy.noStore(),
        priority: PixaPriority.normal,
      ),
    );
    final Future<void> normalDrain = _drainPipelineHandle(normalHandle);
    await _waitForQueueDepth(2);

    PixaProvider(
      request: lowPriorityRequest.copyWith(priority: PixaPriority.immediate),
    ).resolve(ImageConfiguration.empty);
    blockerBytes.complete(_minimalGif());
    final String started = await secondStarted.future.timeout(
      const Duration(seconds: 5),
    );

    expect(started, 'custom:provider-priority-target');

    lowPriorityStream.removeListener(lowPriorityListener);
    normalHandle.cancel();
    await blockerDrain;
    await normalDrain;
  });

  test(
    'back-to-back equal provider resolution preserves priority promotion',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-priority-race-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final ImageCache imageCache = PaintingBinding.instance.imageCache;
      imageCache.clear();
      imageCache.clearLiveImages();
      addTearDown(() {
        imageCache.clear();
        imageCache.clearLiveImages();
      });
      final Completer<String> secondStarted = Completer<String>();
      var startEvents = 0;
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          networkConcurrency: 1,
          observers: <PixaObserver>[
            PixaCallbackObserver((PixaEvent event) {
              if (event.name != 'scheduler.start') {
                return;
              }
              startEvents += 1;
              if (startEvents == 2 && !secondStarted.isCompleted) {
                secondStarted.complete(event.request!.sourceLabel);
              }
            }),
          ],
        ),
      );

      final Completer<Uint8List> blockerBytes = Completer<Uint8List>();
      final Completer<void> blockerStarted = Completer<void>();
      final PixaPipelineHandle blockerHandle = Pixa.pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom('provider-priority-race-blocker', () {
            blockerStarted.complete();
            return blockerBytes.future;
          }),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      final Future<void> blockerDrain = _drainPipelineHandle(blockerHandle);
      await blockerStarted.future.timeout(const Duration(seconds: 5));

      final PixaRequest lowPriorityRequest = PixaRequest(
        source: PixaSource.custom(
          'provider-priority-race-target',
          () async => _minimalGif(),
        ),
        cachePolicy: const PixaCachePolicy.noStore(),
        priority: PixaPriority.low,
      );
      final ImageStream lowPriorityStream = PixaProvider(
        request: lowPriorityRequest,
      ).resolve(ImageConfiguration.empty);
      final ImageStreamListener lowPriorityListener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) => image.dispose(),
      );
      lowPriorityStream.addListener(lowPriorityListener);
      PixaProvider(
        request: lowPriorityRequest.copyWith(priority: PixaPriority.immediate),
      ).resolve(ImageConfiguration.empty);

      final PixaPipelineHandle normalHandle = Pixa.pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom(
            'provider-priority-race-normal',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
          priority: PixaPriority.normal,
        ),
      );
      final Future<void> normalDrain = _drainPipelineHandle(normalHandle);
      await _waitForQueueDepth(2);

      blockerBytes.complete(_minimalGif());
      final String started = await secondStarted.future.timeout(
        const Duration(seconds: 5),
      );

      expect(started, 'custom:provider-priority-race-target');

      lowPriorityStream.removeListener(lowPriorityListener);
      normalHandle.cancel();
      await blockerDrain;
      await normalDrain;
    },
  );

  test(
    'completed decoded cache hit does not promote independent pipeline work',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-completed-cache-priority-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final ImageCache imageCache = PaintingBinding.instance.imageCache;
      imageCache.clear();
      imageCache.clearLiveImages();
      addTearDown(() {
        imageCache.clear();
        imageCache.clearLiveImages();
      });
      final Completer<String> secondStarted = Completer<String>();
      var startEvents = 0;
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          networkConcurrency: 1,
          observers: <PixaObserver>[
            PixaCallbackObserver((PixaEvent event) {
              if (event.name != 'scheduler.start') {
                return;
              }
              startEvents += 1;
              if (startEvents == 2 && !secondStarted.isCompleted) {
                secondStarted.complete(event.request!.sourceLabel);
              }
            }),
          ],
        ),
      );

      final Completer<Uint8List> blockerBytes = Completer<Uint8List>();
      final Completer<void> blockerStarted = Completer<void>();
      final PixaPipelineHandle blockerHandle = Pixa.pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom('completed-cache-priority-blocker', () {
            blockerStarted.complete();
            return blockerBytes.future;
          }),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      final Future<void> blockerDrain = _drainPipelineHandle(blockerHandle);
      await blockerStarted.future.timeout(const Duration(seconds: 5));

      final PixaRequest targetRequest = PixaRequest(
        source: PixaSource.custom(
          'completed-cache-priority-target',
          () async => _minimalGif(),
        ),
        cachePolicy: const PixaCachePolicy.noStore(),
        priority: PixaPriority.low,
      );
      final ui.Image cachedImage = await createTestImage(width: 1, height: 1);
      addTearDown(cachedImage.dispose);
      final PixaProvider cachedProvider = PixaProvider(request: targetRequest);
      imageCache.putIfAbsent(
        cachedProvider,
        () => OneFrameImageStreamCompleter(
          SynchronousFuture<ImageInfo>(ImageInfo(image: cachedImage.clone())),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(imageCache.statusForKey(cachedProvider).pending, isFalse);

      final PixaPipelineHandle targetHandle = Pixa.pipeline.startLoad(
        targetRequest,
      );
      final Future<void> targetDrain = _drainPipelineHandle(targetHandle);
      final PixaPipelineHandle normalHandle = Pixa.pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom(
            'completed-cache-priority-normal',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
          priority: PixaPriority.normal,
        ),
      );
      final Future<void> normalDrain = _drainPipelineHandle(normalHandle);
      await _waitForQueueDepth(2);

      PixaProvider(
        request: targetRequest.copyWith(priority: PixaPriority.immediate),
      ).resolve(ImageConfiguration.empty);
      blockerBytes.complete(_minimalGif());
      final String started = await secondStarted.future.timeout(
        const Duration(seconds: 5),
      );

      expect(started, 'custom:completed-cache-priority-normal');

      targetHandle.cancel();
      normalHandle.cancel();
      await blockerDrain;
      await targetDrain;
      await normalDrain;
    },
  );

  test('PixaProvider limits concurrent Flutter decode callbacks', () async {
    final Directory cacheRoot = await Directory.systemTemp.createTemp(
      'pixa-provider-decode-limit-',
    );
    addTearDown(() => cacheRoot.delete(recursive: true));
    await Pixa.configure(
      PixaConfig(cacheRootPath: cacheRoot.path, decodeConcurrency: 1),
    );

    final Completer<void> firstEntered = Completer<void>();
    final Completer<void> secondEntered = Completer<void>();
    final Completer<void> releaseFirst = Completer<void>();
    var activeDecodes = 0;
    var maxActiveDecodes = 0;
    var decodeCalls = 0;

    Future<ui.Codec> decode(
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) async {
      activeDecodes += 1;
      if (activeDecodes > maxActiveDecodes) {
        maxActiveDecodes = activeDecodes;
      }
      decodeCalls += 1;
      if (decodeCalls == 1) {
        firstEntered.complete();
        await releaseFirst.future;
      } else {
        secondEntered.complete();
      }
      activeDecodes -= 1;
      throw StateError('stop decode after concurrency assertion');
    }

    final PixaProvider first = PixaProvider(
      request: PixaRequest(
        source: PixaSource.custom('decode-limit-a', () async => _minimalGif()),
        cachePolicy: const PixaCachePolicy.noStore(),
      ),
    );
    final PixaProvider second = PixaProvider(
      request: PixaRequest(
        source: PixaSource.custom('decode-limit-b', () async => _minimalGif()),
        cachePolicy: const PixaCachePolicy.noStore(),
      ),
    );
    final ImageStreamCompleter firstCompleter = first.loadImage(first, decode);
    final ImageStreamCompleter secondCompleter = second.loadImage(
      second,
      decode,
    );
    final Completer<Object> firstError = Completer<Object>();
    final Completer<Object> secondError = Completer<Object>();
    final ImageStreamListener firstListener = ImageStreamListener(
      (ImageInfo image, bool synchronousCall) {
        fail('first decode should fail after assertion');
      },
      onError: (Object error, StackTrace? stackTrace) {
        if (!firstError.isCompleted) {
          firstError.complete(error);
        }
      },
    );
    final ImageStreamListener secondListener = ImageStreamListener(
      (ImageInfo image, bool synchronousCall) {
        fail('second decode should fail after assertion');
      },
      onError: (Object error, StackTrace? stackTrace) {
        if (!secondError.isCompleted) {
          secondError.complete(error);
        }
      },
    );

    firstCompleter.addListener(firstListener);
    secondCompleter.addListener(secondListener);
    await firstEntered.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(decodeCalls, 1);
    expect(maxActiveDecodes, 1);

    releaseFirst.complete();
    await secondEntered.future.timeout(const Duration(seconds: 5));
    await Future.wait<Object>(<Future<Object>>[
      firstError.future,
      secondError.future,
    ]).timeout(const Duration(seconds: 5));
    firstCompleter.removeListener(firstListener);
    secondCompleter.removeListener(secondListener);

    expect(decodeCalls, 2);
    expect(maxActiveDecodes, 1);
  });

  test(
    'PixaProvider does not report image errors when gated completion is cancelled',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-completion-cancel-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          decodeConcurrency: 2,
          maxImageCompletionsPerFrame: 1,
        ),
      );
      await _waitForCompletionGateIdle();

      final FlutterExceptionHandler? previousOnError = FlutterError.onError;
      final List<FlutterErrorDetails> cancelErrors = <FlutterErrorDetails>[];
      final List<FlutterErrorDetails> unexpectedErrors =
          <FlutterErrorDetails>[];
      FlutterError.onError = (FlutterErrorDetails details) {
        final Object exception = details.exception;
        if (exception is PixaFailure && exception.stage == PixaStage.cancel) {
          cancelErrors.add(details);
          return;
        }
        unexpectedErrors.add(details);
      };
      addTearDown(() {
        FlutterError.onError = previousOnError;
      });

      final Completer<void> firstDecoded = Completer<void>();
      final Completer<void> secondDecoded = Completer<void>();
      final _TrackingCodec secondCodec = _TrackingCodec();

      Future<ui.Codec> firstDecode(
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        final ui.Codec codec = await ui.instantiateImageCodec(_minimalGif());
        firstDecoded.complete();
        return codec;
      }

      Future<ui.Codec> secondDecode(
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        await firstDecoded.future;
        secondDecoded.complete();
        return secondCodec;
      }

      final PixaProvider first = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'completion-cancel-a',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      final PixaProvider second = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'completion-cancel-b',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      final ImageStreamCompleter firstCompleter = first.loadImage(
        first,
        firstDecode,
      );
      final ImageStreamCompleter secondCompleter = second.loadImage(
        second,
        secondDecode,
      );
      final ImageStreamListener firstListener = ImageStreamListener((
        ImageInfo image,
        bool synchronousCall,
      ) {
        image.dispose();
      });
      final ImageStreamListener secondListener = ImageStreamListener((
        ImageInfo image,
        bool synchronousCall,
      ) {
        image.dispose();
      });

      firstCompleter.addListener(firstListener);
      secondCompleter.addListener(secondListener);
      await secondDecoded.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);
      final Map<String, Object?> queuedSnapshot = PixaDebugInspector.snapshot()
          .toJson();
      final Map<String, Object?> queuedDecoder =
          queuedSnapshot['displayDecoder']! as Map<String, Object?>;
      expect(queuedDecoder['completionQueueDepth'], 1);

      secondCompleter.removeListener(secondListener);
      await Future<void>.delayed(Duration.zero);
      final Map<String, Object?> cancelledSnapshot =
          PixaDebugInspector.snapshot().toJson();
      final Map<String, Object?> cancelledDecoder =
          cancelledSnapshot['displayDecoder']! as Map<String, Object?>;
      expect(cancelledDecoder['completionQueueDepth'], 0);
      expect(
        cancelledDecoder['completionFrameScheduled'],
        isFalse,
        reason: 'Cancelling the final queued completion must unschedule it.',
      );
      expect(secondCodec.isDisposed, isTrue);

      firstCompleter.removeListener(firstListener);

      expect(cancelErrors, isEmpty);
      expect(unexpectedErrors, isEmpty);
    },
  );

  test('PixaProvider paces image completions across frame budget', () async {
    final Directory cacheRoot = await Directory.systemTemp.createTemp(
      'pixa-provider-completion-budget-',
    );
    addTearDown(() => cacheRoot.delete(recursive: true));
    await Pixa.configure(
      PixaConfig(
        cacheRootPath: cacheRoot.path,
        decodeConcurrency: 2,
        maxImageCompletionsPerFrame: 1,
      ),
    );
    await _waitForCompletionGateIdle();

    final Completer<void> firstDecodeReturned = Completer<void>();
    final Completer<void> secondDecodeReturned = Completer<void>();

    Future<ui.Codec> firstDecode(
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) async {
      final ui.Codec codec = await ui.instantiateImageCodec(_minimalGif());
      firstDecodeReturned.complete();
      return codec;
    }

    Future<ui.Codec> secondDecode(
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) async {
      final ui.Codec codec = await ui.instantiateImageCodec(_minimalGif());
      secondDecodeReturned.complete();
      return codec;
    }

    final PixaProvider first = PixaProvider(
      request: PixaRequest(
        source: PixaSource.custom(
          'completion-budget-a',
          () async => _minimalGif(),
        ),
        cachePolicy: const PixaCachePolicy.noStore(),
      ),
    );
    final PixaProvider second = PixaProvider(
      request: PixaRequest(
        source: PixaSource.custom(
          'completion-budget-b',
          () async => _minimalGif(),
        ),
        cachePolicy: const PixaCachePolicy.noStore(),
      ),
    );
    final ImageStreamCompleter firstCompleter = first.loadImage(
      first,
      firstDecode,
    );
    final ImageStreamCompleter secondCompleter = second.loadImage(
      second,
      secondDecode,
    );
    final Completer<ImageInfo> firstImage = Completer<ImageInfo>();
    final Completer<ImageInfo> secondImage = Completer<ImageInfo>();
    final ImageStreamListener firstListener = ImageStreamListener((
      ImageInfo image,
      bool synchronousCall,
    ) {
      if (!firstImage.isCompleted) {
        firstImage.complete(image);
      } else {
        image.dispose();
      }
    });
    final ImageStreamListener secondListener = ImageStreamListener((
      ImageInfo image,
      bool synchronousCall,
    ) {
      if (!secondImage.isCompleted) {
        secondImage.complete(image);
      } else {
        image.dispose();
      }
    });
    var listenersAttached = false;
    addTearDown(() {
      if (listenersAttached) {
        firstCompleter.removeListener(firstListener);
        secondCompleter.removeListener(secondListener);
      }
    });

    firstCompleter.addListener(firstListener);
    secondCompleter.addListener(secondListener);
    listenersAttached = true;
    await Future.wait<void>(<Future<void>>[
      firstDecodeReturned.future,
      secondDecodeReturned.future,
    ]).timeout(const Duration(seconds: 5));
    await Future<void>.delayed(Duration.zero);
    final Map<String, Object?> snapshot = PixaDebugInspector.snapshot()
        .toJson();
    final Map<String, Object?> displayDecoder =
        snapshot['displayDecoder']! as Map<String, Object?>;

    expect(displayDecoder['completionQueueDepth'], 1);
    expect(displayDecoder['completionsReleasedThisFrame'], 1);
    expect(displayDecoder['completionFrameScheduled'], isTrue);
    expect(
      <bool>[
        firstImage.isCompleted,
        secondImage.isCompleted,
      ].where((bool completed) => completed).length,
      lessThanOrEqualTo(1),
      reason: 'At most one listener may pass the current frame budget.',
    );

    final ImageInfo firstInfo = await firstImage.future.timeout(
      const Duration(seconds: 5),
    );
    addTearDown(firstInfo.dispose);
    final ImageInfo secondInfo = await secondImage.future.timeout(
      const Duration(seconds: 5),
    );
    addTearDown(secondInfo.dispose);
    firstCompleter.removeListener(firstListener);
    secondCompleter.removeListener(secondListener);
    listenersAttached = false;
  });

  test(
    'PixaProvider gates burst image completions behind frame budget',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-completion-burst-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          decodeConcurrency: 12,
          maxImageCompletionsPerFrame: 3,
        ),
      );
      await _waitForCompletionGateIdle();

      const int imageCount = 12;
      final List<Completer<void>> decodeReturned =
          List<Completer<void>>.generate(imageCount, (_) => Completer<void>());
      final List<Completer<ImageInfo>> delivered =
          List<Completer<ImageInfo>>.generate(
            imageCount,
            (_) => Completer<ImageInfo>(),
          );
      final List<ImageInfo> retainedImages = <ImageInfo>[];
      addTearDown(() {
        for (final ImageInfo image in retainedImages) {
          image.dispose();
        }
      });

      Future<ui.Codec> decodeAt(
        int index,
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        final ui.Codec codec = await ui.instantiateImageCodec(_minimalGif());
        decodeReturned[index].complete();
        return codec;
      }

      final List<PixaProvider> providers = List<PixaProvider>.generate(
        imageCount,
        (int index) => PixaProvider(
          request: PixaRequest(
            source: PixaSource.custom(
              'completion-burst-$index',
              () async => _minimalGif(),
            ),
            cachePolicy: const PixaCachePolicy.noStore(),
          ),
        ),
      );
      final List<ImageStreamCompleter> completers =
          List<ImageStreamCompleter>.generate(
            imageCount,
            (int index) => providers[index].loadImage(
              providers[index],
              (
                ui.ImmutableBuffer buffer, {
                ui.TargetImageSizeCallback? getTargetSize,
              }) => decodeAt(index, buffer, getTargetSize: getTargetSize),
            ),
          );
      final List<ImageStreamListener> listeners =
          List<ImageStreamListener>.generate(imageCount, (int index) {
            return ImageStreamListener((ImageInfo image, bool synchronousCall) {
              if (!delivered[index].isCompleted) {
                retainedImages.add(image);
                delivered[index].complete(image);
              } else {
                image.dispose();
              }
            });
          });
      addTearDown(() {
        for (var index = 0; index < imageCount; index += 1) {
          completers[index].removeListener(listeners[index]);
        }
      });

      for (var index = 0; index < imageCount; index += 1) {
        completers[index].addListener(listeners[index]);
      }
      await Future.wait<void>(
        decodeReturned.map((Completer<void> completer) => completer.future),
      ).timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);

      final Map<String, Object?> firstSnapshot = PixaDebugInspector.snapshot()
          .toJson();
      final Map<String, Object?> firstDisplayDecoder =
          firstSnapshot['displayDecoder']! as Map<String, Object?>;
      final int firstQueueDepth =
          firstDisplayDecoder['completionQueueDepth']! as int;
      final int firstReleasedThisFrame =
          firstDisplayDecoder['completionsReleasedThisFrame']! as int;
      final int firstDelivered = delivered
          .where((Completer<ImageInfo> completer) => completer.isCompleted)
          .length;
      expect(firstQueueDepth, inInclusiveRange(1, imageCount - 3));
      expect(firstReleasedThisFrame, inInclusiveRange(0, 3));
      expect(firstDisplayDecoder['completionFrameScheduled'], isTrue);
      expect(firstDelivered, lessThan(imageCount));
      expect(firstDelivered, lessThanOrEqualTo(imageCount - firstQueueDepth));

      await Future.wait<ImageInfo>(
        delivered.map((Completer<ImageInfo> completer) => completer.future),
      ).timeout(const Duration(seconds: 5));
      final Map<String, Object?> drainedSnapshot = PixaDebugInspector.snapshot()
          .toJson();
      final Map<String, Object?> drainedDisplayDecoder =
          drainedSnapshot['displayDecoder']! as Map<String, Object?>;
      expect(drainedDisplayDecoder['completionQueueDepth'], 0);
    },
  );

  test(
    'PixaProvider releases queued completions on Flutter frame boundary',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-completion-frame-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          decodeConcurrency: 2,
          maxImageCompletionsPerFrame: 1,
        ),
      );
      await _waitForCompletionGateIdle();
      final int transientCallbacksBefore =
          SchedulerBinding.instance.transientCallbackCount;

      final Completer<void> firstDecodeReturned = Completer<void>();
      final Completer<void> secondDecodeReturned = Completer<void>();

      Future<ui.Codec> firstDecode(
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        final ui.Codec codec = await ui.instantiateImageCodec(_minimalGif());
        firstDecodeReturned.complete();
        return codec;
      }

      Future<ui.Codec> secondDecode(
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        final ui.Codec codec = await ui.instantiateImageCodec(_minimalGif());
        secondDecodeReturned.complete();
        return codec;
      }

      final PixaProvider first = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'completion-frame-a',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      final PixaProvider second = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'completion-frame-b',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      final ImageStreamCompleter firstCompleter = first.loadImage(
        first,
        firstDecode,
      );
      final ImageStreamCompleter secondCompleter = second.loadImage(
        second,
        secondDecode,
      );
      final Completer<ImageInfo> firstImage = Completer<ImageInfo>();
      final Completer<ImageInfo> secondImage = Completer<ImageInfo>();
      final List<ImageInfo> retainedImages = <ImageInfo>[];
      addTearDown(() {
        for (final ImageInfo image in retainedImages) {
          image.dispose();
        }
      });
      final ImageStreamListener firstListener = ImageStreamListener((
        ImageInfo image,
        bool synchronousCall,
      ) {
        retainedImages.add(image);
        if (!firstImage.isCompleted) {
          firstImage.complete(image);
        }
      });
      final ImageStreamListener secondListener = ImageStreamListener((
        ImageInfo image,
        bool synchronousCall,
      ) {
        retainedImages.add(image);
        if (!secondImage.isCompleted) {
          secondImage.complete(image);
        }
      });
      addTearDown(() {
        firstCompleter.removeListener(firstListener);
        secondCompleter.removeListener(secondListener);
      });

      firstCompleter.addListener(firstListener);
      secondCompleter.addListener(secondListener);
      await Future.wait<void>(<Future<void>>[
        firstDecodeReturned.future,
        secondDecodeReturned.future,
      ]).timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);

      final Map<String, Object?> beforeFrame = PixaDebugInspector.snapshot()
          .toJson();
      final Map<String, Object?> beforeDisplayDecoder =
          beforeFrame['displayDecoder']! as Map<String, Object?>;
      expect(beforeDisplayDecoder['completionQueueDepth'], 1);
      expect(secondImage.isCompleted, isFalse);
      expect(
        SchedulerBinding.instance.transientCallbackCount,
        greaterThan(transientCallbacksBefore),
      );

      _testFrameTimestamp += const Duration(milliseconds: 1);
      SchedulerBinding.instance.handleBeginFrame(_testFrameTimestamp);
      expect(
        SchedulerBinding.instance.transientCallbackCount,
        lessThanOrEqualTo(transientCallbacksBefore),
        reason: 'The completion gate must not schedule a second frame.',
      );
      SchedulerBinding.instance.handleDrawFrame();
      await Future<void>.delayed(Duration.zero);

      final Map<String, Object?> afterFrame = PixaDebugInspector.snapshot()
          .toJson();
      final Map<String, Object?> afterDisplayDecoder =
          afterFrame['displayDecoder']! as Map<String, Object?>;
      expect(afterDisplayDecoder['completionQueueDepth'], 0);
      expect(
        afterDisplayDecoder['completionFrameScheduled'],
        isFalse,
        reason: 'A drained completion queue must not schedule another frame.',
      );
      expect(
        SchedulerBinding.instance.transientCallbackCount,
        lessThanOrEqualTo(transientCallbacksBefore),
        reason: 'A drained completion queue must not leave an idle callback.',
      );
      await firstImage.future.timeout(const Duration(seconds: 5));
      await secondImage.future.timeout(const Duration(seconds: 5));
      final Map<String, Object?> drainedSnapshot = PixaDebugInspector.snapshot()
          .toJson();
      final Map<String, Object?> drainedDisplayDecoder =
          drainedSnapshot['displayDecoder']! as Map<String, Object?>;
      expect(drainedDisplayDecoder['completionQueueDepth'], 0);
      expect(drainedDisplayDecoder['completionFrameScheduled'], isFalse);
    },
  );

  test(
    'PixaProvider does not schedule a frame when completion fits the budget',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-completion-idle-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          decodeConcurrency: 1,
          maxImageCompletionsPerFrame: 4,
        ),
      );
      await _waitForCompletionGateIdle();
      final int transientCallbacksBefore =
          SchedulerBinding.instance.transientCallbackCount;

      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'completion-idle',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(
        provider,
        (
          ui.ImmutableBuffer buffer, {
          ui.TargetImageSizeCallback? getTargetSize,
        }) => ui.instantiateImageCodec(_minimalGif()),
      );
      final Completer<ImageInfo> delivered = Completer<ImageInfo>();
      ImageInfo? deliveredImage;
      late final ImageStreamListener listener;
      listener = ImageStreamListener((ImageInfo image, bool synchronousCall) {
        if (!delivered.isCompleted) {
          deliveredImage = image;
          delivered.complete(image);
        } else {
          image.dispose();
        }
      });
      addTearDown(() {
        completer.removeListener(listener);
        deliveredImage?.dispose();
      });

      completer.addListener(listener);
      await delivered.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);

      final Map<String, Object?> snapshot = PixaDebugInspector.snapshot()
          .toJson();
      final Map<String, Object?> displayDecoder =
          snapshot['displayDecoder']! as Map<String, Object?>;
      expect(displayDecoder['completionQueueDepth'], 0);
      expect(displayDecoder['completionFrameScheduled'], isFalse);
      expect(
        SchedulerBinding.instance.transientCallbackCount,
        lessThanOrEqualTo(transientCallbacksBefore),
      );
    },
  );

  test(
    'PixaProvider rejects decode work when queued decode budget is full',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-decode-queue-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          decodeConcurrency: 1,
          maxQueuedDecodes: 0,
        ),
      );

      final Completer<void> firstEntered = Completer<void>();
      final Completer<void> releaseFirst = Completer<void>();
      var firstDecodeCalls = 0;
      var secondDecodeCalls = 0;

      Future<ui.Codec> firstDecode(
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        firstDecodeCalls += 1;
        firstEntered.complete();
        await releaseFirst.future;
        throw StateError('stop decode after queue assertion');
      }

      Future<ui.Codec> secondDecode(
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        secondDecodeCalls += 1;
        throw StateError('second decode should be rejected before decode');
      }

      final PixaProvider first = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'decode-queue-a',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      final PixaProvider second = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom('decode-queue-b', () async {
            await firstEntered.future;
            return _minimalGif();
          }),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      final ImageStreamCompleter firstCompleter = first.loadImage(
        first,
        firstDecode,
      );
      final ImageStreamCompleter secondCompleter = second.loadImage(
        second,
        secondDecode,
      );
      final Completer<Object> firstError = Completer<Object>();
      final Completer<Object> secondError = Completer<Object>();
      final ImageStreamListener firstListener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          fail('first decode should fail after release');
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!firstError.isCompleted) {
            firstError.complete(error);
          }
        },
      );
      final ImageStreamListener secondListener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          fail('second decode should be rejected by queue budget');
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!secondError.isCompleted) {
            secondError.complete(error);
          }
        },
      );

      firstCompleter.addListener(firstListener);
      secondCompleter.addListener(secondListener);
      final Object firstStartOrFailure = await Future.any<Object>(
        <Future<Object>>[
          firstEntered.future.then<Object>((_) => 'entered'),
          firstError.future,
        ],
      ).timeout(const Duration(seconds: 5));
      expect(firstStartOrFailure, 'entered');

      final Object secondFailure = await secondError.future.timeout(
        const Duration(seconds: 5),
      );
      expect(secondFailure, isA<PixaFailure>());
      final PixaFailure failure = secondFailure as PixaFailure;
      expect(failure.stage, PixaStage.decode);
      expect(failure.safeMessage, contains('decode queue is full'));
      expect(firstDecodeCalls, 1);
      expect(secondDecodeCalls, 0);

      releaseFirst.complete();
      await firstError.future.timeout(const Duration(seconds: 5));
      firstCompleter.removeListener(firstListener);
      secondCompleter.removeListener(secondListener);
    },
  );

  test('PixaProvider can opt into runtime display decoding', () async {
    final Directory cacheRoot = await Directory.systemTemp.createTemp(
      'pixa-provider-runtime-decode-',
    );
    addTearDown(() => cacheRoot.delete(recursive: true));
    final List<PixaEvent> events = <PixaEvent>[];
    await Pixa.configure(
      PixaConfig(
        cacheRootPath: cacheRoot.path,
        observers: <PixaObserver>[PixaCallbackObserver(events.add)],
      ),
    );

    final PixaProvider provider = PixaProvider(
      request: PixaRequest(
        source: PixaSource.custom('runtime-display', () async => _minimalGif()),
        cachePolicy: const PixaCachePolicy.noStore(),
        decoderOptions: const <String, Object?>{'displayBackend': 'runtime'},
      ),
    );
    final ImageStreamCompleter completer = provider.loadImage(provider, (
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) async {
      throw StateError('runtime display backend must not call engineDecode');
    });
    final Completer<ImageInfo> imageCompleter = Completer<ImageInfo>();
    final Completer<Object> errorCompleter = Completer<Object>();
    final ImageStreamListener listener = ImageStreamListener(
      (ImageInfo image, bool synchronousCall) {
        if (!imageCompleter.isCompleted) {
          imageCompleter.complete(image);
        }
      },
      onError: (Object error, StackTrace? stackTrace) {
        if (!errorCompleter.isCompleted) {
          errorCompleter.complete(error);
        }
      },
    );

    completer.addListener(listener);
    final Object result = await Future.any<Object>(<Future<Object>>[
      imageCompleter.future,
      errorCompleter.future,
    ]).timeout(const Duration(seconds: 5));
    completer.removeListener(listener);
    expect(result, isA<ImageInfo>());
    final ImageInfo image = result as ImageInfo;
    addTearDown(image.dispose);

    expect(image.image.width, 1);
    expect(image.image.height, 1);
    final PixaEvent start = events.singleWhere(
      (PixaEvent event) => event.name == 'decode.start',
    );
    final PixaEvent complete = events.singleWhere(
      (PixaEvent event) => event.name == 'decode.complete',
    );
    expect(start.attributes['backend'], 'runtime-rgba');
    expect(start.attributes['execution'], 'runtime');
    expect(complete.attributes['backend'], 'runtime-rgba');
    expect(complete.attributes['execution'], 'runtime');

    final Map<String, Object?> snapshot = PixaDebugInspector.snapshot()
        .toJson();
    final Map<String, Object?> displayDecoder =
        snapshot['displayDecoder']! as Map<String, Object?>;
    expect(displayDecoder['hasRuntimeDisplayBackend'], isTrue);
  });

  test('runtime display cover target preserves source ratio', () async {
    final Directory cacheRoot = await Directory.systemTemp.createTemp(
      'pixa-provider-runtime-cover-',
    );
    addTearDown(() => cacheRoot.delete(recursive: true));
    await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));
    final PixaProvider provider = PixaProvider(
      request: PixaRequest(
        source: PixaSource.bytes(_wbmp2x4Bytes(), id: 'runtime-cover'),
        targetSize: const PixaTargetSize(width: 1, height: 1),
        fit: BoxFit.cover,
        cachePolicy: const PixaCachePolicy.noStore(),
        decoderOptions: const <String, Object?>{'displayBackend': 'runtime'},
      ),
    );
    final ImageStreamCompleter completer = provider.loadImage(provider, (
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) async {
      throw StateError('runtime display backend must not call engineDecode');
    });
    final Completer<ImageInfo> imageCompleter = Completer<ImageInfo>();
    final ImageStreamListener listener = ImageStreamListener((
      ImageInfo image,
      bool synchronousCall,
    ) {
      if (!imageCompleter.isCompleted) {
        imageCompleter.complete(image);
      }
    });

    completer.addListener(listener);
    final ImageInfo image = await imageCompleter.future.timeout(
      const Duration(seconds: 5),
    );
    completer.removeListener(listener);
    addTearDown(image.dispose);

    expect(image.image.width, 1);
    expect(image.image.height, 2);
  });

  test(
    'runtime display keeps intrinsic pixel limits before target downscaling',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-runtime-intrinsic-limit-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));
      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.bytes(
            _wbmp2x4Bytes(),
            id: 'runtime-intrinsic-limit',
          ),
          targetSize: const PixaTargetSize(width: 1, height: 1),
          fit: BoxFit.cover,
          cachePolicy: const PixaCachePolicy.noStore(),
          decoderOptions: const <String, Object?>{'displayBackend': 'runtime'},
          limits: const PixaRequestLimits(maxDecodedPixels: 4),
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        throw StateError('runtime display backend must not call engineDecode');
      });
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          fail('intrinsic pixel limit must fail before target downscaling');
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object error = await errorCompleter.future.timeout(
        const Duration(seconds: 5),
      );
      completer.removeListener(listener);

      expect(error, isA<PixaFailure>());
      final PixaFailure failure = error as PixaFailure;
      expect(failure.stage, PixaStage.decode);
      expect(
        failure.safeMessage,
        contains('decoded pixel count exceeds limit'),
      );
    },
  );

  test(
    'engine-backed WBMP can explicitly use runtime display decoding',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-wbmp-runtime-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final List<PixaEvent> events = <PixaEvent>[];
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          observers: <PixaObserver>[PixaCallbackObserver(events.add)],
        ),
      );

      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.bytes(_wbmpBytes(), id: 'runtime-wbmp'),
          cachePolicy: const PixaCachePolicy.noStore(),
          decoderOptions: const <String, Object?>{'displayBackend': 'runtime'},
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        throw StateError('WBMP runtime opt-in must not call engineDecode');
      });
      final Completer<ImageInfo> imageCompleter = Completer<ImageInfo>();
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          if (!imageCompleter.isCompleted) {
            imageCompleter.complete(image);
          }
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object result = await Future.any<Object>(<Future<Object>>[
        imageCompleter.future,
        errorCompleter.future,
      ]).timeout(const Duration(seconds: 5));
      completer.removeListener(listener);
      expect(result, isA<ImageInfo>());
      final ImageInfo image = result as ImageInfo;
      addTearDown(image.dispose);

      expect(image.image.width, 1);
      expect(image.image.height, 1);
      final ByteData pixels =
          await image.image.toByteData(format: ui.ImageByteFormat.rawRgba) ??
          (throw StateError('Failed to read WBMP pixels.'));
      expect(pixels.buffer.asUint8List(0, 4), <int>[255, 255, 255, 255]);
      final PixaEvent start = events.singleWhere(
        (PixaEvent event) => event.name == 'decode.start',
      );
      expect(start.attributes['backend'], 'runtime-rgba');
      expect(start.attributes['execution'], 'runtime');
    },
  );

  test(
    'runtime display decode maps RGBA budget failure to decode failure',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-runtime-decode-budget-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final List<PixaEvent> events = <PixaEvent>[];
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          observers: <PixaObserver>[PixaCallbackObserver(events.add)],
        ),
      );
      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'runtime-display-budget',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
          decoderOptions: const <String, Object?>{'displayBackend': 'runtime'},
          limits: const PixaRequestLimits(maxProcessorOutputBytes: 3),
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        throw StateError('runtime display backend must not call engineDecode');
      });
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          fail('budget failure should not produce an ImageInfo');
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object error = await errorCompleter.future.timeout(
        const Duration(seconds: 5),
      );
      completer.removeListener(listener);

      expect(error, isA<PixaFailure>());
      final PixaFailure failure = error as PixaFailure;
      expect(failure.stage, PixaStage.decode);
      expect(failure.safeMessage, contains('RGBA output bytes exceed limit'));
      final PixaEvent event = events.singleWhere(
        (PixaEvent event) => event.name == 'decode.failure',
      );
      expect(event.stage, PixaStage.decode);
      expect(event.attributes['backend'], 'runtime-rgba');
      expect(event.attributes['execution'], 'runtime');
    },
  );

  test(
    'processed runtime output automatically uses runtime display decoding',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-runtime-decode-auto-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final List<PixaEvent> events = <PixaEvent>[];
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          observers: <PixaObserver>[PixaCallbackObserver(events.add)],
        ),
      );

      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'runtime-display-auto',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
          processors: const <String>[
            'resize(width=1,height=1,mode=exact,filter=nearest)',
          ],
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        throw StateError(
          'processed runtime output should not call engineDecode',
        );
      });
      final Completer<ImageInfo> imageCompleter = Completer<ImageInfo>();
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          if (!imageCompleter.isCompleted) {
            imageCompleter.complete(image);
          }
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object result = await Future.any<Object>(<Future<Object>>[
        imageCompleter.future,
        errorCompleter.future,
      ]).timeout(const Duration(seconds: 5));
      completer.removeListener(listener);
      expect(result, isA<ImageInfo>());
      final ImageInfo image = result as ImageInfo;
      addTearDown(image.dispose);

      expect(image.image.width, 1);
      expect(image.image.height, 1);
      final PixaEvent start = events.singleWhere(
        (PixaEvent event) => event.name == 'decode.start',
      );
      expect(start.attributes['backend'], 'runtime-rgba');
      expect(start.attributes['execution'], 'runtime');
    },
  );

  test(
    'common image processors automatically use runtime display decoding',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-runtime-common-processor-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final List<PixaEvent> events = <PixaEvent>[];
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          observers: <PixaObserver>[PixaCallbackObserver(events.add)],
        ),
      );

      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'runtime-common-processor',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
          processors: const <String>['thumbnail(width=1,height=1)'],
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        throw StateError(
          'common runtime processor output should not call engineDecode',
        );
      });
      final Completer<ImageInfo> imageCompleter = Completer<ImageInfo>();
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          if (!imageCompleter.isCompleted) {
            imageCompleter.complete(image);
          }
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object result = await Future.any<Object>(<Future<Object>>[
        imageCompleter.future,
        errorCompleter.future,
      ]).timeout(const Duration(seconds: 5));
      completer.removeListener(listener);
      expect(result, isA<ImageInfo>());
      final ImageInfo image = result as ImageInfo;
      addTearDown(image.dispose);

      expect(image.image.width, 1);
      expect(image.image.height, 1);
      final PixaEvent start = events.singleWhere(
        (PixaEvent event) => event.name == 'decode.start',
      );
      expect(start.attributes['backend'], 'runtime-rgba');
      expect(start.attributes['execution'], 'runtime');
    },
  );

  test(
    'non-engine ICO MIME automatically uses runtime display decoding',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-runtime-ico-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final List<PixaEvent> events = <PixaEvent>[];
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          observers: <PixaObserver>[PixaCallbackObserver(events.add)],
        ),
      );

      final PixaProvider provider = PixaProvider(
        request: PixaRequest(
          source: PixaSource.bytes(_icoBytes(), id: 'runtime-ico'),
          cachePolicy: const PixaCachePolicy.noStore(),
          decoderOptions: const <String, Object?>{'mimeType': 'image/x-icon'},
        ),
      );
      final ImageStreamCompleter completer = provider.loadImage(provider, (
        ui.ImmutableBuffer buffer, {
        ui.TargetImageSizeCallback? getTargetSize,
      }) async {
        throw StateError('ICO should be decoded by runtime display backend');
      });
      final Completer<ImageInfo> imageCompleter = Completer<ImageInfo>();
      final Completer<Object> errorCompleter = Completer<Object>();
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo image, bool synchronousCall) {
          if (!imageCompleter.isCompleted) {
            imageCompleter.complete(image);
          }
        },
        onError: (Object error, StackTrace? stackTrace) {
          if (!errorCompleter.isCompleted) {
            errorCompleter.complete(error);
          }
        },
      );

      completer.addListener(listener);
      final Object result = await Future.any<Object>(<Future<Object>>[
        imageCompleter.future,
        errorCompleter.future,
      ]).timeout(const Duration(seconds: 5));
      completer.removeListener(listener);
      expect(result, isA<ImageInfo>());
      final ImageInfo image = result as ImageInfo;
      addTearDown(image.dispose);

      expect(image.image.width, 1);
      expect(image.image.height, 1);
      final PixaEvent start = events.singleWhere(
        (PixaEvent event) => event.name == 'decode.start',
      );
      expect(start.attributes['backend'], 'runtime-rgba');
      expect(start.attributes['execution'], 'runtime');
    },
  );

  test(
    'runtime-only bytes automatically use runtime display decoding',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-provider-runtime-only-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final List<PixaEvent> events = <PixaEvent>[];
      await Pixa.configure(
        PixaConfig(
          cacheRootPath: cacheRoot.path,
          observers: <PixaObserver>[PixaCallbackObserver(events.add)],
        ),
      );

      final Map<String, (Uint8List, List<int>, int, int)> fixtures =
          <String, (Uint8List, List<int>, int, int)>{
            'tiff': (_tiffBytes(), <int>[255, 0, 0, 255], 1, 1),
            'pnm': (_pnmBytes(), <int>[255, 0, 0, 255], 1, 1),
            'qoi': (_qoiBytes(), <int>[255, 0, 0, 255], 1, 1),
            'tga': (_tgaBytes(), <int>[255, 0, 0, 255], 1, 1),
            'dds': (_ddsBytes(), <int>[255, 0, 0, 255], 4, 4),
            'hdr': (_hdrBytes(), <int>[254, 0, 0, 255], 1, 1),
            'farbfeld': (_farbfeldBytes(), <int>[255, 0, 0, 255], 1, 1),
            'pcx': (_pcxBytes(), <int>[255, 0, 0, 255], 1, 1),
            'sgi': (_sgiBytes(), <int>[255, 0, 0, 255], 1, 1),
            'xbm': (_xbmBytes(), <int>[0, 0, 0, 255], 1, 1),
            'xpm': (_xpmBytes(), <int>[255, 0, 0, 255], 1, 1),
          };
      for (final MapEntry<String, (Uint8List, List<int>, int, int)> fixture
          in fixtures.entries) {
        final (
          Uint8List bytes,
          List<int> expectedPixel,
          int width,
          int height,
        ) = fixture.value;
        expect(
          pixaIsRuntimeOnlyDisplayMime(pixaSniffImageMimeType(bytes)),
          isTrue,
          reason: '${fixture.key} bytes should select runtime-rgba by sniffing',
        );
        events.clear();
        final PixaProvider provider = PixaProvider(
          request: PixaRequest(
            source: PixaSource.bytes(bytes, id: 'runtime-${fixture.key}'),
            cachePolicy: const PixaCachePolicy.noStore(),
          ),
        );
        final ImageStreamCompleter completer = provider.loadImage(provider, (
          ui.ImmutableBuffer buffer, {
          ui.TargetImageSizeCallback? getTargetSize,
        }) async {
          throw StateError(
            '${fixture.key} should be decoded by runtime display backend',
          );
        });
        final Completer<ImageInfo> imageCompleter = Completer<ImageInfo>();
        final Completer<Object> errorCompleter = Completer<Object>();
        final ImageStreamListener listener = ImageStreamListener(
          (ImageInfo image, bool synchronousCall) {
            if (!imageCompleter.isCompleted) {
              imageCompleter.complete(image);
            }
          },
          onError: (Object error, StackTrace? stackTrace) {
            if (!errorCompleter.isCompleted) {
              errorCompleter.complete(error);
            }
          },
        );

        completer.addListener(listener);
        final Object result = await Future.any<Object>(<Future<Object>>[
          imageCompleter.future,
          errorCompleter.future,
        ]).timeout(const Duration(seconds: 5));
        completer.removeListener(listener);
        expect(result, isA<ImageInfo>(), reason: fixture.key);
        final ImageInfo image = result as ImageInfo;
        addTearDown(image.dispose);

        expect(image.image.width, width, reason: fixture.key);
        expect(image.image.height, height, reason: fixture.key);
        final ByteData pixels =
            await image.image.toByteData(format: ui.ImageByteFormat.rawRgba) ??
            (throw StateError('Failed to read ${fixture.key} pixels.'));
        expect(
          pixels.buffer.asUint8List(0, 4),
          expectedPixel,
          reason: fixture.key,
        );
        final PixaEvent start = events.singleWhere(
          (PixaEvent event) => event.name == 'decode.start',
        );
        expect(
          start.attributes['backend'],
          'runtime-rgba',
          reason: fixture.key,
        );
        expect(start.attributes['execution'], 'runtime', reason: fixture.key);
      }
    },
  );

  testWidgets('PixaProvider key reuses Flutter decoded ImageCache', (
    WidgetTester tester,
  ) async {
    final ImageCache imageCache = PaintingBinding.instance.imageCache;
    imageCache.clear();
    imageCache.clearLiveImages();
    addTearDown(() {
      imageCache.clear();
      imageCache.clearLiveImages();
    });

    int loaderCalls = 0;
    final ui.Image image =
        await tester.runAsync(() => createTestImage(width: 1, height: 1)) ??
        (throw StateError('Failed to create test image.'));
    addTearDown(image.dispose);
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('decoded-cache-hit', () async {
        loaderCalls += 1;
        return _minimalGif();
      }),
      cachePolicy: const PixaCachePolicy.noStore(),
    );
    final PixaProvider first = PixaProvider(request: request);
    final PixaProvider second = PixaProvider(request: request);

    final ImageStreamCompleter firstCompleter = imageCache.putIfAbsent(
      first,
      () {
        loaderCalls += 1;
        return OneFrameImageStreamCompleter(
          Future<ImageInfo>.value(ImageInfo(image: image.clone())),
        );
      },
    )!;
    final ImageStreamCompleter secondCompleter = imageCache.putIfAbsent(
      second,
      () {
        loaderCalls += 1;
        throw StateError(
          'Flutter ImageCache should reuse the PixaProvider key',
        );
      },
    )!;

    expect(firstCompleter, same(secondCompleter));
    expect(loaderCalls, 1);
    expect(imageCache.containsKey(first), isTrue);
  });

  testWidgets(
    'decoded prewarm reuses the visible provider ImageCache completer',
    (WidgetTester tester) async {
      final ImageCache imageCache = PaintingBinding.instance.imageCache;
      imageCache.clear();
      imageCache.clearLiveImages();
      addTearDown(() {
        imageCache.clear();
        imageCache.clearLiveImages();
      });

      final PixaRequest request = PixaRequest(
        source: PixaSource.network(
          Uri.parse('https://images.example.test/decoded-prewarm-identity'),
        ),
      );
      final ui.Image image =
          await tester.runAsync(() => createTestImage(width: 1, height: 1)) ??
          (throw StateError('Failed to create test image.'));
      addTearDown(image.dispose);
      final PixaProvider prewarm = PixaProvider(
        request: pixaDecodedPrewarmRequest(request),
      );
      final PixaProvider visible = PixaProvider(request: request);
      final ImageStreamCompleter prewarmCompleter = imageCache.putIfAbsent(
        prewarm,
        () => OneFrameImageStreamCompleter(
          Future<ImageInfo>.value(ImageInfo(image: image.clone())),
        ),
      )!;
      final ImageStreamCompleter visibleCompleter = imageCache.putIfAbsent(
        visible,
        () => throw StateError(
          'decoded prewarm should reuse the visible ImageCache key',
        ),
      )!;

      expect(visibleCompleter, same(prewarmCompleter));
      expect(prewarm, equals(visible));
    },
  );

  test('PixaProvider key isolates request execution policies', () {
    final PixaRequest base = PixaRequest(
      source: PixaSource.custom(
        'decoded-policy-isolation',
        () async => _minimalGif(),
      ),
    );
    final PixaProvider baseProvider = PixaProvider(request: base);
    final Map<String, PixaRequest> variants = <String, PixaRequest>{
      'cache mode': base.copyWith(
        cachePolicy: const PixaCachePolicy(mode: PixaCacheMode.cacheOnly),
      ),
      'max age': base.copyWith(
        cachePolicy: const PixaCachePolicy(maxAge: Duration(milliseconds: 1)),
      ),
      'request limit': base.copyWith(
        limits: const PixaRequestLimits(maxDecodedPixels: 1),
      ),
      'encoded byte limit': base.copyWith(
        limits: const PixaRequestLimits(maxEncodedBytes: 1),
      ),
      'animation frame limit': base.copyWith(
        limits: const PixaRequestLimits(maxAnimationFrames: 1),
      ),
      'animation duration limit': base.copyWith(
        limits: const PixaRequestLimits(
          maxAnimationDuration: Duration(milliseconds: 1),
        ),
      ),
      'processor output limit': base.copyWith(
        limits: const PixaRequestLimits(maxProcessorOutputBytes: 1),
      ),
      'redirect count limit': base.copyWith(
        limits: const PixaRequestLimits(maxRedirects: 1),
      ),
      'timeout': base.copyWith(
        limits: const PixaRequestLimits(timeout: Duration(milliseconds: 1)),
      ),
      'connect timeout': base.copyWith(
        limits: const PixaRequestLimits(
          connectTimeout: Duration(milliseconds: 1),
        ),
      ),
      'idle timeout': base.copyWith(
        limits: const PixaRequestLimits(idleTimeout: Duration(milliseconds: 1)),
      ),
      'retry': base.copyWith(
        retryPolicy: const PixaRetryPolicy(
          mode: PixaRetryMode.fixed,
          maxAttempts: 2,
        ),
      ),
      'retry delay': base.copyWith(
        retryPolicy: const PixaRetryPolicy(delay: Duration(milliseconds: 1)),
      ),
      'retry jitter': base.copyWith(
        retryPolicy: const PixaRetryPolicy(jitter: Duration(milliseconds: 1)),
      ),
    };

    for (final MapEntry<String, PixaRequest> entry in variants.entries) {
      expect(entry.value.cacheKey, base.cacheKey, reason: entry.key);
      expect(
        PixaProvider(request: entry.value),
        isNot(equals(baseProvider)),
        reason: entry.key,
      );
    }

    final Map<String, PixaRequest> cacheKeyVariants = <String, PixaRequest>{
      'private disk cache': base.copyWith(
        cachePolicy: const PixaCachePolicy(privateDiskCache: true),
      ),
      'cross-host redirect': base.copyWith(
        redirectPolicy: const PixaRedirectPolicy(
          allowCrossHostRedirects: false,
        ),
      ),
      'HTTPS downgrade': base.copyWith(
        redirectPolicy: const PixaRedirectPolicy(allowHttpsToHttp: true),
      ),
    };
    for (final MapEntry<String, PixaRequest> entry
        in cacheKeyVariants.entries) {
      expect(entry.value.cacheKey, isNot(base.cacheKey), reason: entry.key);
      expect(
        PixaProvider(request: entry.value),
        isNot(equals(baseProvider)),
        reason: entry.key,
      );
    }

    final PixaProvider equalProvider = PixaProvider(
      request: base.copyWith(
        cachePolicy: const PixaCachePolicy(),
        limits: const PixaRequestLimits(),
        redirectPolicy: const PixaRedirectPolicy(),
        retryPolicy: const PixaRetryPolicy.none(),
      ),
    );
    expect(equalProvider, baseProvider);
    expect(equalProvider.hashCode, baseProvider.hashCode);
    expect(
      PixaProvider(request: base.copyWith(priority: PixaPriority.immediate)),
      baseProvider,
      reason: 'priority promotion must preserve the decoded cache identity',
    );
  });

  testWidgets(
    'refresh and network-only providers bypass old Flutter decoded cache entries',
    (WidgetTester tester) async {
      final ImageCache imageCache = PaintingBinding.instance.imageCache;
      imageCache.clear();
      imageCache.clearLiveImages();
      addTearDown(() {
        imageCache.clear();
        imageCache.clearLiveImages();
      });

      final ui.Image image =
          await tester.runAsync(() => createTestImage(width: 1, height: 1)) ??
          (throw StateError('Failed to create test image.'));
      addTearDown(image.dispose);
      final PixaSource source = PixaSource.custom(
        'decoded-cache-bypass',
        () async => _minimalGif(),
      );
      var loaderCalls = 0;

      ImageStreamCompleter load() {
        loaderCalls += 1;
        return OneFrameImageStreamCompleter(
          Future<ImageInfo>.value(ImageInfo(image: image.clone())),
        );
      }

      final PixaProvider cached = PixaProvider(
        request: PixaRequest(source: source),
      );
      final ImageStreamCompleter cachedCompleter = imageCache.putIfAbsent(
        cached,
        load,
      )!;
      expect(
        imageCache.putIfAbsent(PixaProvider(request: cached.request), load),
        same(cachedCompleter),
      );

      for (final PixaCacheMode mode in <PixaCacheMode>[
        PixaCacheMode.refresh,
        PixaCacheMode.networkOnly,
      ]) {
        final PixaRequest request = PixaRequest(
          source: source,
          cachePolicy: PixaCachePolicy(mode: mode),
        );
        final ImageStreamCompleter first = imageCache.putIfAbsent(
          PixaProvider(request: request),
          load,
        )!;
        final ImageStreamCompleter second = imageCache.putIfAbsent(
          PixaProvider(request: request),
          load,
        )!;

        expect(first, isNot(same(cachedCompleter)), reason: mode.name);
        expect(second, isNot(same(first)), reason: mode.name);
      }

      expect(loaderCalls, 5);
    },
  );

  test('PixaProvider.network preserves request defaults', () {
    final PixaProvider provider = PixaProvider.network(
      'https://images.example.test/a.jpg',
    );
    final PixaRequest request = provider.request;

    expect(request.source, isA<PixaNetworkSource>());
    expect(
      (request.source as PixaNetworkSource).uri.toString(),
      'https://images.example.test/a.jpg',
    );
    expect(request.headers, isEmpty);
    expect(request.targetSize, const PixaTargetSize());
    expect(request.scale, 1.0);
    expect(request.fit, isNull);
    expect(request.cachePolicy, const PixaCachePolicy());
    expect(request.priority, PixaPriority.normal);
    expect(request.retryPolicy, const PixaRetryPolicy.none());
    expect(request.redirectPolicy, const PixaRedirectPolicy());
    expect(request.limits, const PixaRequestLimits());
    expect(provider.generation, 0);
    expect(provider.onProgress, isNull);
  });

  test('PixaProvider.videoFrame builds a runtime video-frame request', () {
    final PixaProvider provider = PixaProvider.videoFrame(
      'https://media.example.test/private/movie.mp4?token=secret',
      timestamp: const Duration(milliseconds: 1500),
      frameSelection: PixaVideoFrameSelection.exact,
      backend: 'platform',
      targetWidth: 320,
      targetHeight: 180,
      scale: 2,
      cachePolicy: const PixaCachePolicy(privateDiskCache: true),
      priority: PixaPriority.high,
      retryPolicy: const PixaRetryPolicy.exponential(maxAttempts: 2),
    );
    final PixaRequest request = provider.request;

    expect(request.source, isA<PixaVideoFrameSource>());
    final PixaVideoFrameSource source = request.source as PixaVideoFrameSource;
    expect(source.locator, contains('movie.mp4'));
    expect(source.options.timestamp, const Duration(milliseconds: 1500));
    expect(source.options.frameSelection, PixaVideoFrameSelection.exact);
    expect(source.options.normalizedBackend, 'platform');
    expect(request.targetSize, const PixaTargetSize(width: 320, height: 180));
    expect(request.scale, 2);
    expect(request.cachePolicy, const PixaCachePolicy(privateDiskCache: true));
    expect(request.priority, PixaPriority.high);
    expect(
      request.retryPolicy,
      const PixaRetryPolicy.exponential(maxAttempts: 2),
    );
    expect(
      request.pluginExecutionPolicy,
      const PixaPluginExecutionPolicy.runtimeOnly(),
    );
    expect(request.source.safeLabel, 'video-frame:movie.mp4@1500000us');
    expect(request.cacheKey.debugLabel, isNot(contains('secret')));
  });

  test('PixaRequest memoizes hot-path cache keys', () {
    final PixaRequest request = PixaRequest.network(
      'https://images.example.test/a.jpg?token=secret',
      targetSize: const PixaTargetSize(width: 240, height: 160),
      cachePolicy: const PixaCachePolicy.public(maxAge: Duration(days: 7)),
    );

    expect(identical(request.cacheKey, request.cacheKey), isTrue);
    expect(identical(request.encodedCacheKey, request.encodedCacheKey), isTrue);
  });

  test('PixaImage.network preserves widget and request defaults', () {
    final PixaImage image = PixaImage.network(
      'https://images.example.test/defaults.jpg',
    );

    expect(image.width, isNull);
    expect(image.height, isNull);
    expect(image.fit, isNull);
    expect(image.alignment, Alignment.center);
    expect(image.semanticLabel, isNull);
    expect(image.gaplessPlayback, isFalse);
    expect(image.filterQuality, ui.FilterQuality.medium);
    expect(image.transitionDuration, Duration.zero);
    expect(image.circle, isFalse);
    expect(image.borderRadius, isNull);
    expect(image.tapToRetry, isTrue);
    expect(image.request.source, isA<PixaNetworkSource>());
    expect(image.request.targetSize, const PixaTargetSize());
    expect(image.request.cachePolicy, const PixaCachePolicy());
    expect(image.request.priority, PixaPriority.normal);
    expect(image.request.retryPolicy, const PixaRetryPolicy.none());
    expect(image.request.redirectPolicy, const PixaRedirectPolicy());
  });

  test('PixaImage.videoFrame preserves widget and request options', () {
    final PixaImage image = PixaImage.videoFrame(
      'file:///videos/movie.mp4',
      timestamp: const Duration(seconds: 2),
      frameSelection: PixaVideoFrameSelection.nearest,
      backend: 'platform',
      width: 160,
      height: 90,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      filterQuality: ui.FilterQuality.none,
      cachePolicy: const PixaCachePolicy(privateDiskCache: true),
      priority: PixaPriority.high,
    );

    expect(image.width, 160);
    expect(image.height, 90);
    expect(image.fit, BoxFit.cover);
    expect(image.gaplessPlayback, isTrue);
    expect(image.filterQuality, ui.FilterQuality.none);
    expect(image.request.source, isA<PixaVideoFrameSource>());
    final PixaVideoFrameSource source =
        image.request.source as PixaVideoFrameSource;
    expect(source.options.timestamp, const Duration(seconds: 2));
    expect(source.options.frameSelection, PixaVideoFrameSelection.nearest);
    expect(source.options.normalizedBackend, 'platform');
    expect(
      image.request.targetSize,
      const PixaTargetSize(width: 160, height: 90),
    );
    expect(image.request.fit, BoxFit.cover);
    expect(
      image.request.cachePolicy,
      const PixaCachePolicy(privateDiskCache: true),
    );
    expect(image.request.priority, PixaPriority.high);
    expect(
      image.request.pluginExecutionPolicy,
      const PixaPluginExecutionPolicy.runtimeOnly(),
    );
  });

  test('PixaImage network factory attaches low-res request', () {
    final PixaRequest lowRes = PixaRequest(
      source: PixaSource.custom('low-res', () async => _minimalGif()),
      cachePolicy: const PixaCachePolicy.noStore(),
      priority: PixaPriority.high,
    );
    final PixaImage image = PixaImage.network(
      'https://images.example.test/full.jpg',
      lowRes: lowRes,
    );

    expect(image.request.lowRes, same(lowRes));
  });

  test('PixaImage file factory enables EXIF thumbnail-first by default', () {
    final PixaImage image = PixaImage.file(
      '/photos/private/full.jpg',
      width: 120,
      height: 90,
    );

    final PixaRequest? lowRes = image.request.lowRes;
    expect(lowRes, isNotNull);
    expect(lowRes!.source.safeLabel, 'exif-thumbnail:full.jpg');
    expect(lowRes.targetSize, const PixaTargetSize(width: 120, height: 90));
    expect(lowRes.encodedCacheKey, isNot(image.request.encodedCacheKey));
  });

  test('PixaImage file factory allows EXIF thumbnail-first opt-out', () {
    final PixaImage image = PixaImage.file(
      '/photos/private/full.jpg',
      exifThumbnailFirst: false,
    );

    expect(image.request.lowRes, isNull);
  });

  test('PixaImage file factory preserves explicit low-res request', () {
    final PixaRequest explicit = PixaRequest(
      source: PixaSource.custom('explicit-low', () async => _minimalGif()),
      cachePolicy: const PixaCachePolicy.noStore(),
    );
    final PixaImage image = PixaImage.file(
      '/photos/private/full.jpg',
      lowRes: explicit,
    );

    expect(image.request.lowRes, same(explicit));
  });
}

Duration _testFrameTimestamp = Duration.zero;

void _pumpFlutterFrame() {
  final SchedulerBinding binding = SchedulerBinding.instance;
  _testFrameTimestamp += const Duration(milliseconds: 1);
  binding.handleBeginFrame(_testFrameTimestamp);
  binding.handleDrawFrame();
}

Future<void> _waitForCompletionGateIdle() async {
  for (var attempt = 0; attempt < 12; attempt += 1) {
    final Map<String, Object?> snapshot = PixaDebugInspector.snapshot()
        .toJson();
    final Map<String, Object?> displayDecoder =
        snapshot['displayDecoder']! as Map<String, Object?>;
    if (displayDecoder['completionQueueDepth'] == 0 &&
        displayDecoder['completionFrameScheduled'] == false &&
        displayDecoder['completionsReleasedThisFrame'] == 0) {
      return;
    }
    if (displayDecoder['completionQueueDepth'] == 0 &&
        displayDecoder['completionFrameScheduled'] == false) {
      _pumpFlutterFrame();
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  final Map<String, Object?> snapshot = PixaDebugInspector.snapshot().toJson();
  throw StateError('Pixa completion gate did not become idle: $snapshot');
}

Future<void> _waitForQueueDepth(int expectedDepth) async {
  for (var attempt = 0; attempt < 100; attempt += 1) {
    if (Pixa.pipeline.schedulerStats().queueDepth >= expectedDepth) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw StateError(
    'Pixa scheduler did not reach queue depth $expectedDepth: '
    '${Pixa.pipeline.schedulerStats().queueDepth}',
  );
}

Future<void> _drainPipelineHandle(PixaPipelineHandle handle) async {
  try {
    final PixaPipelineLoad load = await handle.future;
    load.dispose();
  } on PixaFailure {
    // Cancellation is expected during cleanup.
  }
}

Future<ui.TargetImageSize> _captureEngineTarget({
  required String id,
  required PixaTargetSize target,
  required BoxFit? fit,
  required int intrinsicWidth,
  required int intrinsicHeight,
}) async {
  final PixaProvider provider = PixaProvider(
    request: PixaRequest(
      source: PixaSource.custom('fit-target-$id', () async => _minimalGif()),
      targetSize: target,
      fit: fit,
      cachePolicy: const PixaCachePolicy.noStore(),
    ),
  );
  ui.TargetImageSize? captured;
  final ImageStreamCompleter completer = provider.loadImage(provider, (
    ui.ImmutableBuffer buffer, {
    ui.TargetImageSizeCallback? getTargetSize,
  }) async {
    captured = getTargetSize!(intrinsicWidth, intrinsicHeight);
    throw StateError('captured codec target');
  });
  final Completer<Object> errorCompleter = Completer<Object>();
  final ImageStreamListener listener = ImageStreamListener(
    (ImageInfo image, bool synchronousCall) {
      fail('target capture should not produce an image');
    },
    onError: (Object error, StackTrace? stackTrace) {
      if (!errorCompleter.isCompleted) {
        errorCompleter.complete(error);
      }
    },
  );
  completer.addListener(listener);
  final Object error = await errorCompleter.future.timeout(
    const Duration(seconds: 5),
  );
  completer.removeListener(listener);
  expect(error, isA<StateError>());
  return captured ?? (throw StateError('engine did not request a target size'));
}

Uint8List _minimalGif() {
  return Uint8List.fromList(<int>[
    0x47,
    0x49,
    0x46,
    0x38,
    0x39,
    0x61,
    0x01,
    0x00,
    0x01,
    0x00,
    0x80,
    0x00,
    0x00,
    0x00,
    0x00,
    0x00,
    0xff,
    0xff,
    0xff,
    0x2c,
    0x00,
    0x00,
    0x00,
    0x00,
    0x01,
    0x00,
    0x01,
    0x00,
    0x00,
    0x02,
    0x02,
    0x4c,
    0x01,
    0x00,
    0x3b,
  ]);
}

Uint8List _icoBytes() {
  return base64Decode(
    'AAABAAEAAQEAAAEAIAAwAAAAFgAAACgAAAABAAAAAgAAAAEAIAAAAAAABAAAAAAA'
    'AAAAAAAAAAAAAAAAAAAAAP//AAAAAA==',
  );
}

Uint8List _tiffBytes() {
  const int entryCount = 10;
  final int ifdEnd = 8 + 2 + entryCount * 12 + 4;
  final int bitsPerSampleOffset = ifdEnd;
  final int pixelOffset = bitsPerSampleOffset + 8;
  final BytesBuilder bytes = BytesBuilder();
  bytes.add('II'.codeUnits);
  bytes.add(_le16(42));
  bytes.add(_le32(8));
  bytes.add(_le16(entryCount));
  bytes.add(_tiffEntry(256, 4, 1, 1));
  bytes.add(_tiffEntry(257, 4, 1, 1));
  bytes.add(_tiffEntry(258, 3, 4, bitsPerSampleOffset));
  bytes.add(_tiffEntry(259, 3, 1, 1));
  bytes.add(_tiffEntry(262, 3, 1, 2));
  bytes.add(_tiffEntry(273, 4, 1, pixelOffset));
  bytes.add(_tiffEntry(277, 3, 1, 4));
  bytes.add(_tiffEntry(278, 4, 1, 1));
  bytes.add(_tiffEntry(279, 4, 1, 4));
  bytes.add(_tiffEntry(338, 3, 1, 2));
  bytes.add(_le32(0));
  bytes.add(<int>[8, 0, 8, 0, 8, 0, 8, 0]);
  bytes.add(<int>[255, 0, 0, 255]);
  return bytes.toBytes();
}

List<int> _tiffEntry(int tag, int type, int count, int value) {
  return <int>[..._le16(tag), ..._le16(type), ..._le32(count), ..._le32(value)];
}

Uint8List _pnmBytes() {
  final BytesBuilder bytes = BytesBuilder();
  bytes.add('P6\n1 1\n255\n'.codeUnits);
  bytes.add(<int>[255, 0, 0]);
  return bytes.toBytes();
}

Uint8List _qoiBytes() {
  final BytesBuilder bytes = BytesBuilder();
  bytes.add('qoif'.codeUnits);
  bytes.add(_be32(1));
  bytes.add(_be32(1));
  bytes.add(<int>[4, 0, 0xff, 255, 0, 0, 255]);
  bytes.add(<int>[0, 0, 0, 0, 0, 0, 0, 1]);
  return bytes.toBytes();
}

Uint8List _tgaBytes() {
  final BytesBuilder bytes = BytesBuilder();
  bytes.add(<int>[0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
  bytes.add(_le16(1));
  bytes.add(_le16(1));
  bytes.add(<int>[24, 0x20, 0, 0, 255]);
  return bytes.toBytes();
}

Uint8List _ddsBytes() {
  final BytesBuilder bytes = BytesBuilder();
  bytes.add('DDS '.codeUnits);
  bytes.add(_le32(124));
  bytes.add(_le32(0x00021007));
  bytes.add(_le32(4));
  bytes.add(_le32(4));
  bytes.add(_le32(8));
  bytes.add(_le32(0));
  bytes.add(_le32(0));
  bytes.add(Uint8List(44));
  bytes.add(_le32(32));
  bytes.add(_le32(4));
  bytes.add('DXT1'.codeUnits);
  bytes.add(Uint8List(20));
  bytes.add(_le32(0x1000));
  bytes.add(Uint8List(16));
  bytes.add(<int>[0x00, 0xf8, 0x00, 0x00, 0, 0, 0, 0]);
  return bytes.toBytes();
}

Uint8List _hdrBytes() {
  final BytesBuilder bytes = BytesBuilder();
  bytes.add('#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 1 +X 1\n'.codeUnits);
  bytes.add(<int>[255, 0, 0, 128]);
  return bytes.toBytes();
}

Uint8List _farbfeldBytes() {
  final BytesBuilder bytes = BytesBuilder();
  bytes.add('farbfeld'.codeUnits);
  bytes.add(_be32(1));
  bytes.add(_be32(1));
  bytes.add(<int>[0xff, 0xff, 0, 0, 0, 0, 0xff, 0xff]);
  return bytes.toBytes();
}

Uint8List _wbmpBytes() {
  return Uint8List.fromList(<int>[0, 0, 1, 1, 0x80]);
}

Uint8List _wbmp2x4Bytes() {
  return Uint8List.fromList(<int>[0, 0, 2, 4, 0x00, 0x40, 0x80, 0xc0]);
}

Uint8List _xbmBytes() {
  return Uint8List.fromList(
    '#define test_width 1\n'
            '#define test_height 1\n'
            'static unsigned char test_bits[] = { 0x01 };\n'
        .codeUnits,
  );
}

Uint8List _xpmBytes() {
  return Uint8List.fromList(
    '/* XPM */\n'
            'static char *xpm[] = {\n'
            '"1 1 1 1",\n'
            '"a c #ff0000",\n'
            '"a"\n'
            '};\n'
        .codeUnits,
  );
}

Uint8List _pcxBytes() {
  final Uint8List bytes = Uint8List(132);
  bytes[0] = 0x0a;
  bytes[1] = 5;
  bytes[2] = 1;
  bytes[3] = 8;
  bytes.setRange(8, 10, _le16(0));
  bytes.setRange(10, 12, _le16(0));
  bytes.setRange(12, 14, _le16(72));
  bytes.setRange(14, 16, _le16(72));
  bytes[65] = 3;
  bytes.setRange(66, 68, _le16(1));
  bytes.setRange(68, 70, _le16(1));
  bytes.setRange(128, 132, <int>[0xc1, 0xff, 0, 0]);
  return bytes;
}

Uint8List _sgiBytes() {
  final Uint8List bytes = Uint8List(515);
  bytes.setRange(0, 2, _be16(0x01da));
  bytes[2] = 0;
  bytes[3] = 1;
  bytes.setRange(4, 6, _be16(3));
  bytes.setRange(6, 8, _be16(1));
  bytes.setRange(8, 10, _be16(1));
  bytes.setRange(10, 12, _be16(3));
  bytes.setRange(16, 20, _be32(255));
  bytes.setRange(512, 515, <int>[255, 0, 0]);
  return bytes;
}

List<int> _le16(int value) => <int>[value & 0xff, (value >> 8) & 0xff];

List<int> _le32(int value) {
  final int unsigned = value.toUnsigned(32);
  return <int>[
    unsigned & 0xff,
    (unsigned >> 8) & 0xff,
    (unsigned >> 16) & 0xff,
    (unsigned >> 24) & 0xff,
  ];
}

List<int> _be16(int value) => <int>[(value >> 8) & 0xff, value & 0xff];

List<int> _be32(int value) {
  final int unsigned = value.toUnsigned(32);
  return <int>[
    (unsigned >> 24) & 0xff,
    (unsigned >> 16) & 0xff,
    (unsigned >> 8) & 0xff,
    unsigned & 0xff,
  ];
}

final class _UnknownTranscodePlugin implements PixaPlugin {
  const _UnknownTranscodePlugin();

  @override
  String get id => 'unknown-transcode';

  @override
  PixaVersionConstraint get compatiblePixaVersions => _compatiblePixa1;

  @override
  void register(PixaRegistry registry) {
    registry.registerDecoder(const _UnknownTranscodeDecoderDescriptor());
  }
}

final class _UnknownTranscodeDecoderDescriptor
    implements PixaDartDecoderDescriptor {
  const _UnknownTranscodeDecoderDescriptor();

  @override
  String get id => 'unknown-transcode-decoder';

  @override
  PixaPluginExecutionKind get executionKind => PixaPluginExecutionKind.dart;

  @override
  Set<String> get mimeTypes => const <String>{'image/pixa-unknown-transcode'};

  @override
  Set<String> get formatIds => const <String>{};

  @override
  List<PixaDecoderSignature> get signatures => const <PixaDecoderSignature>[];

  @override
  PixaDecoderCapabilities get capabilities =>
      const PixaDecoderCapabilities.dartBytes();

  @override
  int get priority => 1;

  @override
  PixaDecoder get decoder => const _UnknownTranscodeDecoder();
}

final class _UnknownTranscodeDecoder implements PixaDecoder {
  const _UnknownTranscodeDecoder();

  @override
  PixaBytePayload decode(PixaBytePayload input, PixaExecutionContext context) {
    return PixaBytePayload(
      bytes: Uint8List.fromList('not an image'.codeUnits),
      mimeType: 'image/pixa-unknown-output',
    );
  }
}

final class _GifTranscodePlugin implements PixaPlugin {
  const _GifTranscodePlugin();

  @override
  String get id => 'gif-transcode';

  @override
  PixaVersionConstraint get compatiblePixaVersions => _compatiblePixa1;

  @override
  void register(PixaRegistry registry) {
    registry.registerDecoder(const _GifTranscodeDecoderDescriptor());
  }
}

final class _GifTranscodeDecoderDescriptor
    implements PixaDartDecoderDescriptor {
  const _GifTranscodeDecoderDescriptor();

  @override
  String get id => 'gif-transcode-decoder';

  @override
  PixaPluginExecutionKind get executionKind => PixaPluginExecutionKind.dart;

  @override
  Set<String> get mimeTypes => const <String>{'image/pixa-gif-transcode'};

  @override
  Set<String> get formatIds => const <String>{};

  @override
  List<PixaDecoderSignature> get signatures => const <PixaDecoderSignature>[];

  @override
  PixaDecoderCapabilities get capabilities =>
      const PixaDecoderCapabilities.dartBytes();

  @override
  int get priority => 1;

  @override
  PixaDecoder get decoder => const _GifTranscodeDecoder();
}

final class _GifTranscodeDecoder implements PixaDecoder {
  const _GifTranscodeDecoder();

  @override
  PixaBytePayload decode(PixaBytePayload input, PixaExecutionContext context) {
    return PixaBytePayload(bytes: _minimalGif(), mimeType: 'image/gif');
  }
}

final class _InvalidGifTranscodePlugin implements PixaPlugin {
  const _InvalidGifTranscodePlugin();

  @override
  String get id => 'invalid-gif-transcode';

  @override
  PixaVersionConstraint get compatiblePixaVersions => _compatiblePixa1;

  @override
  void register(PixaRegistry registry) {
    registry.registerDecoder(const _InvalidGifTranscodeDecoderDescriptor());
  }
}

final class _InvalidGifTranscodeDecoderDescriptor
    implements PixaDartDecoderDescriptor {
  const _InvalidGifTranscodeDecoderDescriptor();

  @override
  String get id => 'invalid-gif-transcode-decoder';

  @override
  PixaPluginExecutionKind get executionKind => PixaPluginExecutionKind.dart;

  @override
  Set<String> get mimeTypes => const <String>{
    'image/pixa-invalid-gif-transcode',
  };

  @override
  Set<String> get formatIds => const <String>{};

  @override
  List<PixaDecoderSignature> get signatures => const <PixaDecoderSignature>[];

  @override
  PixaDecoderCapabilities get capabilities =>
      const PixaDecoderCapabilities.dartBytes();

  @override
  int get priority => 1;

  @override
  PixaDecoder get decoder => const _InvalidGifTranscodeDecoder();
}

final class _InvalidGifTranscodeDecoder implements PixaDecoder {
  const _InvalidGifTranscodeDecoder();

  @override
  PixaBytePayload decode(PixaBytePayload input, PixaExecutionContext context) {
    return PixaBytePayload(
      bytes: Uint8List.fromList('not a gif'.codeUnits),
      mimeType: 'image/gif',
    );
  }
}

final class _TrackingCodec implements ui.Codec {
  bool isDisposed = false;

  @override
  int get frameCount => 1;

  @override
  int get repetitionCount => 0;

  @override
  Future<ui.FrameInfo> getNextFrame() {
    return Future<ui.FrameInfo>.error(
      StateError('Cancelled completion must not request a frame.'),
    );
  }

  @override
  void dispose() {
    isDisposed = true;
  }
}

final class _TestImageStreamCompleter extends ImageStreamCompleter {}
