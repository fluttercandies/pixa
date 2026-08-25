import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixa/pixa.dart';
import 'package:pixa/pixa_debug.dart';
import 'package:pixa/pixa_plugins.dart';
import 'package:pixa/src/image_format_catalog.dart';
import 'package:pixa/src/request_load_policy.dart';
import 'package:pixa/src/runtime/runtime_loader.dart';
import 'package:pixa/src/runtime/runtime_memory_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('predictive scroll prefetch planning benchmark', () async {
    final int iterations = _envInt('PIXA_BENCH_PREFETCH_ITERS', 160);
    final int visibleCount = _envInt('PIXA_BENCH_PREFETCH_VISIBLE', 1000);
    final int itemCount = _envInt('PIXA_BENCH_PREFETCH_ITEMS', 20_000);
    var scheduled = 0;
    final PixaPredictivePrefetcher prefetcher = PixaPredictivePrefetcher(
      requestBuilder: (int index) => PixaRequest.network(
        'https://images.example.test/gallery/$index.jpg',
        targetSize: const PixaTargetSize(width: 160, height: 160),
      ),
      target: PixaPrefetchTarget.diskOnly,
      forwardItemCount: 256,
      backwardItemCount: 64,
      maxConcurrent: 16,
      recentCapacity: 4096,
      runPrefetch: (PixaRequest request, {required PixaPrefetchTarget target}) {
        scheduled += 1;
        return Future<void>.value();
      },
    );

    final Stopwatch stopwatch = Stopwatch()..start();
    for (var iteration = 0; iteration < iterations; iteration++) {
      final int firstVisible = iteration * 37;
      final int lastVisible = firstVisible + visibleCount - 1;
      await prefetcher.prefetchAround(
        firstVisibleIndex: firstVisible,
        lastVisibleIndex: lastVisible,
        itemCount: itemCount,
      );
    }
    stopwatch.stop();

    final int totalMicros = stopwatch.elapsedMicroseconds;
    final double avgMicros = totalMicros / iterations;
    // CSV row, aligned with Rust benchmark output shape.
    // ignore: avoid_print
    print(
      'scroll_prefetch_planning,$iterations,$totalMicros,'
      '${avgMicros.toStringAsFixed(1)},$scheduled',
    );
    expect(scheduled, greaterThan(0));
  });

  test('predictive scroll rapid-overlap planning benchmark', () async {
    final int iterations = _envInt('PIXA_BENCH_PREFETCH_RAPID_ITERS', 240);
    final int visibleCount = _envInt('PIXA_BENCH_PREFETCH_VISIBLE', 1000);
    final int itemCount = _envInt('PIXA_BENCH_PREFETCH_ITEMS', 50_000);
    final int maxAvgMicros = _envInt(
      'PIXA_BENCH_PREFETCH_RAPID_MAX_AVG_MICROS',
      8000,
    );
    final Completer<void> firstCompletion = Completer<void>();
    final List<Future<void>> batches = <Future<void>>[];
    var scheduled = 0;
    final PixaPredictivePrefetcher prefetcher = PixaPredictivePrefetcher(
      requestBuilder: (int index) => PixaRequest.network(
        'https://images.example.test/gallery/$index.jpg',
        targetSize: const PixaTargetSize(width: 160, height: 160),
      ),
      target: PixaPrefetchTarget.diskOnly,
      forwardItemCount: 256,
      backwardItemCount: 64,
      maxConcurrent: 1,
      recentCapacity: 4096,
      runPrefetch: (PixaRequest request, {required PixaPrefetchTarget target}) {
        scheduled += 1;
        if (scheduled == 1) {
          return firstCompletion.future;
        }
        return Future<void>.value();
      },
    );

    batches.add(
      prefetcher.prefetchAround(
        firstVisibleIndex: 0,
        lastVisibleIndex: visibleCount - 1,
        itemCount: itemCount,
      ),
    );
    await Future<void>.delayed(Duration.zero);

    final Stopwatch stopwatch = Stopwatch()..start();
    for (var iteration = 1; iteration <= iterations; iteration++) {
      final int firstVisible = iteration * 37;
      final int lastVisible = firstVisible + visibleCount - 1;
      batches.add(
        prefetcher.prefetchAround(
          firstVisibleIndex: firstVisible,
          lastVisibleIndex: lastVisible,
          itemCount: itemCount,
        ),
      );
    }
    stopwatch.stop();

    final PixaPredictivePrefetcherSnapshot snapshot = prefetcher.snapshot();
    firstCompletion.complete();
    await Future.wait(batches);

    final int totalMicros = stopwatch.elapsedMicroseconds;
    final double avgMicros = totalMicros / iterations;
    // ignore: avoid_print
    print(
      'scroll_prefetch_rapid_overlap,$iterations,$totalMicros,'
      '${avgMicros.toStringAsFixed(1)},$scheduled,'
      '${snapshot.skippedPending},${snapshot.currentPending}',
    );
    expect(snapshot.skippedPending, greaterThan(0));
    expect(snapshot.stalePending, 0);
    expect(avgMicros, lessThan(maxAvgMicros));
  });

  test('predictive prefetch recent eviction benchmark', () async {
    final int iterations = _envInt('PIXA_BENCH_RECENT_EVICT_ITERS', 12000);
    final int recentCapacity = _envInt(
      'PIXA_BENCH_RECENT_EVICT_CAPACITY',
      4096,
    );
    final int maxAvgMicros = _envInt(
      'PIXA_BENCH_RECENT_EVICT_MAX_AVG_MICROS',
      70,
    );
    var scheduled = 0;
    final PixaPredictivePrefetcher prefetcher = PixaPredictivePrefetcher(
      requestBuilder: (int index) => PixaRequest.network(
        'https://images.example.test/recent/$index.jpg',
        targetSize: const PixaTargetSize(width: 96, height: 96),
      ),
      target: PixaPrefetchTarget.diskOnly,
      forwardItemCount: 1,
      backwardItemCount: 0,
      maxConcurrent: 1,
      recentCapacity: recentCapacity,
      runPrefetch: (PixaRequest request, {required PixaPrefetchTarget target}) {
        scheduled += 1;
        return Future<void>.value();
      },
    );

    final Stopwatch stopwatch = Stopwatch()..start();
    for (var iteration = 0; iteration < iterations; iteration++) {
      await prefetcher.prefetchAround(
        firstVisibleIndex: iteration,
        lastVisibleIndex: iteration,
        itemCount: iterations + 2,
      );
    }
    stopwatch.stop();

    final PixaPredictivePrefetcherSnapshot snapshot = prefetcher.snapshot();
    final int totalMicros = stopwatch.elapsedMicroseconds;
    final double avgMicros = totalMicros / iterations;
    // ignore: avoid_print
    print(
      'scroll_prefetch_recent_eviction,$iterations,$totalMicros,'
      '${avgMicros.toStringAsFixed(1)},$scheduled,'
      '${snapshot.recent}',
    );
    expect(scheduled, iterations);
    expect(snapshot.recent, recentCapacity);
    expect(avgMicros, lessThan(maxAvgMicros));
  });

  test('request cache key memoized hot path benchmark', () {
    final int iterations = _envInt('PIXA_BENCH_REQUEST_KEY_ITERS', 200000);
    final int maxAvgNs = _envInt('PIXA_BENCH_REQUEST_KEY_MAX_AVG_NS', 350);
    final PixaRequest request =
        PixaRequest.network(
          'https://images.example.test/gallery/full.jpg?token=secret&sig=hidden',
          headers: const <String, String>{
            'Authorization': 'Bearer private-token',
            'Accept': 'image/webp,image/*,*/*',
          },
          targetSize: const PixaTargetSize(width: 480, height: 320),
          cachePolicy: const PixaCachePolicy.public(maxAge: Duration(days: 7)),
          retryPolicy: const PixaRetryPolicy.exponential(maxAttempts: 3),
          decoderOptions: const <String, Object?>{
            'displayBackend': 'engine',
            'formatId': 'jpeg',
          },
        ).copyWith(
          processors: <String>[
            PixaProcessors.resize(
              width: 480,
              height: 320,
              mode: PixaResizeMode.exact,
            ),
            PixaProcessors.fastBlur(0.8),
          ],
        );

    final Object cacheKey = request.cacheKey;
    final Object encodedCacheKey = request.encodedCacheKey;
    var checksum = 0;
    final Stopwatch stopwatch = Stopwatch()..start();
    for (var iteration = 0; iteration < iterations; iteration++) {
      final Object current = request.cacheKey;
      final Object encoded = request.encodedCacheKey;
      checksum = (checksum + current.hashCode + encoded.hashCode) & 0x7fffffff;
      if (!identical(current, cacheKey) ||
          !identical(encoded, encodedCacheKey)) {
        fail('PixaRequest cache keys must remain memoized per request object.');
      }
    }
    stopwatch.stop();

    final int reads = iterations * 2;
    final int totalMicros = stopwatch.elapsedMicroseconds;
    final double avgNs = totalMicros * 1000 / reads;
    // ignore: avoid_print
    print(
      'request_cache_key_memoized_hot_path,$reads,$totalMicros,'
      '${avgNs.toStringAsFixed(1)},$checksum',
    );
    expect(avgNs, lessThan(maxAvgNs));
  });

  test('provider semantic rebuild identity hot path benchmark', () {
    final int iterations = _envInt('PIXA_BENCH_PROVIDER_REBUILD_ITERS', 20000);
    final int maxFactoryAvgNs = _envInt(
      'PIXA_BENCH_PROVIDER_FACTORY_MAX_AVG_NS',
      15000,
    );
    final int maxCopyWithAvgNs = _envInt(
      'PIXA_BENCH_PROVIDER_COPY_WITH_MAX_AVG_NS',
      8000,
    );
    final PixaRequest base = PixaRequest.network(
      'https://images.example.test/gallery/cover.jpg',
      targetSize: const PixaTargetSize(width: 360, height: 540),
      cachePolicy: const PixaCachePolicy.public(maxAge: Duration(days: 7)),
      retryPolicy: const PixaRetryPolicy.exponential(maxAttempts: 3),
    );
    final PixaRequestLoadPolicyKey basePolicy =
        PixaRequestLoadPolicyKey.fromRequest(base);

    final Stopwatch factoryConstruction = Stopwatch()..start();
    final List<PixaRequest> factoryRequests = List<PixaRequest>.generate(
      iterations,
      (_) => PixaRequest.network(
        'https://images.example.test/gallery/cover.jpg',
        targetSize: const PixaTargetSize(width: 360, height: 540),
        cachePolicy: const PixaCachePolicy.public(maxAge: Duration(days: 7)),
        retryPolicy: const PixaRetryPolicy.exponential(maxAttempts: 3),
      ),
      growable: false,
    );
    factoryConstruction.stop();
    final Stopwatch factoryPolicy = Stopwatch()..start();
    final List<PixaRequestLoadPolicyKey> factoryPolicies =
        List<PixaRequestLoadPolicyKey>.generate(
          iterations,
          (int index) =>
              PixaRequestLoadPolicyKey.fromRequest(factoryRequests[index]),
          growable: false,
        );
    factoryPolicy.stop();
    var factoryReuses = 0;
    final Stopwatch factoryColdIdentity = Stopwatch()..start();
    for (var index = 0; index < iterations; index += 1) {
      if (base == factoryRequests[index] &&
          basePolicy == factoryPolicies[index]) {
        factoryReuses += 1;
      }
    }
    factoryColdIdentity.stop();
    final Stopwatch factoryWarmIdentity = Stopwatch()..start();
    for (final PixaRequest request in factoryRequests) {
      if (base != request) {
        fail('Warm factory identity changed after cache-key memoization.');
      }
    }
    factoryWarmIdentity.stop();

    final Stopwatch copyWithConstruction = Stopwatch()..start();
    final List<PixaRequest> copyWithRequests = List<PixaRequest>.generate(
      iterations,
      (_) => base.copyWith(),
      growable: false,
    );
    copyWithConstruction.stop();
    final Stopwatch copyWithPolicy = Stopwatch()..start();
    final List<PixaRequestLoadPolicyKey> copyWithPolicies =
        List<PixaRequestLoadPolicyKey>.generate(
          iterations,
          (int index) =>
              PixaRequestLoadPolicyKey.fromRequest(copyWithRequests[index]),
          growable: false,
        );
    copyWithPolicy.stop();
    var copyWithReuses = 0;
    final Stopwatch copyWithColdIdentity = Stopwatch()..start();
    for (var index = 0; index < iterations; index += 1) {
      if (base == copyWithRequests[index] &&
          basePolicy == copyWithPolicies[index]) {
        copyWithReuses += 1;
      }
    }
    copyWithColdIdentity.stop();

    final int factoryTotalMicros =
        factoryConstruction.elapsedMicroseconds +
        factoryPolicy.elapsedMicroseconds +
        factoryColdIdentity.elapsedMicroseconds;
    final int copyWithTotalMicros =
        copyWithConstruction.elapsedMicroseconds +
        copyWithPolicy.elapsedMicroseconds +
        copyWithColdIdentity.elapsedMicroseconds;
    final double factoryAvgNs = factoryTotalMicros * 1000 / iterations;
    final double copyWithAvgNs = copyWithTotalMicros * 1000 / iterations;
    // CSV rows include construction, policy identity, cold cache-key equality,
    // and the memoized equality control for the public factory path.
    // ignore: avoid_print
    print(
      'provider_semantic_rebuild_factory,$iterations,$factoryTotalMicros,'
      '${factoryAvgNs.toStringAsFixed(1)},$factoryReuses,'
      '${factoryConstruction.elapsedMicroseconds},'
      '${factoryPolicy.elapsedMicroseconds},'
      '${factoryColdIdentity.elapsedMicroseconds},'
      '${factoryWarmIdentity.elapsedMicroseconds}',
    );
    // ignore: avoid_print
    print(
      'provider_semantic_rebuild_copy_with,$iterations,$copyWithTotalMicros,'
      '${copyWithAvgNs.toStringAsFixed(1)},$copyWithReuses,'
      '${copyWithConstruction.elapsedMicroseconds},'
      '${copyWithPolicy.elapsedMicroseconds},'
      '${copyWithColdIdentity.elapsedMicroseconds}',
    );
    expect(factoryReuses, iterations);
    expect(copyWithReuses, iterations);
    expect(factoryAvgNs, lessThan(maxFactoryAvgNs));
    expect(copyWithAvgNs, lessThan(maxCopyWithAvgNs));
  });

  test('large decoder options semantic identity benchmark', () {
    final int iterations = _envInt(
      'PIXA_BENCH_LARGE_OPTIONS_IDENTITY_ITERS',
      40,
    );
    final int entries = _envInt(
      'PIXA_BENCH_LARGE_OPTIONS_IDENTITY_ENTRIES',
      1024,
    );
    final int maxAvgNs = _envInt(
      'PIXA_BENCH_LARGE_OPTIONS_IDENTITY_MAX_AVG_NS',
      1000000,
    );
    final Map<String, Object?> ascending = <String, Object?>{
      for (var index = 0; index < entries; index += 1)
        'option-${index.toString().padLeft(6, '0')}': index,
    };
    final Map<String, Object?> descending = <String, Object?>{
      for (var index = entries - 1; index >= 0; index -= 1)
        'option-${index.toString().padLeft(6, '0')}': index,
    };
    final PixaRequest first = PixaRequest.network(
      'https://images.example.test/gallery/large-options.jpg',
      decoderOptions: ascending,
    );
    final PixaRequest second = PixaRequest.network(
      'https://images.example.test/gallery/large-options.jpg',
      decoderOptions: descending,
    );

    expect(first, second);
    final Stopwatch stopwatch = Stopwatch()..start();
    var matches = 0;
    for (var iteration = 0; iteration < iterations; iteration += 1) {
      if (first == second) {
        matches += 1;
      }
    }
    stopwatch.stop();

    final int totalMicros = stopwatch.elapsedMicroseconds;
    final double avgNs = totalMicros * 1000 / iterations;
    // ignore: avoid_print
    print(
      'large_decoder_options_semantic_identity,$iterations,$totalMicros,'
      '${avgNs.toStringAsFixed(1)},$entries,$matches',
    );
    expect(matches, iterations);
    expect(avgNs, lessThan(maxAvgNs));
  });

  test('format route capability lookup hot path benchmark', () {
    final int iterations = _envInt('PIXA_BENCH_FORMAT_ROUTE_ITERS', 60000);
    final int maxAvgNs = _envInt('PIXA_BENCH_FORMAT_ROUTE_MAX_AVG_NS', 900);
    const PixaImageFormatCatalog catalog = PixaImageFormatCatalog();
    var runtimeDefaults = 0;

    expect(
      catalog.routeForMimeType('image/x-icon')?.defaultRuntimeDisplay,
      isTrue,
    );
    expect(
      catalog.routeForMimeType('image/png')?.defaultRuntimeDisplay,
      isFalse,
    );

    final Stopwatch stopwatch = Stopwatch()..start();
    for (var iteration = 0; iteration < iterations; iteration++) {
      final PixaImageFormatRoute? route = catalog.routeForMimeType(
        iteration.isEven ? 'image/x-icon' : 'image/png',
      );
      if (route == null) {
        fail('built-in image MIME should resolve to a route');
      }
      if (route.defaultRuntimeDisplay) {
        runtimeDefaults += 1;
      }
    }
    stopwatch.stop();

    final int totalMicros = stopwatch.elapsedMicroseconds;
    final double avgNs = totalMicros * 1000 / iterations;
    // ignore: avoid_print
    print(
      'format_route_capability_lookup,$iterations,$totalMicros,'
      '${avgNs.toStringAsFixed(1)},$runtimeDefaults',
    );
    expect(runtimeDefaults, iterations ~/ 2);
    expect(avgNs, lessThan(maxAvgNs));
  });

  test('runtime-only route plan hot path benchmark', () {
    final int iterations = _envInt('PIXA_BENCH_ROUTE_PLAN_ITERS', 200000);
    final int maxAvgNs = _envInt('PIXA_BENCH_ROUTE_PLAN_MAX_AVG_NS', 500);
    final PixaCompiledRoutePlan routePlan = PixaRegistry().compileRoutePlan();
    final PixaRequest request = PixaRequest.network(
      'https://images.example.test/gallery/runtime-only.jpg',
    );

    expect(routePlan.defaultHotPathUsesRuntimeOnly, isTrue);
    expect(request.pluginExecutionPolicy.usesRuntimeOnly, isTrue);

    var checksum = 0;
    final Stopwatch stopwatch = Stopwatch()..start();
    for (var iteration = 0; iteration < iterations; iteration++) {
      final PixaFetcherDescriptor? route = routePlan.fetcherForSourceKind(
        iteration.isEven ? 'network' : 'file',
      );
      if (route != null) {
        fail('default runtime-only gallery routes must not resolve to plugins');
      }
      if (request.pluginExecutionPolicy.usesRuntimeOnly) {
        checksum += routePlan.platformHandlers + routePlan.fetcherRoutes;
      }
    }
    stopwatch.stop();

    final int totalMicros = stopwatch.elapsedMicroseconds;
    final double avgNs = totalMicros * 1000 / iterations;
    // ignore: avoid_print
    print(
      'runtime_only_route_plan_hot_path,$iterations,$totalMicros,'
      '${avgNs.toStringAsFixed(1)},$checksum',
    );
    expect(avgNs, lessThan(maxAvgNs));
  });

  test('runtime boundary direct versus isolate benchmark', () async {
    final int iterations = _envInt('PIXA_BENCH_RUNTIME_BOUNDARY_ITERS', 12);
    final Directory cacheRoot = await Directory.systemTemp.createTemp(
      'pixa-bench-runtime-boundary-',
    );
    addTearDown(() => cacheRoot.delete(recursive: true));
    final Uint8List bytes = _runtimeBoundaryFixture(
      targetBytes: _envInt('PIXA_BENCH_RUNTIME_BOUNDARY_BYTES', 256 * 1024),
    );
    final PixaRequest request = PixaRequest.bytes(
      bytes,
      cachePolicy: const PixaCachePolicy.noStore(),
    );
    final Uint8List requestPayload = PixaRuntimeLoader.encodeRequest(request);
    final PixaRuntimeLoader loader = PixaRuntimeLoader(
      rootPath: cacheRoot.path,
    );

    // Warm the native asset and both execution boundaries before sampling.
    final PixaRuntimeLoadMessage directWarmup = loader.loadPreparedMessage(
      requestPayload,
      inlineBytes: bytes,
    );
    PixaRuntimeLoadResult.fromMessage(directWarmup).dispose();
    final _RuntimeBoundaryJob warmupJob = _RuntimeBoundaryJob(
      rootPath: cacheRoot.path,
      requestPayload: requestPayload,
      inlineBytes: bytes,
    );
    final PixaRuntimeLoadMessage warmupMessage = await Isolate.run(
      warmupJob.run,
    );
    PixaRuntimeLoadResult.fromMessage(warmupMessage).dispose();

    final _RuntimeBoundaryMeasurement direct = await _measureRuntimeBoundary(
      iterations: iterations,
      requestPayload: requestPayload,
      inlineBytes: bytes,
      loader: loader,
      isolate: false,
    );
    final _RuntimeBoundaryMeasurement isolate = await _measureRuntimeBoundary(
      iterations: iterations,
      requestPayload: requestPayload,
      inlineBytes: bytes,
      loader: loader,
      isolate: true,
    );

    final String directFailure = _runtimeBoundaryProbe(
      loader,
      requestPayload: Uint8List.fromList(<int>[0]),
    );
    final String isolateFailure = await Isolate.run(
      _RuntimeBoundaryProbeJob(
        rootPath: cacheRoot.path,
        requestPayload: Uint8List.fromList(<int>[0]),
      ).run,
    );
    expect(isolateFailure, directFailure);

    final PixaRuntimeCancelToken directCancelToken =
        PixaRuntimeCancelToken.create();
    directCancelToken.cancel();
    final String directCancellation = _runtimeBoundaryProbe(
      loader,
      requestPayload: requestPayload,
      inlineBytes: bytes,
      cancelTokenId: directCancelToken.id,
    );
    directCancelToken.dispose();
    final String isolateCancellation = await Isolate.run(
      _RuntimeBoundaryProbeJob(
        rootPath: cacheRoot.path,
        requestPayload: requestPayload,
        inlineBytes: bytes,
        cancel: true,
      ).run,
    );
    expect(isolateCancellation, directCancellation);

    // ignore: avoid_print
    print(
      'runtime_boundary_direct,${direct.iterations},${direct.totalUs},'
      '${direct.avgNs.toStringAsFixed(1)},${requestPayload.length + bytes.length}',
    );
    // ignore: avoid_print
    print(
      'runtime_boundary_isolate,${isolate.iterations},${isolate.totalUs},'
      '${isolate.avgNs.toStringAsFixed(1)},${requestPayload.length + bytes.length}',
    );
    // ignore: avoid_print
    print(
      'runtime_boundary_stats '
      'direct_p50_ns=${direct.p50Ns} direct_p90_ns=${direct.p90Ns} '
      'direct_p99_ns=${direct.p99Ns} isolate_p50_ns=${isolate.p50Ns} '
      'isolate_p90_ns=${isolate.p90Ns} isolate_p99_ns=${isolate.p99Ns} '
      'direct_input=${direct.inputCopies}/${direct.inputBytesCopied} '
      'isolate_input=${isolate.inputCopies}/${isolate.inputBytesCopied} '
      'direct_owned=${direct.ownedCreated}/${direct.ownedFreed} '
      'isolate_owned=${isolate.ownedCreated}/${isolate.ownedFreed} '
      'failure=$directFailure cancellation=$directCancellation',
    );
    expect(direct.ownedCreated, direct.ownedFreed);
    expect(isolate.ownedCreated, isolate.ownedFreed);
    expect(direct.inputCopies, greaterThan(0));
    expect(isolate.inputCopies, greaterThan(0));
  });

  test('image completion frame gate burst benchmark', () async {
    final int imageCount = _envInt('PIXA_BENCH_COMPLETION_BURST_IMAGES', 12);
    final int frameBudget = _envInt('PIXA_BENCH_COMPLETION_FRAME_BUDGET', 3);
    final Directory cacheRoot = await Directory.systemTemp.createTemp(
      'pixa-bench-completion-burst-',
    );
    addTearDown(() => cacheRoot.delete(recursive: true));
    await Pixa.configure(
      PixaConfig(
        cacheRootPath: cacheRoot.path,
        decodeConcurrency: imageCount,
        maxImageCompletionsPerFrame: frameBudget,
      ),
    );
    await _waitForCompletionGateIdle();

    final Uint8List bytes = _minimalGif();
    final List<Completer<void>> decodeReturned = List<Completer<void>>.generate(
      imageCount,
      (_) => Completer<void>(),
    );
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
      final ui.Codec codec = await ui.instantiateImageCodec(bytes);
      decodeReturned[index].complete();
      return codec;
    }

    final List<PixaProvider> providers = List<PixaProvider>.generate(
      imageCount,
      (int index) => PixaProvider(
        request: PixaRequest(
          source: PixaSource.custom(
            'completion-burst-bench-$index',
            () async => bytes,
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

    final Stopwatch stopwatch = Stopwatch()..start();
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

    expect(firstQueueDepth, greaterThan(0));
    expect(firstReleasedThisFrame, lessThanOrEqualTo(frameBudget));
    expect(firstDisplayDecoder['completionFrameScheduled'], isTrue);
    expect(firstDelivered, lessThan(imageCount));

    for (var attempt = 0; attempt < imageCount + 4; attempt += 1) {
      if (delivered.every(
        (Completer<ImageInfo> completer) => completer.isCompleted,
      )) {
        break;
      }
      _pumpFlutterFrame();
      await Future<void>.delayed(Duration.zero);
    }
    await Future.wait<ImageInfo>(
      delivered.map((Completer<ImageInfo> completer) => completer.future),
    ).timeout(const Duration(seconds: 5));
    stopwatch.stop();

    final Map<String, Object?> drainedSnapshot = PixaDebugInspector.snapshot()
        .toJson();
    final Map<String, Object?> drainedDisplayDecoder =
        drainedSnapshot['displayDecoder']! as Map<String, Object?>;
    expect(drainedDisplayDecoder['completionQueueDepth'], 0);

    final int totalMicros = stopwatch.elapsedMicroseconds;
    final double avgMicros = totalMicros / imageCount;
    // ignore: avoid_print
    print(
      'image_completion_frame_gate_burst,$imageCount,$totalMicros,'
      '${avgMicros.toStringAsFixed(1)},$firstQueueDepth,'
      '$firstReleasedThisFrame,$firstDelivered,$frameBudget',
    );
  });

  test('flutter engine decode benchmark', () async {
    final int iterations = _envInt('PIXA_BENCH_DECODE_ITERS', 500);
    final Uint8List bytes = _minimalGif();
    var decodedPixels = 0;

    final Stopwatch stopwatch = Stopwatch()..start();
    for (var iteration = 0; iteration < iterations; iteration++) {
      final ui.ImmutableBuffer buffer = await ui.ImmutableBuffer.fromUint8List(
        bytes,
      );
      final ui.Codec codec = await PaintingBinding.instance
          .instantiateImageCodecWithSize(buffer);
      final ui.FrameInfo frame = await codec.getNextFrame();
      decodedPixels += frame.image.width * frame.image.height;
      frame.image.dispose();
      codec.dispose();
    }
    stopwatch.stop();

    final int totalMicros = stopwatch.elapsedMicroseconds;
    final double avgMicros = totalMicros / iterations;
    // ignore: avoid_print
    print(
      'flutter_decode_min_gif,$iterations,$totalMicros,'
      '${avgMicros.toStringAsFixed(1)},$decodedPixels',
    );
    expect(decodedPixels, iterations);
  });

  test('flutter animated GIF frame benchmark', () async {
    final int iterations = _envInt('PIXA_BENCH_ANIMATED_ITERS', 200);
    final Uint8List bytes = _animatedGif();
    var decodedFrames = 0;

    final Stopwatch stopwatch = Stopwatch()..start();
    for (var iteration = 0; iteration < iterations; iteration++) {
      final ui.Codec codec = await ui.instantiateImageCodec(bytes);
      for (var frame = 0; frame < codec.frameCount; frame++) {
        final ui.FrameInfo frameInfo = await codec.getNextFrame();
        decodedFrames += 1;
        frameInfo.image.dispose();
      }
      codec.dispose();
    }
    stopwatch.stop();

    final int totalMicros = stopwatch.elapsedMicroseconds;
    final double avgMicros = totalMicros / decodedFrames;
    // ignore: avoid_print
    print(
      'flutter_animated_gif_frames,$iterations,$totalMicros,'
      '${(avgMicros * 1000).toStringAsFixed(1)},$decodedFrames',
    );
    expect(decodedFrames, iterations * 2);
  });
}

Future<_RuntimeBoundaryMeasurement> _measureRuntimeBoundary({
  required int iterations,
  required Uint8List requestPayload,
  required Uint8List inlineBytes,
  required PixaRuntimeLoader loader,
  required bool isolate,
}) async {
  final PixaCacheStats before = PixaRuntimeMemoryCache.stats();
  final List<int> samplesNs = <int>[];
  var inputCopies = 0;
  var inputBytesCopied = 0;
  for (var iteration = 0; iteration < iterations; iteration++) {
    final Stopwatch stopwatch = Stopwatch()..start();
    final PixaRuntimeLoadMessage message;
    if (isolate) {
      message = await Isolate.run(
        _RuntimeBoundaryJob(
          rootPath: loader.rootPath,
          requestPayload: requestPayload,
          inlineBytes: inlineBytes,
        ).run,
      );
    } else {
      message = loader.loadPreparedMessage(
        requestPayload,
        inlineBytes: inlineBytes,
      );
    }
    stopwatch.stop();
    samplesNs.add(stopwatch.elapsedMicroseconds * 1000);
    inputCopies += message.dartToRuntimeInputCopies;
    inputBytesCopied += message.dartToRuntimeInputBytesCopied;
    PixaRuntimeLoadResult.fromMessage(message).dispose();
  }
  final PixaCacheStats after = PixaRuntimeMemoryCache.stats();
  samplesNs.sort();
  final int totalUs = samplesNs.fold<int>(0, (int sum, int value) {
    return sum + value ~/ 1000;
  });
  final int ownedCreated =
      after.ownedBufferHandlesCreated - before.ownedBufferHandlesCreated;
  final int ownedFreed =
      after.ownedBufferHandlesFreed - before.ownedBufferHandlesFreed;
  return _RuntimeBoundaryMeasurement(
    iterations: iterations,
    totalUs: totalUs,
    avgNs:
        samplesNs.fold<int>(0, (int sum, int value) => sum + value) /
        iterations,
    p50Ns: _percentileNs(samplesNs, 0.50),
    p90Ns: _percentileNs(samplesNs, 0.90),
    p99Ns: _percentileNs(samplesNs, 0.99),
    inputCopies: inputCopies,
    inputBytesCopied: inputBytesCopied,
    ownedCreated: ownedCreated,
    ownedFreed: ownedFreed,
  );
}

int _percentileNs(List<int> sortedSamples, double percentile) {
  if (sortedSamples.isEmpty) {
    return 0;
  }
  final int index = ((sortedSamples.length - 1) * percentile).round();
  return sortedSamples[index.clamp(0, sortedSamples.length - 1)];
}

String _runtimeBoundaryProbe(
  PixaRuntimeLoader loader, {
  required Uint8List requestPayload,
  Uint8List? inlineBytes,
  int cancelTokenId = 0,
}) {
  try {
    loader.loadPreparedMessage(
      requestPayload,
      inlineBytes: inlineBytes,
      cancelTokenId: cancelTokenId,
    );
    return 'success';
  } on PixaFailure catch (failure) {
    return '${failure.stage.name}|${failure.retryability.name}';
  }
}

final class _RuntimeBoundaryMeasurement {
  const _RuntimeBoundaryMeasurement({
    required this.iterations,
    required this.totalUs,
    required this.avgNs,
    required this.p50Ns,
    required this.p90Ns,
    required this.p99Ns,
    required this.inputCopies,
    required this.inputBytesCopied,
    required this.ownedCreated,
    required this.ownedFreed,
  });

  final int iterations;
  final int totalUs;
  final double avgNs;
  final int p50Ns;
  final int p90Ns;
  final int p99Ns;
  final int inputCopies;
  final int inputBytesCopied;
  final int ownedCreated;
  final int ownedFreed;
}

final class _RuntimeBoundaryJob {
  const _RuntimeBoundaryJob({
    required this.rootPath,
    required this.requestPayload,
    required this.inlineBytes,
  });

  final String rootPath;
  final Uint8List requestPayload;
  final Uint8List inlineBytes;

  PixaRuntimeLoadMessage run() {
    return PixaRuntimeLoader(
      rootPath: rootPath,
    ).loadPreparedMessage(requestPayload, inlineBytes: inlineBytes);
  }
}

final class _RuntimeBoundaryProbeJob {
  const _RuntimeBoundaryProbeJob({
    required this.rootPath,
    required this.requestPayload,
    this.inlineBytes,
    this.cancel = false,
  });

  final String rootPath;
  final Uint8List requestPayload;
  final Uint8List? inlineBytes;
  final bool cancel;

  String run() {
    final PixaRuntimeCancelToken? token = cancel
        ? PixaRuntimeCancelToken.create()
        : null;
    token?.cancel();
    try {
      return _runtimeBoundaryProbe(
        PixaRuntimeLoader(rootPath: rootPath),
        requestPayload: requestPayload,
        inlineBytes: inlineBytes,
        cancelTokenId: token?.id ?? 0,
      );
    } finally {
      token?.dispose();
    }
  }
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

int _envInt(String name, int fallback) {
  final String? value = Platform.environment[name];
  if (value == null) {
    return fallback;
  }
  return int.tryParse(value).takeIfPositive() ?? fallback;
}

extension on int? {
  int? takeIfPositive() {
    final int? value = this;
    return value == null || value <= 0 ? null : value;
  }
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
    0x44,
    0x01,
    0x00,
    0x3b,
  ]);
}

Uint8List _runtimeBoundaryFixture({int targetBytes = 256 * 1024}) {
  final List<int> bytes = _minimalGif().toList()..removeLast();
  bytes.addAll(<int>[0x21, 0xfe]);
  final int payloadBytes = (targetBytes - bytes.length - 2).clamp(
    1,
    16 * 1024 * 1024,
  );
  var remaining = payloadBytes;
  while (remaining > 0) {
    final int chunk = remaining.clamp(1, 255);
    bytes.add(chunk);
    bytes.addAll(List<int>.filled(chunk, 0x41));
    remaining -= chunk;
  }
  bytes.add(0x00);
  bytes.add(0x3b);
  return Uint8List.fromList(bytes);
}

Uint8List _animatedGif() {
  return base64Decode(
    'R0lGODlhAQABAPAAAP8AAP///yH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAACwAAA'
    'AAAQABAAACAkQBACH5BAAKAAAALAAAAAABAAEAgAAA/////wICRAEAOw==',
  );
}
