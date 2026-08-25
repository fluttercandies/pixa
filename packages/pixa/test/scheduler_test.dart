import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixa/pixa.dart';
import 'package:pixa/pixa_plugins.dart';
import 'package:pixa/src/runtime/runtime_disk_cache.dart';
import 'package:pixa/src/runtime/runtime_memory_cache.dart';

void main() {
  test('pipeline does not create a progress timer without consumers', () async {
    var periodicTimerCreations = 0;
    final ZoneSpecification zoneSpecification = ZoneSpecification(
      createPeriodicTimer:
          (
            Zone self,
            ZoneDelegate parent,
            Zone zone,
            Duration duration,
            void Function(Timer) callback,
          ) {
            periodicTimerCreations += 1;
            return parent.createPeriodicTimer(zone, duration, callback);
          },
    );

    await runZoned(() async {
      final PixaPipeline pipeline = PixaPipeline(cacheRootPath: '');
      final PixaPipelineLoad load = await pipeline.load(
        PixaRequest.bytes(
          _minimalGif(),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      load.dispose();
    }, zoneSpecification: zoneSpecification);

    expect(periodicTimerCreations, 0);
  });

  test(
    'pipeline shares one progress timer across concurrent consumers',
    () async {
      final Uint8List bytes = _minimalGif();
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      final Completer<void> requestsStarted = Completer<void>();
      var started = 0;
      unawaited(
        server.forEach((HttpRequest request) async {
          started += 1;
          if (started == 2 && !requestsStarted.isCompleted) {
            requestsStarted.complete();
          }
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('image', 'gif')
            ..headers.contentLength = bytes.length
            ..add(bytes.sublist(0, 3));
          await request.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 200));
          request.response
            ..add(bytes.sublist(3))
            ..close();
        }),
      );

      var progressTimerCreations = 0;
      final ZoneSpecification zoneSpecification = ZoneSpecification(
        createPeriodicTimer:
            (
              Zone self,
              ZoneDelegate parent,
              Zone zone,
              Duration duration,
              void Function(Timer) callback,
            ) {
              if (duration == const Duration(milliseconds: 50)) {
                progressTimerCreations += 1;
              }
              return parent.createPeriodicTimer(zone, duration, callback);
            },
      );

      await runZoned(() async {
        final PixaPipeline pipeline = PixaPipeline(cacheRootPath: '');
        final String origin =
            'http://${InternetAddress.loopbackIPv4.address}:${server.port}';
        final PixaPipelineHandle first = pipeline.startLoad(
          PixaRequest.network(
            '$origin/first.gif',
            cachePolicy: const PixaCachePolicy.noStore(),
          ),
          onProgress: (_) {},
        );
        final PixaPipelineHandle second = pipeline.startLoad(
          PixaRequest.network(
            '$origin/second.gif',
            cachePolicy: const PixaCachePolicy.noStore(),
          ),
          onProgress: (_) {},
        );
        await requestsStarted.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 100));

        expect(progressTimerCreations, 1);

        final List<PixaPipelineLoad> loads = await Future.wait(
          <Future<PixaPipelineLoad>>[first.future, second.future],
        );
        for (final PixaPipelineLoad load in loads) {
          load.dispose();
        }
      }, zoneSpecification: zoneSpecification);
    },
  );

  test(
    'coalesced progress consumers share one timer and both receive events',
    () async {
      final Uint8List bytes = _minimalGif();
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      final Completer<void> requestStarted = Completer<void>();
      unawaited(
        server.forEach((HttpRequest request) async {
          if (!requestStarted.isCompleted) {
            requestStarted.complete();
          }
          try {
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType('image', 'gif')
              ..headers.contentLength = bytes.length
              ..add(bytes.sublist(0, 3));
            await request.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 200));
            request.response
              ..add(bytes.sublist(3))
              ..close();
          } on Object {
            // The request may be cancelled after the first progress chunk.
          }
        }),
      );

      var progressTimerCreations = 0;
      final ZoneSpecification zoneSpecification = ZoneSpecification(
        createPeriodicTimer:
            (
              Zone self,
              ZoneDelegate parent,
              Zone zone,
              Duration duration,
              void Function(Timer) callback,
            ) {
              if (duration == const Duration(milliseconds: 50)) {
                progressTimerCreations += 1;
              }
              return parent.createPeriodicTimer(zone, duration, callback);
            },
      );

      await runZoned(() async {
        final PixaPipeline pipeline = PixaPipeline(cacheRootPath: '');
        final PixaRequest request = PixaRequest.network(
          'http://${InternetAddress.loopbackIPv4.address}:${server.port}/image.gif',
          cachePolicy: const PixaCachePolicy.noStore(),
        );
        final List<PixaProgress> firstProgress = <PixaProgress>[];
        final List<PixaProgress> secondProgress = <PixaProgress>[];
        final PixaPipelineHandle first = pipeline.startLoad(
          request,
          onProgress: firstProgress.add,
        );
        await requestStarted.future.timeout(const Duration(seconds: 5));
        final PixaPipelineHandle second = pipeline.startLoad(
          request,
          onProgress: secondProgress.add,
        );

        final List<PixaPipelineLoad> loads = await Future.wait(
          <Future<PixaPipelineLoad>>[first.future, second.future],
        );
        for (final PixaPipelineLoad load in loads) {
          load.dispose();
        }

        expect(progressTimerCreations, 1);
        expect(firstProgress, isNotEmpty);
        expect(secondProgress, isNotEmpty);
      }, zoneSpecification: zoneSpecification);
    },
  );

  test('cancelling the last progress consumer stops the shared timer', () async {
    final Uint8List bytes = _minimalGif();
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    final Completer<void> firstStarted = Completer<void>();
    final Completer<void> secondStarted = Completer<void>();
    var requestCount = 0;
    unawaited(
      server.forEach((HttpRequest request) async {
        requestCount += 1;
        if (requestCount == 1) {
          firstStarted.complete();
        } else if (requestCount == 2) {
          secondStarted.complete();
        }
        try {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('image', 'gif')
            ..headers.contentLength = bytes.length
            ..add(bytes.sublist(0, 3));
          await request.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 300));
          request.response
            ..add(bytes.sublist(3))
            ..close();
        } on Object {
          // The first request is expected to close when its last consumer cancels.
        }
      }),
    );

    var progressTimerCreations = 0;
    final ZoneSpecification zoneSpecification = ZoneSpecification(
      createPeriodicTimer:
          (
            Zone self,
            ZoneDelegate parent,
            Zone zone,
            Duration duration,
            void Function(Timer) callback,
          ) {
            if (duration == const Duration(milliseconds: 50)) {
              progressTimerCreations += 1;
            }
            return parent.createPeriodicTimer(zone, duration, callback);
          },
    );

    await runZoned(() async {
      final PixaPipeline pipeline = PixaPipeline(cacheRootPath: '');
      final String origin =
          'http://${InternetAddress.loopbackIPv4.address}:${server.port}';
      final PixaPipelineHandle first = pipeline.startLoad(
        PixaRequest.network(
          '$origin/first.gif',
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
        onProgress: (_) {},
      );
      await firstStarted.future.timeout(const Duration(seconds: 5));
      expect(progressTimerCreations, 1);
      unawaited(
        first.future.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      );
      first.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final PixaPipelineHandle second = pipeline.startLoad(
        PixaRequest.network(
          '$origin/second.gif',
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
        onProgress: (_) {},
      );
      await secondStarted.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(progressTimerCreations, 2);

      final PixaPipelineLoad load = await second.future;
      load.dispose();
    }, zoneSpecification: zoneSpecification);
  });

  test(
    'pipeline does not drain runtime progress without listeners or observers',
    () async {
      final PixaPipeline pipeline = PixaPipeline(cacheRootPath: '');
      final int before = pipeline.schedulerStats().runtimeProgressEvents;
      final int emittedBefore =
          PixaRuntimeMemoryCache.stats().progressEventsEmitted;

      final PixaPipelineLoad load = await pipeline.load(
        PixaRequest.bytes(
          _minimalGif(),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      load.dispose();

      expect(pipeline.schedulerStats().runtimeProgressEvents, before);
      expect(
        PixaRuntimeMemoryCache.stats().progressEventsEmitted,
        emittedBefore,
      );
    },
  );

  test(
    'pipeline preserves runtime progress for configured observers',
    () async {
      final List<PixaEvent> events = <PixaEvent>[];
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        observers: <PixaObserver>[PixaCallbackObserver(events.add)],
      );

      final PixaPipelineLoad load = await pipeline.load(
        PixaRequest.bytes(
          _minimalGif(),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      load.dispose();

      expect(pipeline.schedulerStats().runtimeProgressEvents, isPositive);
      expect(events.any((PixaEvent event) => event.progress != null), isTrue);
    },
  );

  test(
    'late coalesced progress listener drains the existing runtime session',
    () async {
      final Uint8List bytes = _minimalGif();
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      final Completer<void> requestStarted = Completer<void>();
      unawaited(
        server.forEach((HttpRequest request) async {
          if (!requestStarted.isCompleted) {
            requestStarted.complete();
          }
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('image', 'gif')
            ..headers.contentLength = bytes.length
            ..add(bytes.sublist(0, 3));
          await request.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 200));
          request.response.add(bytes.sublist(3));
          await request.response.close();
        }),
      );
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        maxConcurrentRuntimeLoads: 1,
      );
      final PixaRequest request = PixaRequest.network(
        'http://${InternetAddress.loopbackIPv4.address}:${server.port}/image.gif',
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      final PixaPipelineHandle first = pipeline.startLoad(request);
      await requestStarted.future.timeout(const Duration(seconds: 5));
      final List<PixaProgress> progress = <PixaProgress>[];
      final PixaPipelineHandle second = pipeline.startLoad(
        request,
        onProgress: progress.add,
      );

      final List<PixaPipelineLoad> loads = await Future.wait<PixaPipelineLoad>(
        <Future<PixaPipelineLoad>>[first.future, second.future],
      );
      for (final PixaPipelineLoad load in loads) {
        load.dispose();
      }

      expect(pipeline.schedulerStats().totalCoalesced, 1);
      expect(progress, isNotEmpty);
    },
  );

  test('pipeline preserves inferred MIME type for runtime bytes', () async {
    final PixaPipeline pipeline = PixaPipeline(cacheRootPath: '');

    final PixaPipelineLoad load = await pipeline.load(
      PixaRequest.bytes(
        _minimalGif(),
        cachePolicy: const PixaCachePolicy.noStore(),
      ),
    );

    try {
      expect(load.mimeType, 'image/gif');
    } finally {
      load.dispose();
    }
  });

  test(
    'priority bucket scheduler starts immediate work before thousands of low requests',
    () async {
      final Completer<Uint8List> blockerBytes = Completer<Uint8List>();
      final Completer<String> secondStarted = Completer<String>();
      var startEvents = 0;
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        maxConcurrentRuntimeLoads: 1,
        observers: <PixaObserver>[
          PixaCallbackObserver((PixaEvent event) {
            if (event.name != 'scheduler.start') {
              return;
            }
            startEvents++;
            if (startEvents == 2 && !secondStarted.isCompleted) {
              secondStarted.complete(event.request!.sourceLabel);
            }
          }),
        ],
      );

      final PixaPipelineHandle blockerHandle = pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom('blocker', () => blockerBytes.future),
          cachePolicy: const PixaCachePolicy.noStore(),
          priority: PixaPriority.low,
        ),
      );
      final List<PixaPipelineHandle> lowHandles = <PixaPipelineHandle>[
        for (int index = 0; index < 1200; index++)
          pipeline.startLoad(
            PixaRequest(
              source: PixaSource.custom(
                'low-$index',
                () async => _minimalGif(),
              ),
              cachePolicy: const PixaCachePolicy.noStore(),
              priority: PixaPriority.low,
            ),
          ),
      ];
      final PixaPipelineHandle urgentHandle = pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom('urgent', () async => _minimalGif()),
          cachePolicy: const PixaCachePolicy.noStore(),
          priority: PixaPriority.immediate,
        ),
      );

      blockerBytes.complete(_minimalGif());
      final String started = await secondStarted.future.timeout(
        const Duration(seconds: 5),
      );

      expect(started, 'custom:urgent');

      urgentHandle.cancel();
      for (final PixaPipelineHandle handle in lowHandles) {
        handle.cancel();
      }
      await Future.wait<void>(
        <PixaPipelineHandle>[
          blockerHandle,
          urgentHandle,
          ...lowHandles,
        ].map(_drainHandle),
      );
    },
  );

  test('scheduler lazily skips thousands of cancelled queued loads', () async {
    final Completer<Uint8List> blockerBytes = Completer<Uint8List>();
    final Completer<String> secondStarted = Completer<String>();
    var startEvents = 0;
    var cancelledLoaderCalls = 0;
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
      observers: <PixaObserver>[
        PixaCallbackObserver((PixaEvent event) {
          if (event.name != 'scheduler.start') {
            return;
          }
          startEvents++;
          if (startEvents == 2 && !secondStarted.isCompleted) {
            secondStarted.complete(event.request!.sourceLabel);
          }
        }),
      ],
    );

    final PixaPipelineHandle blockerHandle = pipeline.startLoad(
      PixaRequest(
        source: PixaSource.custom('blocker', () => blockerBytes.future),
        cachePolicy: const PixaCachePolicy.noStore(),
        priority: PixaPriority.low,
      ),
    );
    final List<PixaPipelineHandle> cancelledHandles = <PixaPipelineHandle>[
      for (int index = 0; index < 1200; index++)
        pipeline.startLoad(
          PixaRequest(
            source: PixaSource.custom('cancelled-$index', () async {
              cancelledLoaderCalls++;
              return _minimalGif();
            }),
            cachePolicy: const PixaCachePolicy.noStore(),
            priority: PixaPriority.low,
          ),
        ),
    ];
    final List<Future<void>> cancelledDrains = cancelledHandles
        .map(_drainHandle)
        .toList();
    for (final PixaPipelineHandle handle in cancelledHandles) {
      handle.cancel();
    }
    final PixaPipelineHandle urgentHandle = pipeline.startLoad(
      PixaRequest(
        source: PixaSource.custom('urgent', () async => _minimalGif()),
        cachePolicy: const PixaCachePolicy.noStore(),
        priority: PixaPriority.immediate,
      ),
    );

    blockerBytes.complete(_minimalGif());
    final String started = await secondStarted.future.timeout(
      const Duration(seconds: 5),
    );

    expect(started, 'custom:urgent');
    expect(cancelledLoaderCalls, 0);

    await Future.wait<void>(<Future<void>>[
      _drainHandle(blockerHandle),
      _drainHandle(urgentHandle),
      ...cancelledDrains,
    ]);
  });

  test(
    'scheduler rejects low priority work when queued load budget is full',
    () async {
      final Completer<Uint8List> blockerBytes = Completer<Uint8List>();
      final List<PixaEvent> events = <PixaEvent>[];
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        maxConcurrentRuntimeLoads: 1,
        maxQueuedRuntimeLoads: 1,
        observers: <PixaObserver>[PixaCallbackObserver(events.add)],
      );

      final PixaPipelineHandle blockerHandle = pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom('blocker', () => blockerBytes.future),
          cachePolicy: const PixaCachePolicy.noStore(),
          priority: PixaPriority.low,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      final PixaPipelineHandle queuedHandle = pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom('queued', () async => _minimalGif()),
          cachePolicy: const PixaCachePolicy.noStore(),
          priority: PixaPriority.low,
        ),
      );
      final PixaPipelineHandle rejectedHandle = pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom('rejected', () async => _minimalGif()),
          cachePolicy: const PixaCachePolicy.noStore(),
          priority: PixaPriority.low,
        ),
      );

      final Object rejected = await rejectedHandle.future.then<Object>(
        (_) =>
            fail('full low-priority queue should reject new low-priority work'),
        onError: (Object error) => error,
      );

      expect(rejected, isA<PixaFailure>());
      final PixaFailure failure = rejected as PixaFailure;
      expect(failure.stage, PixaStage.request);
      expect(failure.safeMessage, contains('queue is full'));
      expect(pipeline.schedulerStats().queueDepth, 1);
      expect(pipeline.schedulerStats().totalBackpressureDropped, 1);
      expect(
        events.any(
          (PixaEvent event) => event.name == 'scheduler.backpressureReject',
        ),
        isTrue,
      );

      blockerBytes.complete(_minimalGif());
      final PixaPipelineLoad blockerLoad = await blockerHandle.future;
      final PixaPipelineLoad queuedLoad = await queuedHandle.future;
      blockerLoad.dispose();
      queuedLoad.dispose();
    },
  );

  test(
    'scheduler sheds queued low priority work for urgent visible load',
    () async {
      final Completer<Uint8List> blockerBytes = Completer<Uint8List>();
      final Completer<String> secondStarted = Completer<String>();
      final List<PixaEvent> events = <PixaEvent>[];
      var startEvents = 0;
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        maxConcurrentRuntimeLoads: 1,
        maxQueuedRuntimeLoads: 1,
        observers: <PixaObserver>[
          PixaCallbackObserver((PixaEvent event) {
            events.add(event);
            if (event.name != 'scheduler.start') {
              return;
            }
            startEvents++;
            if (startEvents == 2 && !secondStarted.isCompleted) {
              secondStarted.complete(event.request!.sourceLabel);
            }
          }),
        ],
      );

      final PixaPipelineHandle blockerHandle = pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom('blocker', () => blockerBytes.future),
          cachePolicy: const PixaCachePolicy.noStore(),
          priority: PixaPriority.low,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      final PixaPipelineHandle droppedHandle = pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom('prefetch', () async => _minimalGif()),
          cachePolicy: const PixaCachePolicy.noStore(),
          priority: PixaPriority.low,
        ),
      );
      final PixaPipelineHandle urgentHandle = pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom('urgent', () async => _minimalGif()),
          cachePolicy: const PixaCachePolicy.noStore(),
          priority: PixaPriority.immediate,
        ),
      );

      final Object dropped = await droppedHandle.future.then<Object>(
        (_) => fail('low-priority queued work should be shed'),
        onError: (Object error) => error,
      );
      expect(dropped, isA<PixaFailure>());
      expect((dropped as PixaFailure).stage, PixaStage.cancel);
      expect(pipeline.schedulerStats().queueDepth, 1);
      expect(pipeline.schedulerStats().totalBackpressureDropped, 1);

      blockerBytes.complete(_minimalGif());
      final String started = await secondStarted.future.timeout(
        const Duration(seconds: 5),
      );
      expect(started, 'custom:urgent');
      expect(
        events.any(
          (PixaEvent event) => event.name == 'scheduler.backpressureDrop',
        ),
        isTrue,
      );

      final PixaPipelineLoad blockerLoad = await blockerHandle.future;
      final PixaPipelineLoad urgentLoad = await urgentHandle.future;
      blockerLoad.dispose();
      urgentLoad.dispose();
    },
  );

  test(
    'queued coalesced load is promoted by a higher-priority listener',
    () async {
      final Completer<Uint8List> blockerBytes = Completer<Uint8List>();
      final Completer<String> secondStarted = Completer<String>();
      final List<PixaEvent> events = <PixaEvent>[];
      int startEvents = 0;

      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        maxConcurrentRuntimeLoads: 1,
        observers: <PixaObserver>[
          PixaCallbackObserver((PixaEvent event) {
            events.add(event);
            if (event.name != 'scheduler.start') {
              return;
            }
            startEvents += 1;
            final String? sourceLabel = event.request?.sourceLabel;
            if (startEvents == 2 &&
                sourceLabel != null &&
                !secondStarted.isCompleted) {
              secondStarted.complete(sourceLabel);
            }
          }),
        ],
      );

      final PixaRequest blocker = PixaRequest(
        source: PixaSource.custom('blocker', () => blockerBytes.future),
        cachePolicy: const PixaCachePolicy.noStore(),
        priority: PixaPriority.low,
      );
      final PixaRequest visibleLow = PixaRequest(
        source: PixaSource.custom('visible', () async => _minimalGif()),
        cachePolicy: const PixaCachePolicy.noStore(),
        priority: PixaPriority.low,
      );
      final PixaRequest normal = PixaRequest(
        source: PixaSource.custom('normal', () async => _minimalGif()),
        cachePolicy: const PixaCachePolicy.noStore(),
        priority: PixaPriority.normal,
      );

      final PixaPipelineHandle blockerHandle = pipeline.startLoad(blocker);
      final PixaPipelineHandle visibleLowHandle = pipeline.startLoad(
        visibleLow,
      );
      final PixaPipelineHandle normalHandle = pipeline.startLoad(normal);
      final PixaPipelineHandle visibleHighHandle = pipeline.startLoad(
        visibleLow.copyWith(priority: PixaPriority.high),
      );

      blockerBytes.complete(_minimalGif());

      final String promotedStart = await secondStarted.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          throw StateError('Timed out waiting for the promoted load to start.');
        },
      );

      expect(promotedStart, 'custom:visible');
      expect(
        events.any(
          (PixaEvent event) =>
              event.name == 'scheduler.priorityPromoted' &&
              event.attributes['from'] == 'low' &&
              event.attributes['to'] == 'high',
        ),
        isTrue,
      );

      final List<PixaPipelineLoad> loads =
          await Future.wait(<Future<PixaPipelineLoad>>[
            blockerHandle.future,
            visibleLowHandle.future,
            normalHandle.future,
            visibleHighHandle.future,
          ]);
      for (final PixaPipelineLoad load in loads) {
        load.dispose();
      }
    },
  );

  test('inline source failure is reported at fetch stage', () async {
    final List<PixaEvent> events = <PixaEvent>[];
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
      observers: <PixaObserver>[PixaCallbackObserver(events.add)],
    );
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('broken', () async {
        throw StateError('inline source unavailable');
      }),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    final Object error = await pipeline
        .load(request)
        .then<Object>(
          (_) => fail('custom source failure should fail the load'),
          onError: (Object error) => error,
        );

    expect(error, isA<PixaFailure>());
    final PixaFailure failure = error as PixaFailure;
    expect(failure.stage, PixaStage.fetch);
    expect(failure.safeMessage, contains('custom:broken'));
    expect(failure.retryability, PixaRetryability.notRetryable);
    expect(
      events.any(
        (PixaEvent event) =>
            event.name == 'runtime.load.start' &&
            event.attributes['retryMode'] == 'none' &&
            event.attributes['maxAttempts'] == 1,
      ),
      isTrue,
    );
    final PixaEvent failureEvent = events.singleWhere(
      (PixaEvent event) => event.name == 'request.failure',
    );
    expect(failureEvent.stage, PixaStage.fetch);
    expect(failureEvent.failure?.stage, PixaStage.fetch);
    expect(failureEvent.durationMicros, isNotNull);
  });

  test(
    'video frame request fails typed unsupported when no backend is registered',
    () async {
      final List<PixaEvent> events = <PixaEvent>[];
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        maxConcurrentRuntimeLoads: 1,
        observers: <PixaObserver>[PixaCallbackObserver(events.add)],
      );
      final PixaRequest request = PixaRequest.videoFrame(
        'file:///photos/private/movie.mp4',
        timestamp: const Duration(seconds: 2),
        targetSize: const PixaTargetSize(width: 160, height: 90),
      );

      final Object error = await pipeline
          .load(request)
          .then<Object>(
            (_) => fail('video frame without a backend should fail the load'),
            onError: (Object error) => error,
          );

      expect(error, isA<PixaFailure>());
      final PixaFailure failure = error as PixaFailure;
      expect(failure.stage, PixaStage.fetch);
      expect(failure.retryability, PixaRetryability.notRetryable);
      expect(failure.safeMessage, contains('video-frame'));
      final PixaEvent failureEvent = events.singleWhere(
        (PixaEvent event) => event.name == 'request.failure',
      );
      expect(failureEvent.stage, PixaStage.fetch);
      expect(failureEvent.failure, isNot(same(failure)));
      expect(failureEvent.failure?.requestId, failure.requestId);
      expect(failureEvent.failure?.stage, failure.stage);
      expect(failureEvent.failure?.safeMessage, failure.safeMessage);
      expect(failureEvent.failure?.retryability, failure.retryability);
      expect(failureEvent.failure?.originalError, isNull);
      expect(failureEvent.failure?.stackTrace, isNull);
    },
  );

  test('cancelled listener emits observer cancellation span', () async {
    final Completer<Uint8List> pendingBytes = Completer<Uint8List>();
    final Completer<void> released = Completer<void>();
    final List<PixaEvent> events = <PixaEvent>[];
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
      observers: <PixaObserver>[
        PixaCallbackObserver((PixaEvent event) {
          events.add(event);
          if (event.name == 'request.released' && !released.isCompleted) {
            released.complete();
          }
        }),
      ],
    );
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('pending', () => pendingBytes.future),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    final PixaPipelineHandle handle = pipeline.startLoad(request);
    await Future<void>.delayed(Duration.zero);
    handle.cancel();
    pendingBytes.complete(_minimalGif());

    final Object error = await handle.future.then<Object>(
      (_) => fail('cancelled load should complete with a cancellation failure'),
      onError: (Object error) => error,
    );
    await released.future.timeout(const Duration(seconds: 5));

    expect(error, isA<PixaFailure>());
    final PixaFailure failure = error as PixaFailure;
    expect(failure.stage, PixaStage.cancel);
    final PixaEvent cancelEvent = events.singleWhere(
      (PixaEvent event) => event.name == 'request.cancel',
    );
    expect(cancelEvent.stage, PixaStage.cancel);
    expect(cancelEvent.attributes['remainingListeners'], 0);
    expect(cancelEvent.attributes['started'], isTrue);
    expect(cancelEvent.durationMicros, isNotNull);
  });

  test(
    'new listener does not coalesce onto a started load after final cancellation',
    () async {
      final Completer<Uint8List> firstBytes = Completer<Uint8List>();
      final Completer<Uint8List> secondBytes = Completer<Uint8List>();
      final Completer<void> firstStarted = Completer<void>();
      var sourceLoads = 0;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('cancelled-then-resumed', () {
          sourceLoads += 1;
          if (sourceLoads == 1) {
            firstStarted.complete();
            return firstBytes.future;
          }
          return secondBytes.future;
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        maxConcurrentRuntimeLoads: 1,
      );

      final PixaPipelineHandle first = pipeline.startLoad(request);
      await firstStarted.future.timeout(const Duration(seconds: 5));
      first.cancel();
      await expectLater(
        first.future,
        throwsA(
          isA<PixaFailure>().having(
            (PixaFailure failure) => failure.stage,
            'stage',
            PixaStage.cancel,
          ),
        ),
      );

      final PixaPipelineHandle resumed = pipeline.startLoad(request);
      await Future<void>.delayed(Duration.zero);
      final statsAfterResume = pipeline.schedulerStats();
      firstBytes.complete(_minimalGif());
      secondBytes.complete(_minimalGif());
      final PixaPipelineLoad resumedLoad = await resumed.future.timeout(
        const Duration(seconds: 5),
      );
      resumedLoad.dispose();

      expect(statsAfterResume.totalQueued, 2);
      expect(statsAfterResume.totalCoalesced, 0);
      expect(sourceLoads, 2);
    },
  );

  test(
    'registered Dart fetcher handles explicit custom source with observer spans',
    () async {
      final List<PixaEvent> events = <PixaEvent>[];
      final List<PixaProgress> progressEvents = <PixaProgress>[];
      final PixaRegistry registry = PixaRegistry()
        ..registerFetcher(
          _DartFetcherDescriptor(
            id: 'plugin-fetcher',
            sourceKinds: const <String>{'plugin'},
            fetcher: _PluginFetcher(),
          ),
        );
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        maxConcurrentRuntimeLoads: 1,
        registry: registry,
        observers: <PixaObserver>[PixaCallbackObserver(events.add)],
      );
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('plugin', () async {
          throw StateError('fallback loader must not run');
        }),
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithDart(),
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      final PixaPipelineHandle handle = pipeline.startLoad(
        request,
        onProgress: progressEvents.add,
      );
      final PixaPipelineLoad load = await handle.future;
      load.dispose();

      expect(
        progressEvents.any(
          (PixaProgress progress) =>
              progress.stage == PixaStage.fetch &&
              progress.receivedBytes == _minimalGif().length &&
              progress.expectedBytes == _minimalGif().length,
        ),
        isTrue,
      );
      final int pluginStart = events.indexWhere(
        (PixaEvent event) => event.name == 'plugin.fetch.start',
      );
      final int pluginProgress = events.indexWhere(
        (PixaEvent event) => event.name == 'plugin.fetch.progress',
      );
      final int pluginComplete = events.indexWhere(
        (PixaEvent event) => event.name == 'plugin.fetch.complete',
      );
      final int requestComplete = events.indexWhere(
        (PixaEvent event) => event.name == 'request.complete',
      );

      expect(pluginStart, isNonNegative);
      expect(pluginProgress, greaterThan(pluginStart));
      expect(pluginComplete, greaterThan(pluginProgress));
      expect(requestComplete, greaterThan(pluginComplete));
      expect(events[pluginComplete].attributes['fetcherId'], 'plugin-fetcher');
      expect(events[pluginComplete].attributes['sourceKind'], 'plugin');
      expect(events[pluginComplete].attributes['executionKind'], 'dart');
      expect(events[pluginComplete].attributes['bytes'], _minimalGif().length);
    },
  );

  test('registered Dart fetcher fails without explicit opt-in', () async {
    final _CountingFetcher fetcher = _CountingFetcher();
    final PixaRegistry registry = PixaRegistry()
      ..registerFetcher(
        _DartFetcherDescriptor(
          id: 'plugin-fetcher',
          sourceKinds: const <String>{'plugin'},
          fetcher: fetcher,
        ),
      );
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
      registry: registry,
    );
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('plugin', () async {
        throw StateError('fallback loader must not run');
      }),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    await expectLater(
      pipeline.load(request),
      throwsA(
        isA<PixaFailure>()
            .having(
              (PixaFailure failure) => failure.stage,
              'stage',
              PixaStage.fetch,
            )
            .having(
              (PixaFailure failure) => failure.safeMessage,
              'safeMessage',
              contains('plugin execution policy'),
            ),
      ),
    );
    expect(fetcher.calls, 0);
  });

  test(
    'registered platform fetcher requires opt-in and emits lane diagnostics',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final _CountingFetcher fetcher = _CountingFetcher();
      final List<PixaEvent> events = <PixaEvent>[];
      final List<PixaProgress> progressEvents = <PixaProgress>[];
      final PixaRegistry registry = PixaRegistry()
        ..registerFetcher(
          _PlatformFetcherDescriptor(
            id: 'platform-fetcher',
            sourceKinds: const <String>{'platform-source'},
            fetcher: fetcher,
            supportedPlatforms: const <PixaHostPlatform>{
              PixaHostPlatform.android,
            },
            maxOutputBytes: 1024,
          ),
        );
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        maxConcurrentRuntimeLoads: 1,
        registry: registry,
        observers: <PixaObserver>[PixaCallbackObserver(events.add)],
      );
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('platform-source', () async {
          throw StateError('fallback loader must not run');
        }),
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithPlatform(),
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      final PixaPipelineHandle handle = pipeline.startLoad(
        request,
        onProgress: progressEvents.add,
      );
      final PixaPipelineLoad load = await handle.future;
      load.dispose();

      expect(fetcher.calls, 1);
      expect(progressEvents, isNotEmpty);
      final PixaEvent start = events.singleWhere(
        (PixaEvent event) => event.name == 'plugin.fetch.start',
      );
      final PixaEvent complete = events.singleWhere(
        (PixaEvent event) => event.name == 'plugin.fetch.complete',
      );
      expect(start.attributes['executionKind'], 'platform');
      expect(start.attributes['platformChannel'], 'dev.pixa/platform-source');
      expect(complete.attributes['executionKind'], 'platform');
      expect(complete.attributes['bytes'], _minimalGif().length);
    },
  );

  test(
    'platform fetcher cache hit does not cross the platform boundary',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-platform-hit-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final _CountingFetcher fetcher = _CountingFetcher();
      final List<PixaEvent> events = <PixaEvent>[];
      final PixaRegistry registry = PixaRegistry()
        ..registerFetcher(
          _PlatformFetcherDescriptor(
            id: 'platform-fetcher',
            sourceKinds: const <String>{'platform-hit'},
            fetcher: fetcher,
            supportedPlatforms: const <PixaHostPlatform>{
              PixaHostPlatform.android,
            },
          ),
        );
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: cacheRoot.path,
        maxConcurrentRuntimeLoads: 1,
        registry: registry,
        observers: <PixaObserver>[PixaCallbackObserver(events.add)],
      );
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('platform-hit', () async {
          throw StateError('fallback loader must not run');
        }),
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithPlatform(),
      );
      final bool seeded = PixaRuntimeDiskCache(rootPath: cacheRoot.path).write(
        namespace: request.cacheNamespace,
        key: request.encodedCacheKey,
        bytes: _minimalGif(),
      );
      expect(seeded, isTrue);

      final PixaPipelineLoad load = await pipeline.load(request);
      load.dispose();

      expect(fetcher.calls, 0);
      expect(
        events.any(
          (PixaEvent event) => event.name == 'inline.bytes.skippedForCacheHit',
        ),
        isTrue,
      );
    },
  );

  test('platform fetcher enforces bounded output bytes', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final _CountingFetcher fetcher = _CountingFetcher();
    final PixaRegistry registry = PixaRegistry()
      ..registerFetcher(
        _PlatformFetcherDescriptor(
          id: 'platform-fetcher',
          sourceKinds: const <String>{'platform-large'},
          fetcher: fetcher,
          supportedPlatforms: const <PixaHostPlatform>{
            PixaHostPlatform.android,
          },
          maxOutputBytes: 4,
        ),
      );
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
      registry: registry,
    );
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('platform-large', () async => _minimalGif()),
      pluginExecutionPolicy:
          const PixaPluginExecutionPolicy.runtimeFirstWithPlatform(),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    await expectLater(
      pipeline.load(request),
      throwsA(
        isA<PixaFailure>()
            .having(
              (PixaFailure failure) => failure.stage,
              'stage',
              PixaStage.fetch,
            )
            .having(
              (PixaFailure failure) => failure.safeMessage,
              'safeMessage',
              contains('platform output exceeded byte limit'),
            ),
      ),
    );
    expect(fetcher.calls, 1);
  });

  test('platform fetcher fails fast on unsupported host platform', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final _CountingFetcher fetcher = _CountingFetcher();
    final PixaRegistry registry = PixaRegistry()
      ..registerFetcher(
        _PlatformFetcherDescriptor(
          id: 'platform-fetcher',
          sourceKinds: const <String>{'platform-ios-only'},
          fetcher: fetcher,
          supportedPlatforms: const <PixaHostPlatform>{PixaHostPlatform.ios},
        ),
      );
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
      registry: registry,
    );
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('platform-ios-only', () async => _minimalGif()),
      pluginExecutionPolicy:
          const PixaPluginExecutionPolicy.runtimeFirstWithPlatform(),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    await expectLater(
      pipeline.load(request),
      throwsA(
        isA<PixaFailure>()
            .having(
              (PixaFailure failure) => failure.stage,
              'stage',
              PixaStage.fetch,
            )
            .having(
              (PixaFailure failure) => failure.safeMessage,
              'safeMessage',
              contains('unsupported host platform'),
            ),
      ),
    );
    expect(fetcher.calls, 0);
  });

  test('platform fetcher receives cancellation signal', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final _BlockingFetcher fetcher = _BlockingFetcher();
    final PixaRegistry registry = PixaRegistry()
      ..registerFetcher(
        _PlatformFetcherDescriptor(
          id: 'platform-fetcher',
          sourceKinds: const <String>{'platform-blocking'},
          fetcher: fetcher,
          supportedPlatforms: const <PixaHostPlatform>{
            PixaHostPlatform.android,
          },
        ),
      );
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
      registry: registry,
    );
    final PixaPipelineHandle handle = pipeline.startLoad(
      PixaRequest(
        source: PixaSource.custom(
          'platform-blocking',
          () async => _minimalGif(),
        ),
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithPlatform(),
        cachePolicy: const PixaCachePolicy.noStore(),
      ),
    );

    await fetcher.started.future;
    handle.cancel();
    await expectLater(
      handle.future,
      throwsA(
        isA<PixaFailure>().having(
          (PixaFailure failure) => failure.stage,
          'stage',
          PixaStage.cancel,
        ),
      ),
    );
    await fetcher.cancelled.future.timeout(const Duration(seconds: 5));
    fetcher.complete();
  });

  test('platform fetcher respects request timeout', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final _BlockingFetcher fetcher = _BlockingFetcher();
    final PixaRegistry registry = PixaRegistry()
      ..registerFetcher(
        _PlatformFetcherDescriptor(
          id: 'platform-fetcher',
          sourceKinds: const <String>{'platform-timeout'},
          fetcher: fetcher,
          supportedPlatforms: const <PixaHostPlatform>{
            PixaHostPlatform.android,
          },
        ),
      );
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
      registry: registry,
    );
    final Future<PixaPipelineLoad> load = pipeline.load(
      PixaRequest(
        source: PixaSource.custom(
          'platform-timeout',
          () async => _minimalGif(),
        ),
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithPlatform(),
        cachePolicy: const PixaCachePolicy.noStore(),
        limits: const PixaRequestLimits(timeout: Duration(milliseconds: 10)),
      ),
    );

    await fetcher.started.future;
    await expectLater(
      load,
      throwsA(
        isA<PixaFailure>()
            .having(
              (PixaFailure failure) => failure.stage,
              'stage',
              PixaStage.fetch,
            )
            .having(
              (PixaFailure failure) => failure.safeMessage,
              'safeMessage',
              contains('timed out'),
            ),
      ),
    );
    await fetcher.cancelled.future.timeout(const Duration(seconds: 5));
    fetcher.complete();
  });

  test('platform fetcher respects platform concurrency lane budget', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final _SequencedBlockingFetcher fetcher = _SequencedBlockingFetcher();
    final PixaRegistry registry = PixaRegistry()
      ..registerFetcher(
        _PlatformFetcherDescriptor(
          id: 'platform-fetcher',
          sourceKinds: const <String>{'platform-one', 'platform-two'},
          fetcher: fetcher,
          supportedPlatforms: const <PixaHostPlatform>{
            PixaHostPlatform.android,
          },
          maxConcurrentCalls: 1,
        ),
      );
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 2,
      registry: registry,
    );

    final PixaPipelineHandle first = pipeline.startLoad(
      PixaRequest(
        source: PixaSource.custom('platform-one', () async => _minimalGif()),
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithPlatform(),
        cachePolicy: const PixaCachePolicy.noStore(),
      ),
    );
    final PixaPipelineHandle second = pipeline.startLoad(
      PixaRequest(
        source: PixaSource.custom('platform-two', () async => _minimalGif()),
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithPlatform(),
        cachePolicy: const PixaCachePolicy.noStore(),
      ),
    );

    await fetcher.firstStarted.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(fetcher.secondStarted.isCompleted, isFalse);
    fetcher.release(0);
    await fetcher.secondStarted.future.timeout(const Duration(seconds: 5));
    expect(fetcher.maxActive, 1);
    fetcher.release(1);

    final PixaPipelineLoad firstLoad = await first.future;
    final PixaPipelineLoad secondLoad = await second.future;
    firstLoad.dispose();
    secondLoad.dispose();
  });

  test(
    'registered Dart processor runs and reuses processed memory cache',
    () async {
      PixaRuntimeMemoryCache.clear();
      final List<PixaEvent> events = <PixaEvent>[];
      final _CountingProcessor processor = _CountingProcessor();
      final PixaRegistry registry = PixaRegistry()
        ..registerProcessor(
          _DartProcessorDescriptor(
            id: 'plugin-processor',
            operations: const <String>{'tag'},
            processor: processor,
          ),
        );
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        maxConcurrentRuntimeLoads: 1,
        registry: registry,
        observers: <PixaObserver>[PixaCallbackObserver(events.add)],
      );
      var loaderCalls = 0;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('processor-source', () async {
          loaderCalls++;
          return _minimalGif();
        }),
        processors: const <String>['tag(label=avatar)'],
        cachePolicy: const PixaCachePolicy(mode: PixaCacheMode.memoryOnly),
      );

      final PixaPipelineLoad first = await pipeline.load(request);
      first.dispose();
      final PixaPipelineLoad second = await pipeline.load(request);
      second.dispose();

      expect(loaderCalls, 1);
      expect(processor.calls, 1);
      expect(processor.lastArguments, <String, Object?>{'label': 'avatar'});
      expect(
        events.map((PixaEvent event) => event.name),
        containsAllInOrder(<String>[
          'plugin.processor.start',
          'plugin.processor.complete',
          'cache.processed.memory.write',
          'cache.processed.memory.hit',
        ]),
      );
    },
  );

  test(
    'registered Dart decoder runs only with explicit opt-in and reuses cache',
    () async {
      PixaRuntimeMemoryCache.clear();
      final List<PixaEvent> events = <PixaEvent>[];
      final _CountingDecoder decoder = _CountingDecoder();
      final PixaRegistry registry = PixaRegistry()
        ..registerDecoder(
          _DartDecoderDescriptor(
            id: 'plugin-decoder',
            mimeTypes: const <String>{'image/gif'},
            priority: 10,
            decoder: decoder,
          ),
        );
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        maxConcurrentRuntimeLoads: 1,
        registry: registry,
        observers: <PixaObserver>[PixaCallbackObserver(events.add)],
      );
      var loaderCalls = 0;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('decoder-source', () async {
          loaderCalls++;
          return _minimalGif();
        }),
        pluginExecutionPolicy:
            const PixaPluginExecutionPolicy.runtimeFirstWithDart(),
        decoderOptions: const <String, Object?>{'mimeType': 'image/gif'},
        cachePolicy: const PixaCachePolicy(mode: PixaCacheMode.memoryOnly),
      );

      final PixaPipelineLoad first = await pipeline.load(request);
      first.dispose();
      final PixaPipelineLoad second = await pipeline.load(request);
      second.dispose();

      expect(loaderCalls, 1);
      expect(decoder.calls, 1);
      expect(decoder.lastMimeType, 'image/gif');
      expect(
        events.map((PixaEvent event) => event.name),
        containsAllInOrder(<String>[
          'plugin.decoder.start',
          'plugin.decoder.complete',
          'cache.decoder.memory.write',
          'cache.decoder.memory.hit',
        ]),
      );
    },
  );

  test('registered Dart decoder can route by explicit format id', () async {
    PixaRuntimeMemoryCache.clear();
    final _CountingDecoder decoder = _CountingDecoder();
    final PixaRegistry registry = PixaRegistry()
      ..registerDecoder(
        _DartDecoderDescriptor(
          id: 'plugin-decoder-format',
          mimeTypes: const <String>{},
          formatIds: const <String>{'gif'},
          priority: 10,
          decoder: decoder,
        ),
      );
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
      registry: registry,
    );
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('decoder-format-source', () async {
        return _minimalGif();
      }),
      pluginExecutionPolicy:
          const PixaPluginExecutionPolicy.runtimeFirstWithDart(),
      decoderOptions: const <String, Object?>{'formatId': 'GIF'},
      cachePolicy: const PixaCachePolicy(mode: PixaCacheMode.memoryOnly),
    );

    final PixaPipelineLoad first = await pipeline.load(request);
    first.dispose();
    final PixaPipelineLoad second = await pipeline.load(request);
    second.dispose();

    expect(decoder.calls, 1);
    expect(decoder.lastMimeType, 'image/gif');
  });

  test(
    'registered Dart decoder does not run without explicit opt-in',
    () async {
      final _CountingDecoder decoder = _CountingDecoder();
      final PixaRegistry registry = PixaRegistry()
        ..registerDecoder(
          _DartDecoderDescriptor(
            id: 'plugin-decoder',
            mimeTypes: const <String>{'image/gif'},
            priority: 10,
            decoder: decoder,
          ),
        );
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: '',
        maxConcurrentRuntimeLoads: 1,
        registry: registry,
      );
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('decoder-source', () async => _minimalGif()),
        decoderOptions: const <String, Object?>{'mimeType': 'image/gif'},
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      final PixaPipelineLoad load = await pipeline.load(request);
      load.dispose();

      expect(decoder.calls, 0);
    },
  );

  test('runtime load emits complete timing span', () async {
    final List<PixaEvent> events = <PixaEvent>[];
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
      observers: <PixaObserver>[PixaCallbackObserver(events.add)],
    );
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('timed-fetch', () async => _minimalGif()),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    final PixaPipelineLoad load = await pipeline.load(request);
    load.dispose();

    final int startIndex = events.indexWhere(
      (PixaEvent event) => event.name == 'runtime.load.start',
    );
    final int completeIndex = events.indexWhere(
      (PixaEvent event) => event.name == 'runtime.load.complete',
    );
    final int terminalIndex = events.indexWhere(
      (PixaEvent event) =>
          event.name == 'request.complete' && event.progress == null,
    );

    expect(startIndex, isNonNegative);
    expect(completeIndex, greaterThan(startIndex));
    expect(terminalIndex, greaterThan(completeIndex));
    final PixaEvent complete = events[completeIndex];
    expect(complete.durationMicros, isNotNull);
    expect(complete.durationMicros, greaterThanOrEqualTo(0));
    expect(complete.attributes['bytes'], _minimalGif().length);
  });

  test('runtime load exposes encoded bytes as read-only view', () async {
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
    );
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('read-only-runtime-buffer', () async {
        return _minimalGif();
      }),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    final PixaPipelineLoad load = await pipeline.load(request);
    try {
      expect(load.bytes.first, 0x47);
      expect(() => load.bytes[0] = 0, throwsUnsupportedError);
    } finally {
      load.dispose();
    }
  });

  test('runtime load public bytes remain safe after disposal', () async {
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
    );
    final Uint8List expected = _minimalGif();
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom(
        'retained-runtime-buffer',
        () async => expected,
      ),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    final PixaPipelineLoad load = await pipeline.load(request);
    final Uint8List retained = load.bytes;
    load.dispose();

    expect(load.bytes, same(retained));
    expect(retained, orderedEquals(expected));
    expect(() => retained[0] = 0, throwsUnsupportedError);
  });

  test('runtime load exposes MIME detected from untransformed bytes', () async {
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
    );
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('mime-runtime-buffer', () async {
        return _minimalGif();
      }),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    final PixaPipelineLoad load = await pipeline.load(request);
    try {
      expect(load.mimeType, 'image/gif');
    } finally {
      load.dispose();
    }
  });

  test('runtime retry progress reaches terminal completion', () async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    var requestCount = 0;
    unawaited(
      server.forEach((HttpRequest request) {
        requestCount += 1;
        if (requestCount < 3) {
          request.response
            ..statusCode = HttpStatus.internalServerError
            ..headers.contentLength = 5
            ..write('error');
        } else {
          final Uint8List bytes = _minimalGif();
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType('image', 'gif')
            ..headers.contentLength = bytes.length
            ..add(bytes);
        }
        request.response.close();
      }),
    );
    final List<PixaEvent> events = <PixaEvent>[];
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
      observers: <PixaObserver>[PixaCallbackObserver(events.add)],
    );

    final PixaPipelineLoad load = await pipeline.load(
      PixaRequest.network(
        'http://${InternetAddress.loopbackIPv4.address}:${server.port}/image.gif',
        cachePolicy: const PixaCachePolicy.noStore(),
        retryPolicy: const PixaRetryPolicy(
          mode: PixaRetryMode.fixed,
          maxAttempts: 3,
          delay: Duration.zero,
          jitter: Duration.zero,
        ),
      ),
    );
    load.dispose();

    expect(requestCount, 3);
    expect(
      events.where((PixaEvent event) => event.name == 'request.retry'),
      hasLength(2),
    );
    final PixaEvent terminalComplete = events.singleWhere(
      (PixaEvent event) =>
          event.name == 'request.complete' && event.progress == null,
    );
    expect(terminalComplete.durationMicros, isNotNull);
  });

  test('network progressive JPEG emits progressive preview progress', () async {
    final Uint8List bytes = _progressiveJpegWithScan();
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    unawaited(
      server.forEach((HttpRequest request) async {
        final int split = bytes.length - 2;
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType('image', 'jpeg')
          ..headers.contentLength = bytes.length
          ..add(bytes.sublist(0, split));
        await request.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        request.response.add(bytes.sublist(split));
        await request.response.close();
      }),
    );
    final List<PixaEvent> events = <PixaEvent>[];
    final List<PixaProgress> progress = <PixaProgress>[];
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: '',
      maxConcurrentRuntimeLoads: 1,
      observers: <PixaObserver>[PixaCallbackObserver(events.add)],
    );

    final PixaPipelineHandle handle = pipeline.startLoad(
      PixaRequest.network(
        'http://${InternetAddress.loopbackIPv4.address}:${server.port}/image.jpg',
        cachePolicy: const PixaCachePolicy.noStore(),
      ),
      onProgress: progress.add,
    );
    final PixaPipelineLoad load = await handle.future;
    try {
      expect(load.bytes, bytes);
    } finally {
      load.dispose();
    }

    final PixaProgress previewProgress = progress.singleWhere(
      (PixaProgress progress) => progress.progressivePreview != null,
    );
    final PixaProgressivePreview preview = previewProgress.progressivePreview!;
    expect(preview.mimeType, 'image/jpeg');
    expect(preview.bytes.take(2), <int>[0xff, 0xd8]);
    expect(preview.bytes.skip(preview.bytes.length - 2), <int>[0xff, 0xd9]);
    expect(
      events.any((PixaEvent event) => event.name == 'fetch.progressivePreview'),
      isTrue,
    );
  });

  test('inline source disk cache hit skips loader bytes', () async {
    final Directory cacheRoot = await Directory.systemTemp.createTemp(
      'pixa-inline-hit-',
    );
    addTearDown(() => cacheRoot.delete(recursive: true));
    var loaderCalls = 0;
    final List<PixaEvent> events = <PixaEvent>[];
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: cacheRoot.path,
      maxConcurrentRuntimeLoads: 1,
      observers: <PixaObserver>[PixaCallbackObserver(events.add)],
    );
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('inline-hit', () async {
        loaderCalls++;
        return _minimalGif();
      }),
    );
    final bool seeded = PixaRuntimeDiskCache(rootPath: cacheRoot.path).write(
      namespace: request.cacheNamespace,
      key: request.encodedCacheKey,
      bytes: _minimalGif(),
    );
    expect(seeded, isTrue);

    final PixaPipelineLoad load = await pipeline.load(request);
    load.dispose();

    expect(loaderCalls, 0);
    expect(
      events.any(
        (PixaEvent event) => event.name == 'inline.bytes.skippedForCacheHit',
      ),
      isTrue,
    );
  });

  test('cache-first multi-source selects cached secondary source', () async {
    final Directory cacheRoot = await Directory.systemTemp.createTemp(
      'pixa-multi-source-',
    );
    addTearDown(() => cacheRoot.delete(recursive: true));
    final List<PixaEvent> events = <PixaEvent>[];
    final PixaPipeline pipeline = PixaPipeline(
      cacheRootPath: cacheRoot.path,
      maxConcurrentRuntimeLoads: 1,
      observers: <PixaObserver>[PixaCallbackObserver(events.add)],
    );
    final PixaSource secondary = PixaSource.custom('secondary', () async {
      throw StateError('cached secondary loader must not run');
    });
    final PixaRequest secondaryRequest = PixaRequest(source: secondary);
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('primary', () async {
        throw StateError(
          'primary loader must not run when secondary is cached',
        );
      }),
      sources: <PixaSource>[secondary],
    );
    final bool seeded = PixaRuntimeDiskCache(rootPath: cacheRoot.path).write(
      namespace: request.cacheNamespace,
      key: secondaryRequest.encodedCacheKey,
      bytes: _minimalGif(),
    );
    expect(seeded, isTrue);

    final PixaPipelineLoad load = await pipeline.load(request);
    load.dispose();

    final PixaEvent selected = events.singleWhere(
      (PixaEvent event) => event.name == 'request.sourceSelectedFromCache',
    );
    expect(selected.attributes['candidateIndex'], 1);
    expect(selected.attributes['sourceLabel'], 'custom:secondary');
  });

  test(
    'priority promotion uses the original multi-source request identity',
    () async {
      final Directory cacheRoot = await Directory.systemTemp.createTemp(
        'pixa-multi-source-promotion-',
      );
      addTearDown(() => cacheRoot.delete(recursive: true));
      final Completer<Uint8List> blockerBytes = Completer<Uint8List>();
      final Completer<void> blockerStarted = Completer<void>();
      final Completer<String> secondStarted = Completer<String>();
      var startEvents = 0;
      final PixaPipeline pipeline = PixaPipeline(
        cacheRootPath: cacheRoot.path,
        maxConcurrentRuntimeLoads: 1,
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
      );
      final PixaPipelineHandle blockerHandle = pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom('multi-source-promotion-blocker', () {
            blockerStarted.complete();
            return blockerBytes.future;
          }),
          cachePolicy: const PixaCachePolicy.noStore(),
        ),
      );
      await blockerStarted.future.timeout(const Duration(seconds: 5));

      final PixaSource primary = PixaSource.custom(
        'multi-source-promotion-primary',
        () async => throw StateError('primary cache entry must be used'),
      );
      final PixaSource secondary = PixaSource.custom(
        'multi-source-promotion-secondary',
        () async => throw StateError('secondary cache entry must be used'),
      );
      final PixaRequest request = PixaRequest(
        source: primary,
        sources: <PixaSource>[secondary],
        priority: PixaPriority.low,
      );
      final PixaRuntimeDiskCache diskCache = PixaRuntimeDiskCache(
        rootPath: cacheRoot.path,
      );
      expect(
        diskCache.write(
          namespace: request.cacheNamespace,
          key: PixaRequest(source: secondary).encodedCacheKey,
          bytes: _minimalGif(),
        ),
        isTrue,
      );
      final PixaPipelineHandle targetHandle = pipeline.startLoad(request);
      final PixaPipelineHandle normalHandle = pipeline.startLoad(
        PixaRequest(
          source: PixaSource.custom(
            'multi-source-promotion-normal',
            () async => _minimalGif(),
          ),
          cachePolicy: const PixaCachePolicy.noStore(),
          priority: PixaPriority.normal,
        ),
      );

      expect(
        diskCache.write(
          namespace: request.cacheNamespace,
          key: PixaRequest(source: primary).encodedCacheKey,
          bytes: _minimalGif(),
        ),
        isTrue,
      );
      expect(
        pipeline.promotePriority(
          request.copyWith(priority: PixaPriority.immediate),
        ),
        isTrue,
      );

      blockerBytes.complete(_minimalGif());
      final String started = await secondStarted.future.timeout(
        const Duration(seconds: 5),
      );
      expect(started, 'custom:multi-source-promotion-secondary');

      targetHandle.cancel();
      normalHandle.cancel();
      await Future.wait<void>(<Future<void>>[
        _drainHandle(blockerHandle),
        _drainHandle(targetHandle),
        _drainHandle(normalHandle),
      ]);
    },
  );
}

final class _DartFetcherDescriptor implements PixaDartFetcherDescriptor {
  const _DartFetcherDescriptor({
    required this.id,
    required this.sourceKinds,
    required this.fetcher,
  });

  @override
  final String id;

  @override
  PixaPluginExecutionKind get executionKind => PixaPluginExecutionKind.dart;

  @override
  final Set<String> sourceKinds;

  @override
  final PixaFetcher fetcher;
}

final class _PlatformFetcherDescriptor
    implements PixaPlatformFetcherDescriptor {
  const _PlatformFetcherDescriptor({
    required this.id,
    required this.sourceKinds,
    required this.fetcher,
    required this.supportedPlatforms,
    this.maxConcurrentCalls = 1,
    this.maxOutputBytes,
  });

  @override
  final String id;

  @override
  PixaPluginExecutionKind get executionKind => PixaPluginExecutionKind.platform;

  @override
  final Set<String> sourceKinds;

  @override
  final PixaFetcher fetcher;

  final Set<PixaHostPlatform> supportedPlatforms;

  final int maxConcurrentCalls;

  final int? maxOutputBytes;

  @override
  PixaPlatformContract get platform => PixaPlatformContract(
    channel: 'dev.pixa/${sourceKinds.length == 1 ? sourceKinds.single : id}',
    supportedPlatforms: supportedPlatforms,
    maxConcurrentCalls: maxConcurrentCalls,
    supportsCancellation: true,
    hotPathSafe: false,
    maxOutputBytes: maxOutputBytes,
  );
}

final class _DartProcessorDescriptor implements PixaDartProcessorDescriptor {
  const _DartProcessorDescriptor({
    required this.id,
    required this.operations,
    required this.processor,
  });

  @override
  final String id;

  @override
  PixaPluginExecutionKind get executionKind => PixaPluginExecutionKind.dart;

  @override
  final Set<String> operations;

  @override
  final PixaProcessor processor;
}

final class _DartDecoderDescriptor implements PixaDartDecoderDescriptor {
  const _DartDecoderDescriptor({
    required this.id,
    required this.mimeTypes,
    this.formatIds = const <String>{},
    required this.priority,
    required this.decoder,
  });

  @override
  final String id;

  @override
  PixaPluginExecutionKind get executionKind => PixaPluginExecutionKind.dart;

  @override
  final Set<String> mimeTypes;

  @override
  final Set<String> formatIds;

  @override
  List<PixaDecoderSignature> get signatures => const <PixaDecoderSignature>[];

  @override
  PixaDecoderCapabilities get capabilities =>
      const PixaDecoderCapabilities.dartBytes();

  @override
  final int priority;

  @override
  final PixaDecoder decoder;
}

final class _PluginFetcher implements PixaFetcher {
  @override
  PixaBytePayload fetch(PixaSource source, PixaExecutionContext context) {
    context.cancellationSignal.throwIfCancellationRequested();
    final Uint8List bytes = _minimalGif();
    context.emit(
      PixaProgress(
        requestId: context.requestId,
        stage: PixaStage.fetch,
        receivedBytes: bytes.length,
        expectedBytes: bytes.length,
      ),
    );
    return PixaBytePayload(bytes: bytes, mimeType: 'image/gif');
  }
}

final class _CountingFetcher implements PixaFetcher {
  int calls = 0;

  @override
  PixaBytePayload fetch(PixaSource source, PixaExecutionContext context) {
    calls++;
    context.cancellationSignal.throwIfCancellationRequested();
    final Uint8List bytes = _minimalGif();
    context.emit(
      PixaProgress(
        requestId: context.requestId,
        stage: PixaStage.fetch,
        receivedBytes: bytes.length,
        expectedBytes: bytes.length,
      ),
    );
    return PixaBytePayload(bytes: bytes, mimeType: 'image/gif');
  }
}

final class _BlockingFetcher implements PixaFetcher {
  final Completer<void> started = Completer<void>();
  final Completer<void> cancelled = Completer<void>();
  final Completer<void> released = Completer<void>();

  @override
  Future<PixaBytePayload> fetch(
    PixaSource source,
    PixaExecutionContext context,
  ) async {
    started.complete();
    context.cancellationSignal.whenCancelled.then((_) {
      if (!cancelled.isCompleted) {
        cancelled.complete();
      }
    });
    await released.future;
    context.cancellationSignal.throwIfCancellationRequested();
    return PixaBytePayload(bytes: _minimalGif(), mimeType: 'image/gif');
  }

  void complete() {
    if (!released.isCompleted) {
      released.complete();
    }
  }
}

final class _SequencedBlockingFetcher implements PixaFetcher {
  final Completer<void> firstStarted = Completer<void>();
  final Completer<void> secondStarted = Completer<void>();
  final List<Completer<void>> _releases = <Completer<void>>[
    Completer<void>(),
    Completer<void>(),
  ];
  int calls = 0;
  int active = 0;
  int maxActive = 0;

  @override
  Future<PixaBytePayload> fetch(
    PixaSource source,
    PixaExecutionContext context,
  ) async {
    final int index = calls++;
    active++;
    if (active > maxActive) {
      maxActive = active;
    }
    if (index == 0) {
      firstStarted.complete();
    } else if (index == 1) {
      secondStarted.complete();
    }
    await _releases[index].future;
    active--;
    return PixaBytePayload(bytes: _minimalGif(), mimeType: 'image/gif');
  }

  void release(int index) {
    if (!_releases[index].isCompleted) {
      _releases[index].complete();
    }
  }
}

final class _CountingProcessor implements PixaProcessor {
  int calls = 0;
  Map<String, Object?> lastArguments = const <String, Object?>{};

  @override
  PixaBytePayload process(PixaBytePayload input, PixaProcessorContext context) {
    calls++;
    lastArguments = context.arguments;
    context.execution.emit(
      PixaProgress(
        requestId: context.execution.requestId,
        stage: PixaStage.process,
        receivedBytes: input.bytes.length,
        expectedBytes: input.bytes.length,
      ),
    );
    return input;
  }
}

final class _CountingDecoder implements PixaDecoder {
  int calls = 0;
  String? lastMimeType;

  @override
  PixaBytePayload decode(PixaBytePayload input, PixaExecutionContext context) {
    calls++;
    lastMimeType = input.mimeType;
    context.emit(
      PixaProgress(
        requestId: context.requestId,
        stage: PixaStage.decode,
        receivedBytes: input.bytes.length,
        expectedBytes: input.bytes.length,
      ),
    );
    return input;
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
    0x4c,
    0x01,
    0x00,
    0x3b,
  ]);
}

Uint8List _progressiveJpegWithScan() {
  return base64Decode(
    '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAYEBQYFBAYGBQYHBwYIChAKCgkJChQO'
    'DwwQFxQYGBcUFhYaHSUfGhsjHBYWICwgIyYnKSopGR8tMC0oMCUoKSj/2wBDAQcH'
    'BwoIChMKChMoGhYaKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgo'
    'KCgoKCgoKCgoKCgoKCj/wgARCAACAAIDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAA'
    'AAAAAAAAAAb/xAAVAQEBAAAAAAAAAAAAAAAAAAAFBv/aAAwDAQACEAMQAAABrBDl'
    'f//EABcQAAMBAAAAAAAAAAAAAAAAAAECBAP/2gAIAQEAAQUCgzQw/wD/xAAXEQAD'
    'AQAAAAAAAAAAAAAAAAAAAQMy/9oACAEDAQE/Aa7Z/8QAGBEAAgMAAAAAAAAAAAAA'
    'AAAAAAIDM3H/2gAIAQIBAT8BntbT/8QAGhAAAgIDAAAAAAAAAAAAAAAAAQIABBNB'
    'Yf/aAAgBAQAGPwKsSik411yf/8QAFhABAQEAAAAAAAAAAAAAAAAAASEA/9oACAE'
    'BAAE/IWZBlRY3/9oADAMBAAIAAwAAABAL/8QAFxEAAwEAAAAAAAAAAAAAAAAAAA'
    'Ghsf/aAAgBAwEBPxCl6f/EABcRAAMBAAAAAAAAAAAAAAAAAAABobH/2gAIAQIBA'
    'T8Qtaz/xAAXEAEBAQEAAAAAAAAAAAAAAAABEQAh/9oACAEBAAE/EHqSlKbKzrv'
    '/2Q==',
  );
}

Future<void> _drainHandle(PixaPipelineHandle handle) async {
  try {
    final PixaPipelineLoad load = await handle.future;
    load.dispose();
  } on Object {
    // Cancellation failures are expected while draining stress-test handles.
  }
}
