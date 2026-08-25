import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixa/pixa.dart';
import 'package:pixa/pixa_debug.dart'
    show
        PixaDebugSnapshot,
        PixaDebugInspector,
        PixaDisplayDecoderBackendSnapshot,
        PixaDisplayDecoderSnapshot,
        PixaRuntimeCapabilities,
        PixaRuntimeImageFormatCapability,
        PixaRuntimePluginDeployment,
        PixaRuntimePluginModuleSnapshot,
        PixaRuntimePlatformSelfCheck,
        PixaRuntimePluginRegistryStats,
        PixaRuntimePlatformContract,
        PixaRuntimePlatformStatus,
        PixaRegistryArchitectureSnapshot,
        PixaSchedulerStats;
import 'package:pixa/src/cache_key.dart';
import 'package:pixa/src/runtime/runtime_loader.dart';
import 'package:pixa/src/runtime/runtime_memory_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('PixaConfig limits decoded image completions per frame by default', () {
    expect(const PixaConfig().maxImageCompletionsPerFrame, 4);
  });

  test('PixaCacheStats computes live runtime handles and sessions', () {
    const PixaCacheStats stats = PixaCacheStats(
      memoryEntries: 3,
      memoryBytes: 128,
      memoryHits: 2,
      memoryMisses: 1,
      diskHits: 3,
      diskMisses: 4,
      diskWrites: 5,
      diskCorruptionRecoveries: 6,
      evictions: 7,
      processedMemoryEntries: 1,
      processedMemoryBytes: 32,
      ownedBufferHandlesCreated: 10,
      ownedBufferHandlesFreed: 7,
      progressSessionsCreated: 8,
      progressSessionsFreed: 6,
    );

    expect(stats.liveOwnedBufferHandles, 3);
    expect(stats.liveProgressSessions, 2);
    expect(stats.hitRate, 0.5);
    expect(stats.encodedMemoryEntries, 2);
    expect(stats.encodedMemoryBytes, 96);
  });

  test('PixaSchedulerStats exposes debug json', () {
    const PixaSchedulerStats stats = PixaSchedulerStats(
      maxConcurrentRuntimeLoads: 6,
      maxQueuedRuntimeLoads: 2048,
      activeRuntimeLoads: 2,
      queueDepth: 3,
      inflightRequests: 4,
      listeners: 5,
      totalQueued: 7,
      totalStarted: 8,
      totalCoalesced: 9,
      totalCompleted: 10,
      totalFailed: 11,
      totalCancelled: 12,
      totalBackpressureDropped: 13,
      runtimeProgressEvents: 13,
      runtimeProgressEventsDropped: 14,
      observerEventsDroppedBySampling: 15,
      dartToRuntimeInputCopies: 16,
      dartToRuntimeInputBytesCopied: 17,
    );

    expect(stats.toJson(), <String, Object?>{
      'maxConcurrentRuntimeLoads': 6,
      'maxQueuedRuntimeLoads': 2048,
      'activeRuntimeLoads': 2,
      'queueDepth': 3,
      'inflightRequests': 4,
      'listeners': 5,
      'totalQueued': 7,
      'totalStarted': 8,
      'totalCoalesced': 9,
      'totalCompleted': 10,
      'totalFailed': 11,
      'totalCancelled': 12,
      'totalBackpressureDropped': 13,
      'runtimeProgressEvents': 13,
      'runtimeProgressEventsDropped': 14,
      'observerEventsDroppedBySampling': 15,
      'dartToRuntimeInputCopies': 16,
      'dartToRuntimeInputBytesCopied': 17,
    });
  });

  test('PixaDebugSnapshot aggregates observability stats as json', () {
    final PixaDebugSnapshot snapshot = PixaDebugSnapshot(
      isConfigured: true,
      config: PixaConfig(
        memoryCacheBytes: 1024,
        diskCacheBytes: 4096,
        networkConcurrency: 3,
        decodeConcurrency: 2,
        maxImageCompletionsPerFrame: 7,
        maxQueuedRuntimeLoads: 1024,
        maxQueuedDecodes: 256,
        decodedCacheMaximumSize: 23,
        decodedCacheMaximumSizeBytes: 8192,
      ),
      displayDecoder: PixaDisplayDecoderSnapshot(
        selector: 'pixa-display-decoder-v1',
        defaultBackend: 'engine',
        hasRuntimeDisplayBackend: false,
        completionQueueDepth: 0,
        completionsReleasedThisFrame: 3,
        completionFrameScheduled: true,
        backends: <PixaDisplayDecoderBackendSnapshot>[
          PixaDisplayDecoderBackendSnapshot(
            id: 'engine',
            execution: 'flutter',
            streamKind: 'multi-frame-codec',
            usesFlutterEngine: true,
            ownsPipeline: false,
            supportsAnimatedImages: true,
          ),
        ],
      ),
      capabilities: PixaRuntimeCapabilities(
        diskCache: true,
        httpTransport: true,
        exifParser: true,
        pixelProcessors: true,
        runtimePluginAbiVersion: 1,
        runtimePluginRegistryStats: PixaRuntimePluginRegistryStats(
          modules: 2,
          builtInModules: 1,
          hostLinkedModules: 1,
          assetModules: 0,
          linkableModules: 2,
          fetchers: 1,
          videoFrameFetchers: 0,
          videoFrameEncodedOutputFetchers: 0,
          videoFrameSourceKinds: const <String>[],
          videoFrameOutputMimeTypes: const <String>[],
          decoders: 1,
          processors: 0,
          cacheStores: 0,
        ),
        imageFormats: const <PixaRuntimeImageFormatCapability>[
          PixaRuntimeImageFormatCapability(
            format: PixaImageMetadataFormat.jpeg,
            sniffing: true,
            metadata: true,
            engineDisplay: true,
            runtimeDisplay: true,
            processorDecode: true,
            regionDecode: false,
            animated: false,
            defaultRuntimeDisplay: false,
          ),
          PixaRuntimeImageFormatCapability(
            format: PixaImageMetadataFormat.ico,
            sniffing: true,
            metadata: true,
            engineDisplay: false,
            runtimeDisplay: true,
            processorDecode: true,
            regionDecode: false,
            animated: false,
            defaultRuntimeDisplay: true,
          ),
        ],
        platformStatus: PixaRuntimePlatformStatus(
          platform: 'macOS',
          isWeb: false,
          isSupportedPlatform: true,
          runtimeAvailable: true,
          contract: PixaRuntimePlatformContract.macOS,
          message: 'runtime core available',
        ),
      ),
      platformSelfCheck: PixaRuntimePlatformSelfCheck.evaluate(
        capabilities: PixaRuntimeCapabilities(
          diskCache: true,
          httpTransport: true,
          exifParser: true,
          pixelProcessors: true,
          runtimePluginAbiVersion: 1,
          platformStatus: PixaRuntimePlatformStatus(
            platform: 'macOS',
            isWeb: false,
            isSupportedPlatform: true,
            runtimeAvailable: true,
            contract: PixaRuntimePlatformContract.macOS,
            message: 'runtime core available',
          ),
        ),
        cacheRootPath: '/tmp/pixa-cache',
      ),
      registryArchitecture: const PixaRegistryArchitectureSnapshot(
        fetchers: 1,
        decoders: 2,
        processors: 3,
        cacheStores: 1,
        videoFrameBackends: 1,
        videoFrameBackendsUseRuntimeOnly: true,
        videoFrameEncodedOutputBackends: 1,
        decoderSignatureRoutes: 4,
        decodersWithMetadataProbe: 2,
        decodersWithRegionDecode: 1,
        decodersWithStreamingInput: 2,
        runtimeHandlers: 7,
        dartHandlers: 0,
        platformHandlers: 0,
        externalHandlers: 0,
        runtimeModules: 3,
        builtInHostModules: 2,
        hostLinkedPluginModules: 1,
        assetModules: 0,
        linkableRuntimeModules: 3,
        allRuntimeHandlersUseHostRuntime: true,
        allRuntimeHandlersUseBinaryMessages: true,
        allRuntimeHandlersUseOwnedBuffers: true,
        allRuntimeHandlersUseStreamHandles: true,
      ),
      registryRoutePlan: const <String, Object?>{
        'fetcherRoutes': 1,
        'platformHandlers': 1,
        'platformSourceKinds': <String>['platform-source'],
        'platformCapabilityMatrix': <Map<String, Object?>>[
          <String, Object?>{
            'handlerId': 'platform-fetcher',
            'channel': 'dev.pixa/platform-source',
          },
        ],
      },
      cacheStats: PixaCacheStats(
        memoryEntries: 1,
        memoryBytes: 128,
        memoryHits: 2,
        memoryMisses: 1,
        diskHits: 3,
        diskMisses: 4,
        diskWrites: 5,
        diskCorruptionRecoveries: 6,
        evictions: 7,
        processedMemoryEntries: 1,
        processedMemoryBytes: 32,
        ownedBufferHandlesCreated: 10,
        ownedBufferHandlesFreed: 8,
        progressSessionsCreated: 12,
        progressSessionsFreed: 9,
      ),
      decodedCacheStats: PixaDecodedCacheStats(
        currentSize: 2,
        currentSizeBytes: 256,
        maximumSize: 10,
        maximumSizeBytes: 1024,
        liveImageCount: 1,
      ),
      schedulerStats: PixaSchedulerStats(
        maxConcurrentRuntimeLoads: 3,
        maxQueuedRuntimeLoads: 1024,
        activeRuntimeLoads: 1,
        queueDepth: 2,
        inflightRequests: 3,
        listeners: 4,
        totalQueued: 5,
        totalStarted: 6,
        totalCoalesced: 7,
        totalCompleted: 8,
        totalFailed: 9,
        totalCancelled: 10,
        totalBackpressureDropped: 11,
        runtimeProgressEvents: 11,
        runtimeProgressEventsDropped: 12,
        observerEventsDroppedBySampling: 13,
        dartToRuntimeInputCopies: 14,
        dartToRuntimeInputBytesCopied: 15,
      ),
    );

    final Map<String, Object?> json = snapshot.toJson();
    final Map<String, Object?> cacheStats =
        json['cacheStats']! as Map<String, Object?>;
    final Map<String, Object?> decodedStats =
        json['decodedCacheStats']! as Map<String, Object?>;
    final Map<String, Object?> schedulerStats =
        json['schedulerStats']! as Map<String, Object?>;
    final Map<String, Object?> capabilities =
        json['capabilities']! as Map<String, Object?>;
    final Map<String, Object?> displayDecoder =
        json['displayDecoder']! as Map<String, Object?>;
    final Map<String, Object?> registryArchitecture =
        json['registryArchitecture']! as Map<String, Object?>;
    final Map<String, Object?> registryRoutePlan =
        json['registryRoutePlan']! as Map<String, Object?>;
    final List<Object?> displayDecoderBackends =
        displayDecoder['backends']! as List<Object?>;
    final Map<String, Object?> engineDisplayBackend =
        displayDecoderBackends.single! as Map<String, Object?>;
    final Map<String, Object?> platformContract =
        capabilities['platformContract']! as Map<String, Object?>;
    final Map<String, Object?> pluginStats =
        capabilities['runtimePluginRegistryStats']! as Map<String, Object?>;
    final Map<String, Object?> platformSelfCheck =
        capabilities['platformSelfCheck']! as Map<String, Object?>;
    final List<Object?> imageFormats =
        capabilities['imageFormats']! as List<Object?>;
    final Map<String, Object?> jpegCapability =
        imageFormats.first! as Map<String, Object?>;
    final Map<String, Object?> icoCapability =
        imageFormats.last! as Map<String, Object?>;

    expect(cacheStats['hitRate'], 0.5);
    expect(cacheStats['diskCorruptionRecoveries'], 6);
    expect(cacheStats['processedMemoryEntries'], 1);
    expect(cacheStats['processedMemoryBytes'], 32);
    expect(cacheStats['encodedMemoryEntries'], 0);
    expect(cacheStats['encodedMemoryBytes'], 96);
    expect(cacheStats['liveOwnedBufferHandles'], 2);
    expect(cacheStats['liveProgressSessions'], 3);
    expect(displayDecoder['selector'], 'pixa-display-decoder-v1');
    expect(displayDecoder['defaultBackend'], 'engine');
    expect(displayDecoder['hasRuntimeDisplayBackend'], isFalse);
    expect(displayDecoder['completionQueueDepth'], 0);
    expect(displayDecoder['completionsReleasedThisFrame'], 3);
    expect(displayDecoder['completionFrameScheduled'], isTrue);
    expect(engineDisplayBackend['execution'], 'flutter');
    expect(engineDisplayBackend['streamKind'], 'multi-frame-codec');
    expect(engineDisplayBackend['usesFlutterEngine'], isTrue);
    expect(engineDisplayBackend['ownsPipeline'], isFalse);
    expect(registryArchitecture['videoFrameBackends'], 1);
    expect(registryArchitecture['videoFrameBackendsUseRuntimeOnly'], isTrue);
    expect(registryArchitecture['runtimeCanUseSingleHostBinary'], isTrue);
    expect(registryRoutePlan['fetcherRoutes'], 1);
    expect(registryRoutePlan['platformHandlers'], 1);
    expect(registryRoutePlan['platformSourceKinds'], <String>[
      'platform-source',
    ]);
    expect(
      (registryRoutePlan['platformCapabilityMatrix']! as List<Object?>).single,
      containsPair('channel', 'dev.pixa/platform-source'),
    );
    expect(platformContract['platform'], 'macOS');
    expect(capabilities['runtimePluginAbiVersion'], 1);
    expect(pluginStats['hostLinkedModules'], 1);
    expect(pluginStats['canUseSingleHostBinary'], isTrue);
    expect(jpegCapability['format'], 'jpeg');
    expect(jpegCapability['engineDisplay'], isTrue);
    expect(jpegCapability['defaultRuntimeDisplay'], isFalse);
    expect(icoCapability['format'], 'ico');
    expect(icoCapability['engineDisplay'], isFalse);
    expect(icoCapability['defaultRuntimeDisplay'], isTrue);
    expect(platformSelfCheck['passed'], isTrue);
    expect(platformContract['targetAbis'], <String>[
      'macos-arm64',
      'macos-x64',
    ]);
    expect(decodedStats['byteUtilization'], 0.25);
    final Map<String, Object?> config = json['config']! as Map<String, Object?>;
    expect(config['decodedCacheMaximumSize'], 23);
    expect(config['decodedCacheMaximumSizeBytes'], 8192);
    expect(config['maxImageCompletionsPerFrame'], 7);
    expect(config['maxQueuedRuntimeLoads'], 1024);
    expect(config['maxQueuedDecodes'], 256);
    expect(schedulerStats['totalCancelled'], 10);
    expect(schedulerStats['totalBackpressureDropped'], 11);
    expect(schedulerStats['dartToRuntimeInputCopies'], 14);
  });

  test('PixaDebugSnapshot exposes a redacted support diagnostic string', () {
    final PixaDebugSnapshot snapshot = PixaDebugSnapshot(
      isConfigured: true,
      config: const PixaConfig(
        memoryCacheBytes: 1024,
        diskCacheBytes: 4096,
        networkConcurrency: 3,
        decodeConcurrency: 2,
        maxQueuedRuntimeLoads: 1024,
        maxQueuedDecodes: 256,
      ),
      displayDecoder: const PixaDisplayDecoderSnapshot(
        selector: 'pixa-display-decoder-v1',
        defaultBackend: 'engine',
        hasRuntimeDisplayBackend: false,
        completionQueueDepth: 0,
        completionsReleasedThisFrame: 0,
        completionFrameScheduled: false,
        backends: <PixaDisplayDecoderBackendSnapshot>[],
      ),
      capabilities: PixaRuntimeCapabilities(
        diskCache: true,
        httpTransport: true,
        exifParser: true,
        pixelProcessors: true,
        runtimePluginAbiVersion: 1,
        platformStatus: PixaRuntimePlatformStatus(
          platform: 'macOS',
          isWeb: false,
          isSupportedPlatform: true,
          runtimeAvailable: true,
          contract: PixaRuntimePlatformContract.macOS,
          message: 'runtime core available with token=alpha',
        ),
      ),
      platformSelfCheck: PixaRuntimePlatformSelfCheck.evaluate(
        capabilities: PixaRuntimeCapabilities(
          diskCache: true,
          httpTransport: true,
          exifParser: true,
          pixelProcessors: true,
          runtimePluginAbiVersion: 1,
          platformStatus: PixaRuntimePlatformStatus(
            platform: 'macOS',
            isWeb: false,
            isSupportedPlatform: true,
            runtimeAvailable: true,
            contract: PixaRuntimePlatformContract.macOS,
            message: 'runtime core available with token=alpha',
          ),
        ),
        cacheRootPath: '/Users/person/private/pixa-cache',
      ),
      registryArchitecture: const PixaRegistryArchitectureSnapshot(
        fetchers: 1,
        decoders: 0,
        processors: 0,
        cacheStores: 0,
        videoFrameBackends: 0,
        videoFrameBackendsUseRuntimeOnly: true,
        videoFrameEncodedOutputBackends: 0,
        decoderSignatureRoutes: 0,
        decodersWithMetadataProbe: 0,
        decodersWithRegionDecode: 0,
        decodersWithStreamingInput: 0,
        runtimeHandlers: 1,
        dartHandlers: 0,
        platformHandlers: 0,
        externalHandlers: 0,
        runtimeModules: 1,
        builtInHostModules: 1,
        hostLinkedPluginModules: 0,
        assetModules: 0,
        linkableRuntimeModules: 1,
        allRuntimeHandlersUseHostRuntime: true,
        allRuntimeHandlersUseBinaryMessages: true,
        allRuntimeHandlersUseOwnedBuffers: true,
        allRuntimeHandlersUseStreamHandles: true,
      ),
      registryRoutePlan: const <String, Object?>{
        'fetcherRoutes': 1,
        'adaptivePluginIntegrations': <Object?>[],
      },
      cacheStats: const PixaCacheStats(
        memoryEntries: 1,
        memoryBytes: 128,
        memoryHits: 3,
        memoryMisses: 1,
        diskHits: 0,
        diskMisses: 0,
        diskWrites: 0,
        evictions: 0,
      ),
      decodedCacheStats: const PixaDecodedCacheStats(
        currentSize: 2,
        currentSizeBytes: 512,
        maximumSize: 100,
        maximumSizeBytes: 2048,
        liveImageCount: 1,
      ),
      schedulerStats: const PixaSchedulerStats(
        maxConcurrentRuntimeLoads: 3,
        maxQueuedRuntimeLoads: 1024,
        activeRuntimeLoads: 1,
        queueDepth: 2,
        inflightRequests: 1,
        listeners: 1,
        totalQueued: 5,
        totalStarted: 4,
        totalCoalesced: 1,
        totalCompleted: 3,
        totalFailed: 1,
        totalCancelled: 0,
        totalBackpressureDropped: 0,
        runtimeProgressEvents: 6,
        runtimeProgressEventsDropped: 0,
        observerEventsDroppedBySampling: 0,
        dartToRuntimeInputCopies: 1,
        dartToRuntimeInputBytesCopied: 64,
      ),
    );

    final String diagnostic = snapshot.toDiagnosticString();

    expect(diagnostic, contains('Pixa diagnostics'));
    expect(diagnostic, contains('configured: true'));
    expect(diagnostic, contains('platform: macOS'));
    expect(diagnostic, contains('runtimeAvailable: true'));
    expect(diagnostic, contains('cacheHitRate: 0.75'));
    expect(diagnostic, contains('scheduler: active=1 queue=2'));
    expect(diagnostic, contains('handlers: runtime=1 dart=0 platform=0'));
    expect(diagnostic, isNot(contains('alpha')));
    expect(diagnostic, isNot(contains('/Users/person/private')));
  });

  test('PixaLogObserver writes redacted event lines', () {
    final List<String> lines = <String>[];
    final PixaLogObserver observer = PixaLogObserver(lines.add);

    observer.onPixaEvent(
      PixaEvent(
        requestId: 42,
        stage: PixaStage.fetch,
        name: 'request.failure',
        request: PixaRequest.network(
          'https://images.example.test/a.jpg?token=alpha',
          headers: const <String, String>{
            'Authorization': 'Bearer alpha',
            'Accept': 'image/webp',
          },
        ),
        failure: PixaFailure(
          requestId: 42,
          stage: PixaStage.fetch,
          safeMessage: 'network token=alpha failed',
          retryability: PixaRetryability.retryable,
        ),
        attributes: const <String, Object?>{
          'retryAfter': 'token=alpha',
          'safe': 'image/webp',
        },
      ),
    );

    expect(lines, hasLength(1));
    expect(lines.single, contains('[fetch] request.failure #42'));
    expect(lines.single, contains('retryable'));
    expect(lines.single, contains('image/webp'));
    expect(lines.single, isNot(contains('alpha')));
    expect(lines.single, isNot(contains('Bearer')));
  });

  test('debug inspector exposes a lightweight display decoder snapshot', () {
    final PixaDisplayDecoderSnapshot snapshot =
        PixaDebugInspector.displayDecoderSnapshot();

    expect(snapshot.selector, 'pixa-display-decoder-v1');
    expect(snapshot.completionQueueDepth, greaterThanOrEqualTo(0));
  });

  test('Pixa decoded cache stats reflect Flutter ImageCache budgets', () {
    final ImageCache cache = PaintingBinding.instance.imageCache;
    final int previousMaximumSize = cache.maximumSize;
    final int previousMaximumSizeBytes = cache.maximumSizeBytes;
    addTearDown(() {
      cache.maximumSize = previousMaximumSize;
      cache.maximumSizeBytes = previousMaximumSizeBytes;
    });

    Pixa.tuneDecodedCache(maximumSize: 17, maximumSizeBytes: 4096);

    final PixaDecodedCacheStats stats = Pixa.decodedCacheStats();
    expect(stats.maximumSize, 17);
    expect(stats.maximumSizeBytes, 4096);
    expect(stats.currentSize, cache.currentSize);
    expect(stats.currentSizeBytes, cache.currentSizeBytes);
    expect(stats.liveImageCount, cache.liveImageCount);
    expect(stats.byteUtilization, cache.currentSizeBytes / 4096);
    expect(() => Pixa.tuneDecodedCache(maximumSize: -1), throwsRangeError);
  });

  test(
    'PixaConfig applies Flutter decoded cache budget during configure',
    () async {
      final ImageCache cache = PaintingBinding.instance.imageCache;
      final int previousMaximumSize = cache.maximumSize;
      final int previousMaximumSizeBytes = cache.maximumSizeBytes;
      addTearDown(() {
        cache.maximumSize = previousMaximumSize;
        cache.maximumSizeBytes = previousMaximumSizeBytes;
      });

      await Pixa.configure(
        const PixaConfig(
          cacheRootPath: '',
          decodedCacheMaximumSize: 19,
          decodedCacheMaximumSizeBytes: 8192,
        ),
      );

      expect(cache.maximumSize, 19);
      expect(cache.maximumSizeBytes, 8192);
      expect(Pixa.config.decodedCacheMaximumSize, 19);
      expect(Pixa.config.decodedCacheMaximumSizeBytes, 8192);
    },
  );

  testWidgets(
    'Pixa.trimMemory clears Flutter decoded cache on critical pressure',
    (WidgetTester tester) async {
      final ImageCache cache = PaintingBinding.instance.imageCache;
      final int previousMaximumSize = cache.maximumSize;
      final int previousMaximumSizeBytes = cache.maximumSizeBytes;
      cache.clear();
      cache.clearLiveImages();
      addTearDown(() {
        cache.clear();
        cache.clearLiveImages();
        cache.maximumSize = previousMaximumSize;
        cache.maximumSizeBytes = previousMaximumSizeBytes;
      });
      final Directory cacheRoot = Directory.systemTemp.createTempSync(
        'pixa-trim-memory-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      await Pixa.configure(PixaConfig(cacheRootPath: cacheRoot.path));
      final ui.Image image =
          await tester.runAsync(() => createTestImage(width: 1, height: 1)) ??
          (throw StateError('Failed to create decoded cache test image.'));
      addTearDown(image.dispose);
      final Object cacheKey = Object();

      cache.putIfAbsent(
        cacheKey,
        () => OneFrameImageStreamCompleter(
          Future<ImageInfo>.value(ImageInfo(image: image.clone())),
        ),
      );
      await tester.pump();

      expect(cache.containsKey(cacheKey), isTrue);

      await Pixa.trimMemory(level: PixaMemoryTrimLevel.critical);

      expect(cache.containsKey(cacheKey), isFalse);
      expect(Pixa.decodedCacheStats().currentSize, 0);
    },
  );

  test('Pixa.configure rejects invalid runtime and decode budgets', () {
    expect(
      Pixa.configure(const PixaConfig(memoryCacheBytes: -1)),
      throwsRangeError,
    );
    expect(
      Pixa.configure(const PixaConfig(diskCacheBytes: -1)),
      throwsRangeError,
    );
    expect(
      Pixa.configure(const PixaConfig(networkConcurrency: 0)),
      throwsRangeError,
    );
    expect(
      Pixa.configure(const PixaConfig(decodeConcurrency: 0)),
      throwsRangeError,
    );
    expect(
      Pixa.configure(const PixaConfig(maxImageCompletionsPerFrame: 0)),
      throwsRangeError,
    );
    expect(
      Pixa.configure(const PixaConfig(maxQueuedRuntimeLoads: -1)),
      throwsRangeError,
    );
    expect(
      Pixa.configure(const PixaConfig(maxQueuedDecodes: -1)),
      throwsRangeError,
    );
    expect(
      Pixa.configure(const PixaConfig(decodedCacheMaximumSize: -1)),
      throwsRangeError,
    );
    expect(
      Pixa.configure(const PixaConfig(decodedCacheMaximumSizeBytes: -1)),
      throwsRangeError,
    );
  });

  test('PixaEvent carries timestamp and timeline duration', () {
    final PixaEvent event = PixaEvent(
      requestId: 42,
      stage: PixaStage.complete,
      name: 'request.complete',
      timestampMicros: 100,
      durationMicros: 25,
    );

    expect(event.timestampMicros, 100);
    expect(event.durationMicros, 25);
  });

  test('PixaEvent redacts sensitive request and attribute material', () {
    final PixaEvent event = PixaEvent(
      requestId: 7,
      stage: PixaStage.fetch,
      name: 'fetch.request',
      request: PixaRequest.network(
        'https://images.example.test/a.jpg?token=alpha&size=small',
        headers: const <String, String>{
          'Authorization': 'Bearer alpha',
          'Accept': 'image/webp',
        },
      ),
      attributes: const <String, Object?>{
        'message': 'Authorization=Bearer alpha token=alpha',
        'nested': <String, Object?>{
          'cookie': 'cookie=session-alpha',
          'safe': 'image/webp',
        },
      },
    );

    expect(event.request?.sourceLabel, isNot(contains('alpha')));
    expect(event.request?.headers['Authorization'], '<redacted>');
    expect(event.request?.headers['Accept'], 'image/webp');
    expect(event.attributes.toString(), isNot(contains('alpha')));
    expect(event.attributes.toString(), isNot(contains(r'$1')));
    expect(event.attributes.toString(), contains('image/webp'));
  });

  test('PixaObserverSamplingPolicy defaults to no sampling', () {
    const PixaObserverSamplingPolicy policy = PixaObserverSamplingPolicy.none;

    expect(policy.samplesProgress, isFalse);
    expect(policy.progressInterval, Duration.zero);
    expect(policy.progressSampleRate, 1);
  });

  test('PixaRedirectPolicy has value equality', () {
    const PixaRedirectPolicy defaultPolicy = PixaRedirectPolicy();
    const PixaRedirectPolicy strictPolicy = PixaRedirectPolicy(
      allowCrossHostRedirects: false,
    );

    expect(defaultPolicy, isNot(strictPolicy));
    expect(defaultPolicy.allowCrossHostRedirects, isTrue);
    expect(defaultPolicy.allowHttpsToHttp, isFalse);
  });

  test('PixaRequestLimits encodes runtime request as binary payload', () {
    final PixaRequest request = PixaRequest(
      source: PixaSource.bytes(Uint8List.fromList(<int>[0x47, 0x49, 0x46])),
      processors: const <String>['resize(width=64,height=64)'],
      limits: const PixaRequestLimits(
        maxAnimationFrames: 12,
        maxAnimationDuration: Duration(seconds: 3),
        maxProcessorOutputBytes: 4096,
      ),
    );

    final Uint8List payload = PixaRuntimeLoader.encodeRequest(request);

    expect(payload.take(4), <int>[0x50, 0x58, 0x52, 0x31]);
    expect(payload.first, isNot(0x7b));
    expect(payload.length, lessThan(320));
  });

  test(
    'PixaCacheKey computes primary and secondary hashes in runtime pair',
    () {
      final PixaCacheKey key = PixaCacheKey.fromParts(<Object?>['pixa']);

      expect(key.value, '36724fc925eb8ada155565d41195b594');
      expect(
        BigInt.from(key.materialHash).toUnsigned(64).toRadixString(16),
        '155565d41195b594',
      );
    },
  );

  test(
    'sensitive request material partitions cache key without leaking labels',
    () {
      final PixaRequest first = PixaRequest.network(
        'https://images.example.test/avatar.jpg?token=alpha',
        headers: const <String, String>{'Authorization': 'Bearer alpha'},
      );
      final PixaRequest second = PixaRequest.network(
        'https://images.example.test/avatar.jpg?token=bravo',
        headers: const <String, String>{'Authorization': 'Bearer bravo'},
      );

      expect(first.cacheKey, isNot(second.cacheKey));
      expect(first.encodedCacheKey, isNot(second.encodedCacheKey));
      expect(first.cacheKey.debugLabel, isNot(contains('alpha')));
      expect(second.cacheKey.debugLabel, isNot(contains('bravo')));
    },
  );

  test('PixaRequest equality follows stable cache key material', () {
    final PixaRequest first = PixaRequest.network(
      'https://images.example.test/a.jpg',
      targetSize: const PixaTargetSize(width: 64, height: 64),
    );
    final PixaRequest sameIdentity = PixaRequest.network(
      'https://images.example.test/a.jpg',
      targetSize: const PixaTargetSize(width: 64, height: 64),
    );
    final PixaRequest metadataOnly = first.copyWith(
      metadata: const <String, Object?>{'traceId': 'local-only'},
    );
    final PixaRequest differentVariant = first.copyWith(
      targetSize: const PixaTargetSize(width: 128, height: 128),
    );

    expect(first, sameIdentity);
    expect(first, metadataOnly);
    expect(first, isNot(differentVariant));
  });

  test('PixaRequest.copyWith updates limits and processor descriptors', () {
    final PixaRequest original = PixaRequest(
      source: PixaSource.network(
        Uri.parse('https://images.example.test/a.jpg'),
      ),
    );

    final PixaRequest changed = original.copyWith(
      limits: const PixaRequestLimits(maxAnimationFrames: 24),
      processors: const <String>['resize(width=64,height=64)'],
    );

    expect(changed.limits.maxAnimationFrames, 24);
    expect(changed.processors, <String>['resize(width=64,height=64)']);
    expect(changed.cacheKey, isNot(original.cacheKey));
  });

  test(
    'PixaRequest source helpers preserve advanced request policy fields',
    () {
      final Uint8List bytes = Uint8List.fromList(<int>[1, 2, 3]);
      final PixaRequest asset = PixaRequest.asset(
        'images/a.png',
        package: 'demo',
        cacheNamespace: 'assets',
        targetSize: const PixaTargetSize(width: 20, height: 30),
        scale: 2,
        fit: BoxFit.cover,
        processors: const <String>['grayscale()'],
        decoderOptions: const <String, Object?>{'mimeType': 'image/png'},
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithDart(),
        cachePolicy: const PixaCachePolicy(mode: PixaCacheMode.memoryOnly),
        priority: PixaPriority.high,
        retryPolicy: const PixaRetryPolicy.exponential(maxAttempts: 2),
        limits: const PixaRequestLimits(maxEncodedBytes: 128),
        metadata: const <String, Object?>{'trace': 'local'},
      );
      final PixaRequest memory = PixaRequest.memory('avatar', bytes);
      final PixaRequest rawBytes = PixaRequest.bytes(bytes, id: 'inline');
      final PixaRequest custom = PixaRequest.custom('inline-loader', () async {
        return bytes;
      });
      final PixaRequest runtimePlugin = PixaRequest.runtimePlugin(
        sourceKind: 'content',
        locator: 'content://media/private/image.png?token=alpha',
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithPlatform(),
      );

      expect(asset.source, isA<PixaAssetSource>());
      expect((asset.source as PixaAssetSource).package, 'demo');
      expect(asset.cacheNamespace, 'assets');
      expect(asset.targetSize, const PixaTargetSize(width: 20, height: 30));
      expect(asset.scale, 2);
      expect(asset.fit, BoxFit.cover);
      expect(asset.processors, <String>['grayscale()']);
      expect(asset.decoderOptions['mimeType'], 'image/png');
      expect(asset.pluginExecutionPolicy.dart, isTrue);
      expect(asset.cachePolicy.mode, PixaCacheMode.memoryOnly);
      expect(asset.priority, PixaPriority.high);
      expect(asset.retryPolicy.maxAttempts, 2);
      expect(asset.limits.maxEncodedBytes, 128);
      expect(asset.metadata['trace'], 'local');

      expect(memory.source, isA<PixaMemorySource>());
      expect(rawBytes.source, isA<PixaBytesSource>());
      expect(custom.source, isA<PixaCustomSource>());
      expect(runtimePlugin.source, isA<PixaRuntimePluginSource>());
      expect(
        runtimePlugin.encodedCacheKey.debugLabel,
        isNot(contains('alpha')),
      );
    },
  );

  test('PixaSourceSetCandidate helpers cover non-network source kinds', () {
    final PixaSourceSet set = PixaSourceSet(<PixaSourceSetCandidate>[
      PixaSourceSetCandidate.asset(
        'images/small.png',
        width: 400,
        package: 'demo',
        mimeType: 'image/png',
      ),
      PixaSourceSetCandidate.file(
        '/photos/large.jpg',
        width: 900,
        mimeType: 'image/jpeg',
      ),
      PixaSourceSetCandidate.runtimePlugin(
        sourceKind: 'content',
        locator: 'content://media/photo.webp?token=alpha',
        width: 1200,
        mimeType: 'image/webp',
      ),
    ]);

    final PixaSourceSetCandidate selected = set.select(
      logicalWidth: 300,
      devicePixelRatio: 2,
      acceptedMimeTypes: const <String>['image/webp', 'image/jpeg'],
    );

    expect(selected.source, isA<PixaRuntimePluginSource>());
    expect(selected.id, 'content:1200');
    expect(selected.source.cacheMaterial.toString(), isNot(contains('alpha')));
  });

  test(
    'PixaProvider and PixaImage expose custom and runtime plugin helpers',
    () {
      final Uint8List bytes = Uint8List.fromList(<int>[0x47, 0x49, 0x46]);
      final PixaProvider customProvider = PixaProvider.custom(
        'custom-avatar',
        () async => bytes,
        targetWidth: 64,
        targetHeight: 32,
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithDart(),
      );
      final PixaProvider runtimeProvider = PixaProvider.runtimePlugin(
        sourceKind: 'content',
        locator: 'content://media/private/image.png?token=alpha',
        targetWidth: 96,
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithPlatform(),
      );
      final PixaImage customImage = PixaImage.custom(
        'custom-avatar',
        () async => bytes,
        width: 64,
        height: 32,
        fit: BoxFit.cover,
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithDart(),
      );
      final PixaImage runtimeImage = PixaImage.runtimePlugin(
        sourceKind: 'content',
        locator: 'content://media/private/image.png?token=alpha',
        width: 96,
        height: 54,
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithPlatform(),
      );

      expect(customProvider.request.source, isA<PixaCustomSource>());
      expect(
        customProvider.request.targetSize,
        const PixaTargetSize(width: 64, height: 32),
      );
      expect(customProvider.request.pluginExecutionPolicy.dart, isTrue);
      expect(runtimeProvider.request.source, isA<PixaRuntimePluginSource>());
      expect(runtimeProvider.request.pluginExecutionPolicy.platform, isTrue);
      expect(
        runtimeProvider.request.encodedCacheKey.debugLabel,
        isNot(contains('alpha')),
      );

      expect(customImage.request.source, isA<PixaCustomSource>());
      expect(
        customImage.request.targetSize,
        const PixaTargetSize(width: 64, height: 32),
      );
      expect(customImage.fit, BoxFit.cover);
      expect(runtimeImage.request.source, isA<PixaRuntimePluginSource>());
      expect(
        runtimeImage.request.targetSize,
        const PixaTargetSize(width: 96, height: 54),
      );
      expect(
        runtimeImage.request.encodedCacheKey.debugLabel,
        isNot(contains('alpha')),
      );
    },
  );

  test('encoded cache key is shared across decode-size variants', () {
    final PixaRequest small = PixaRequest.network(
      'https://images.example.test/a.jpg',
      targetSize: const PixaTargetSize(width: 100, height: 100),
    );
    final PixaRequest large = PixaRequest.network(
      'https://images.example.test/a.jpg',
      targetSize: const PixaTargetSize(width: 500, height: 500),
    );

    expect(small.cacheKey, isNot(large.cacheKey));
    expect(small.encodedCacheKey, large.encodedCacheKey);
  });

  test('raw bytes source key uses full runtime content fingerprint', () {
    final Uint8List first = Uint8List.fromList(<int>[
      ...List<int>.filled(16, 7),
      1,
    ]);
    final Uint8List second = Uint8List.fromList(<int>[
      ...List<int>.filled(16, 7),
      2,
    ]);
    final PixaRequest firstRequest = PixaRequest(
      source: PixaSource.bytes(first),
    );
    final PixaRequest secondRequest = PixaRequest(
      source: PixaSource.bytes(second),
    );

    expect(firstRequest.encodedCacheKey, isNot(secondRequest.encodedCacheKey));
  });

  test('EXIF thumbnail source is keyed separately from full file source', () {
    final PixaRequest full = PixaRequest(
      source: PixaSource.file('/photos/private/full.jpg'),
    );
    final PixaRequest thumbnail = PixaRequest.exifThumbnail(
      '/photos/private/full.jpg',
    );

    expect(thumbnail.source.safeLabel, 'exif-thumbnail:full.jpg');
    expect(thumbnail.encodedCacheKey, isNot(full.encodedCacheKey));
    expect(thumbnail.cacheKey.debugLabel, contains('exif-thumbnail:full.jpg'));
  });

  test(
    'video frame source keys timestamp and backend without leaking locator secrets',
    () {
      final PixaRequest first = PixaRequest.videoFrame(
        'https://media.example.test/private/movie.mp4?token=alpha',
        timestamp: const Duration(milliseconds: 1500),
        frameSelection: PixaVideoFrameSelection.nearest,
        backend: 'platform',
        targetSize: const PixaTargetSize(width: 160, height: 90),
        processors: const <String>['resize(width=160,height=90)'],
        cachePolicy: const PixaCachePolicy(privateDiskCache: true),
      );
      final PixaRequest sameEncodedDifferentTarget = PixaRequest.videoFrame(
        'https://media.example.test/private/movie.mp4?token=alpha',
        timestamp: const Duration(milliseconds: 1500),
        frameSelection: PixaVideoFrameSelection.nearest,
        backend: 'platform',
        targetSize: const PixaTargetSize(width: 320, height: 180),
        cachePolicy: const PixaCachePolicy(privateDiskCache: true),
      );
      final PixaRequest differentTimestamp = PixaRequest.videoFrame(
        'https://media.example.test/private/movie.mp4?token=alpha',
        timestamp: const Duration(milliseconds: 1501),
        frameSelection: PixaVideoFrameSelection.nearest,
        backend: 'platform',
        cachePolicy: const PixaCachePolicy(privateDiskCache: true),
      );
      final PixaRequest differentMode = PixaRequest.videoFrame(
        'https://media.example.test/private/movie.mp4?token=alpha',
        timestamp: const Duration(milliseconds: 1500),
        frameSelection: PixaVideoFrameSelection.exact,
        backend: 'platform',
        cachePolicy: const PixaCachePolicy(privateDiskCache: true),
      );
      final PixaRequest differentBackend = PixaRequest.videoFrame(
        'https://media.example.test/private/movie.mp4?token=alpha',
        timestamp: const Duration(milliseconds: 1500),
        frameSelection: PixaVideoFrameSelection.nearest,
        backend: 'native-codec',
        cachePolicy: const PixaCachePolicy(privateDiskCache: true),
      );
      final PixaRequest publicCachePolicy = PixaRequest.videoFrame(
        'https://media.example.test/private/movie.mp4?token=alpha',
        timestamp: const Duration(milliseconds: 1500),
        frameSelection: PixaVideoFrameSelection.nearest,
        backend: 'platform',
        cachePolicy: const PixaCachePolicy(),
      );

      expect(first.cacheKey, isNot(sameEncodedDifferentTarget.cacheKey));
      expect(first.encodedCacheKey, sameEncodedDifferentTarget.encodedCacheKey);
      expect(first.encodedCacheKey, isNot(differentTimestamp.encodedCacheKey));
      expect(first.encodedCacheKey, isNot(differentMode.encodedCacheKey));
      expect(first.encodedCacheKey, isNot(differentBackend.encodedCacheKey));
      expect(first.encodedCacheKey, isNot(publicCachePolicy.encodedCacheKey));
      expect(first.source.safeLabel, 'video-frame:movie.mp4@1500000us');
      expect(first.cacheKey.debugLabel, isNot(contains('alpha')));
      expect(first.source.cacheMaterial.toString(), isNot(contains('alpha')));
    },
  );

  test('video frame source rejects negative timestamps', () {
    expect(
      () => PixaSource.videoFrame(
        'file:///movie.mp4',
        timestamp: const Duration(microseconds: -1),
      ),
      throwsArgumentError,
    );
    expect(
      () => PixaVideoFrameOptions(timestamp: const Duration(microseconds: -1)),
      throwsArgumentError,
    );
  });

  test('decoder options separate final key while sharing encoded key', () {
    final PixaRequest first = PixaRequest.network(
      'https://images.example.test/a.jpg',
      decoderOptions: const <String, Object?>{
        'colorSpace': 'srgb',
        'allowHardware': true,
      },
    );
    final PixaRequest sameMaterialDifferentOrder = PixaRequest.network(
      'https://images.example.test/a.jpg',
      decoderOptions: const <String, Object?>{
        'allowHardware': true,
        'colorSpace': 'srgb',
      },
    );
    final PixaRequest different = first.copyWith(
      decoderOptions: const <String, Object?>{
        'colorSpace': 'display-p3',
        'allowHardware': true,
      },
    );

    expect(first.cacheKey, sameMaterialDifferentOrder.cacheKey);
    expect(first.cacheKey, isNot(different.cacheKey));
    expect(first.encodedCacheKey, different.encodedCacheKey);
  });

  test('runtime progress drain decodes binary payload', () {
    final Uint8List payload = _binaryProgressPayload();

    final PixaRuntimeProgressDrain drain = decodeRuntimeProgressDrainForTest(
      payload,
    );

    expect(drain.droppedEvents, 2);
    expect(drain.events, hasLength(1));
    expect(drain.events.single.stage, 'fetch');
    expect(drain.events.single.name, 'fetch.progress');
    expect(drain.events.single.receivedBytes, 10);
    expect(drain.events.single.expectedBytes, 20);
    expect(drain.events.single.message, 'chunk');
    expect(drain.events.single.timestampMs, 1234);
  });

  test('runtime progress drain rejects unknown binary fields', () {
    final PixaRuntimeProgressDrain badStage = decodeRuntimeProgressDrainForTest(
      _binaryProgressPayload(stageCode: 99),
    );
    final PixaRuntimeProgressDrain badFlags = decodeRuntimeProgressDrainForTest(
      _binaryProgressPayload(flags: 0x10),
    );

    expect(badStage.events, isEmpty);
    expect(badFlags.events, isEmpty);
  });

  test('runtime cache stats decode binary payload', () {
    final Uint8List payload = _binaryCacheStatsPayload();

    final PixaCacheStats stats = decodeRuntimeCacheStatsForTest(payload);

    expect(stats.memoryEntries, 1);
    expect(stats.memoryBytes, 2);
    expect(stats.memoryHits, 3);
    expect(stats.diskWrites, 7);
    expect(stats.diskCorruptionRecoveries, 8);
    expect(stats.staleRevalidatesInFlight, 14);
    expect(stats.processedMemoryEntries, 15);
    expect(stats.processedMemoryBytes, 16);
    expect(stats.processedMemoryHits, 17);
    expect(stats.processedMemoryMisses, 18);
    expect(stats.processedMemoryEvictions, 19);
    expect(stats.processedDiskHits, 20);
    expect(stats.processedDiskMisses, 21);
    expect(stats.processedDiskStaleHits, 22);
    expect(stats.processedDiskWrites, 23);
    expect(stats.processedDiskCorruptionRecoveries, 24);
    expect(stats.ownedBufferHandlesCreated, 25);
    expect(stats.progressEventsDrained, 32);
    expect(stats.progressPreviewBytesRetained, 33);
    expect(stats.progressPreviewPayloadsDropped, 34);
    expect(stats.progressPreviewBytesDropped, 35);
  });

  test('runtime plugin registry stats decode binary payload', () {
    final PixaRuntimePluginRegistryStats stats =
        PixaRuntimePluginRegistryStats.decode(_binaryPluginStatsPayload());

    expect(stats.modules, 2);
    expect(stats.builtInModules, 2);
    expect(stats.hostLinkedModules, 3);
    expect(stats.assetModules, 4);
    expect(stats.linkableModules, 5);
    expect(stats.fetchers, 6);
    expect(stats.videoFrameFetchers, 7);
    expect(stats.videoFrameEncodedOutputFetchers, 8);
    expect(stats.videoFrameSourceKinds, <String>[
      'video-frame:mjpeg',
      'video-frame:platform',
    ]);
    expect(stats.videoFrameOutputMimeTypes, <String>[
      'image/jpeg',
      'image/png',
    ]);
    expect(stats.decoders, 9);
    expect(stats.processors, 10);
    expect(stats.cacheStores, 11);
    expect(stats.canUseSingleHostBinary, isFalse);
    expect(stats.moduleSnapshots, hasLength(2));
    expect(stats.moduleSnapshots, isA<List<PixaRuntimePluginModuleSnapshot>>());
    expect(stats.moduleSnapshots.first.moduleId, 'alpha.processor');
    expect(
      stats.moduleSnapshots.first.deployment,
      PixaRuntimePluginDeployment.builtInHostModule,
    );
    expect(stats.moduleSnapshots.first.entrypointSymbol, isNull);
    expect(stats.moduleSnapshots.first.processorOperations, <String>[
      'resize',
      'tile:jpeg',
    ]);
    expect(stats.moduleSnapshots.last.moduleId, 'zeta.decoder');
    expect(
      stats.moduleSnapshots.last.deployment,
      PixaRuntimePluginDeployment.hostLinkedPluginModule,
    );
    expect(stats.moduleSnapshots.last.entrypointSymbol, 'pixa_zeta_init');
    expect(stats.moduleSnapshots.last.processorOperations, isEmpty);
    expect(stats.moduleById('zeta.decoder'), same(stats.moduleSnapshots.last));
    expect(stats.moduleById('missing.module'), isNull);
    expect(
      () => stats.moduleSnapshots.first.processorOperations.add('blur'),
      throwsUnsupportedError,
    );
    expect(
      () => stats.moduleSnapshots.add(stats.moduleSnapshots.first),
      throwsUnsupportedError,
    );
  });

  test('runtime plugin registry stats reject obsolete PXM1 payload', () {
    final Uint8List payload = _binaryPluginStatsPayload()..[3] = 0x31;

    expect(
      () => PixaRuntimePluginRegistryStats.decode(payload),
      throwsFormatException,
    );
  });

  test('runtime plugin registry stats reject inconsistent module count', () {
    final Uint8List payload = _binaryPluginStatsPayload(reportedModules: 1);

    expect(
      () => PixaRuntimePluginRegistryStats.decode(payload),
      throwsFormatException,
    );
  });

  test('runtime plugin module ids follow Rust UTF-8 byte order', () {
    final List<String> moduleIds = <String>[
      'module.\uE000',
      'module.\u{10000}',
    ];

    final PixaRuntimePluginRegistryStats stats =
        PixaRuntimePluginRegistryStats.decode(
          _binaryPluginStatsPayload(moduleIds: moduleIds),
        );

    expect(
      stats.moduleSnapshots.map(
        (PixaRuntimePluginModuleSnapshot module) => module.moduleId,
      ),
      moduleIds,
    );
  });

  test('runtime plugin module ids reject UTF-8 byte order reversal', () {
    expect(
      () => PixaRuntimePluginRegistryStats.decode(
        _binaryPluginStatsPayload(
          moduleIds: <String>['module.\u{10000}', 'module.\uE000'],
        ),
      ),
      throwsFormatException,
    );
  });

  test('runtime plugin processor operations reject out-of-order routes', () {
    expect(
      () => PixaRuntimePluginRegistryStats.decode(
        _binaryPluginStatsPayload(
          firstProcessorOperations: <String>['tile:jpeg', 'resize'],
        ),
      ),
      throwsFormatException,
    );
  });

  test('runtime plugin processor operations reject duplicate routes', () {
    expect(
      () => PixaRuntimePluginRegistryStats.decode(
        _binaryPluginStatsPayload(
          firstProcessorOperations: <String>['resize', 'resize'],
        ),
      ),
      throwsFormatException,
    );
  });

  test('runtime plugin module rejects invalid deployment tag', () {
    expect(
      () => PixaRuntimePluginRegistryStats.decode(
        _binaryPluginStatsPayload(firstDeploymentTag: 4),
      ),
      throwsFormatException,
    );
  });

  test('runtime plugin module rejects invalid optional string tag', () {
    expect(
      () => PixaRuntimePluginRegistryStats.decode(
        _binaryPluginStatsPayload(firstEntrypointTag: 2),
      ),
      throwsFormatException,
    );
  });

  test('runtime plugin diagnostics reject payload over one MiB', () {
    final Uint8List validPayload = _binaryPluginStatsPayload();
    final Uint8List oversizedPayload = Uint8List(1024 * 1024 + 1)
      ..setRange(0, validPayload.length, validPayload);

    expect(
      () => PixaRuntimePluginRegistryStats.decode(oversizedPayload),
      _throwsFormatExceptionContaining('PXM2 payload exceeds byte limit'),
    );
  });

  test('runtime plugin diagnostics reject oversized reported module count', () {
    expect(
      () => PixaRuntimePluginRegistryStats.decode(
        _binaryPluginStatsPayload(reportedModules: 1025),
      ),
      _throwsFormatExceptionContaining('PXM2 module count exceeds item limit'),
    );
  });

  test('runtime plugin diagnostics reject oversized module list count', () {
    expect(
      () => PixaRuntimePluginRegistryStats.decode(
        _binaryPluginStatsPayload(encodedModuleCount: 1025),
      ),
      _throwsFormatExceptionContaining('PXM2 module count exceeds item limit'),
    );
  });

  test('runtime plugin diagnostics reject oversized UTF-8 string', () {
    expect(
      () => PixaRuntimePluginRegistryStats.decode(
        _binaryPluginStatsPayload(
          moduleIds: <String>[_asciiString(16 * 1024 + 1), 'zeta.decoder'],
        ),
      ),
      _throwsFormatExceptionContaining('string exceeds byte limit'),
    );
  });

  test('runtime plugin diagnostics reject oversized processor route list', () {
    expect(
      () => PixaRuntimePluginRegistryStats.decode(
        _binaryPluginStatsPayload(encodedFirstProcessorOperationCount: 1025),
      ),
      _throwsFormatExceptionContaining('PXM2 string list exceeds item limit'),
    );
  });

  test('runtime failure decodes binary payload', () {
    final Uint8List payload = _binaryFailurePayload();

    final PixaFailure failure = decodeRuntimeFailureForTest(payload);

    expect(failure.stage, PixaStage.fetch);
    expect(failure.retryability, PixaRetryability.retryable);
    expect(failure.safeMessage, 'network timeout');
  });

  test('runtime failure rejects unknown binary fields', () {
    final PixaFailure badStage = decodeRuntimeFailureForTest(
      _binaryFailurePayload(stageCode: 99),
    );
    final PixaFailure badRetry = decodeRuntimeFailureForTest(
      _binaryFailurePayload(retryableCode: 2),
    );

    expect(badStage.retryability, PixaRetryability.unknown);
    expect(badStage.safeMessage, contains('invalid error payload'));
    expect(badRetry.retryability, PixaRetryability.unknown);
    expect(badRetry.safeMessage, contains('invalid error payload'));
  });
}

Uint8List _binaryProgressPayload({int stageCode = 2, int flags = 0x07}) {
  final BytesBuilder builder = BytesBuilder(copy: false);
  builder.add(<int>[0x50, 0x58, 0x50, 0x31]);
  _addUint64(builder, 2);
  _addUint32(builder, 1);
  builder.add(<int>[stageCode]);
  _addString(builder, 'fetch.progress');
  builder.add(<int>[flags]);
  _addUint64(builder, 10);
  _addUint64(builder, 20);
  _addInt64(builder, 1234);
  _addString(builder, 'chunk');
  return builder.takeBytes();
}

Uint8List _binaryCacheStatsPayload() {
  final BytesBuilder builder = BytesBuilder(copy: false);
  builder.add(<int>[0x50, 0x58, 0x53, 0x31]);
  for (int value = 1; value <= 35; value++) {
    _addUint64(builder, value);
  }
  return builder.takeBytes();
}

Uint8List _binaryPluginStatsPayload({
  int? reportedModules,
  List<String> moduleIds = const <String>['alpha.processor', 'zeta.decoder'],
  List<String> firstProcessorOperations = const <String>['resize', 'tile:jpeg'],
  int firstDeploymentTag = 0,
  int firstEntrypointTag = 0,
  int? encodedModuleCount,
  int? encodedFirstProcessorOperationCount,
}) {
  if (moduleIds.length != 2) {
    throw ArgumentError.value(moduleIds, 'moduleIds', 'must contain two ids');
  }
  final BytesBuilder builder = BytesBuilder(copy: false);
  builder.add(<int>[0x50, 0x58, 0x4d, 0x32]);
  for (final int value in <int>[
    reportedModules ?? moduleIds.length,
    2,
    3,
    4,
    5,
    6,
    7,
    8,
    9,
    10,
    11,
  ]) {
    _addUint64(builder, value);
  }
  _addUint32(builder, 2);
  _addString(builder, 'video-frame:mjpeg');
  _addString(builder, 'video-frame:platform');
  _addUint32(builder, 2);
  _addString(builder, 'image/jpeg');
  _addString(builder, 'image/png');
  _addUint32(builder, encodedModuleCount ?? moduleIds.length);
  _addString(builder, moduleIds.first);
  builder.addByte(firstDeploymentTag);
  builder.addByte(firstEntrypointTag);
  if (firstEntrypointTag == 1) {
    _addString(builder, 'pixa_alpha_init');
  }
  _addUint32(
    builder,
    encodedFirstProcessorOperationCount ?? firstProcessorOperations.length,
  );
  for (final String operation in firstProcessorOperations) {
    _addString(builder, operation);
  }
  _addString(builder, moduleIds.last);
  builder.addByte(1);
  builder.addByte(1);
  _addString(builder, 'pixa_zeta_init');
  _addUint32(builder, 0);
  return builder.takeBytes();
}

Uint8List _binaryFailurePayload({int stageCode = 2, int retryableCode = 1}) {
  final BytesBuilder builder = BytesBuilder(copy: false);
  builder.add(<int>[0x50, 0x58, 0x45, 0x31]);
  builder.add(<int>[stageCode, retryableCode]);
  _addString(builder, 'network timeout');
  return builder.takeBytes();
}

void _addUint32(BytesBuilder builder, int value) {
  final ByteData data = ByteData(4)..setUint32(0, value, Endian.little);
  builder.add(data.buffer.asUint8List());
}

void _addUint64(BytesBuilder builder, int value) {
  final ByteData data = ByteData(8)..setUint64(0, value, Endian.little);
  builder.add(data.buffer.asUint8List());
}

void _addInt64(BytesBuilder builder, int value) {
  final ByteData data = ByteData(8)..setInt64(0, value, Endian.little);
  builder.add(data.buffer.asUint8List());
}

void _addString(BytesBuilder builder, String value) {
  final Uint8List bytes = Uint8List.fromList(utf8.encode(value));
  _addUint32(builder, bytes.length);
  builder.add(bytes);
}

String _asciiString(int length) {
  return String.fromCharCodes(List<int>.filled(length, 0x61));
}

Matcher _throwsFormatExceptionContaining(String message) {
  return throwsA(
    isA<FormatException>().having(
      (FormatException error) => error.message.toString(),
      'message',
      contains(message),
    ),
  );
}
