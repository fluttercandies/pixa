import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixa/pixa.dart';
import 'package:pixa/pixa_plugins.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('PixaImage renders placeholder while source is unresolved', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-placeholder-');
    final Completer<Uint8List> bytes = Completer<Uint8List>();
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('placeholder', () => bytes.future),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: PixaImage(
          request: request,
          placeholder: const PixaPlaceholder.widget(
            SizedBox(key: Key('placeholder')),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('placeholder')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('PixaImage renders decoded image from Flutter ImageCache', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-success-');
    const PixaTargetSize layoutTarget = PixaTargetSize(width: 1, height: 1);
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('success', () async {
        throw StateError('decoded cache should satisfy this widget test');
      }),
      cachePolicy: const PixaCachePolicy.noStore(),
    );
    await _seedDecodedCache(tester, request.copyWith(targetSize: layoutTarget));

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 1),
          child: PixaImage(width: 1, height: 1, request: request),
        ),
      ),
    );

    await _pumpUntil(tester, find.byType(RawImage));

    expect(tester.takeException(), isNull);
    expect(find.byType(RawImage), findsOneWidget);
  });

  testWidgets('PixaImage opt-in transition fades from zero to fully visible', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-transition-');
    const PixaTargetSize target = PixaTargetSize(width: 1, height: 1);
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('transition', () async {
        throw StateError('decoded cache should satisfy transition test');
      }),
      cachePolicy: const PixaCachePolicy.noStore(),
    );
    final ui.Image image =
        await tester.runAsync(() => createTestImage(width: 1, height: 1)) ??
        (throw StateError('Failed to create transition image.'));
    addTearDown(image.dispose);
    final Completer<ImageInfo> pendingFrame = Completer<ImageInfo>();
    PaintingBinding.instance.imageCache.putIfAbsent(
      PixaProvider(request: request.copyWith(targetSize: target)),
      () => OneFrameImageStreamCompleter(pendingFrame.future),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 1),
          child: PixaImage(
            width: 1,
            height: 1,
            request: request,
            transitionDuration: const Duration(milliseconds: 200),
          ),
        ),
      ),
    );
    await tester.pump();
    pendingFrame.complete(ImageInfo(image: image.clone()));
    await _pumpUntil(tester, find.byType(Opacity));

    Opacity opacity = tester.widget<Opacity>(find.byType(Opacity));
    expect(opacity.opacity, 0);

    await tester.pump(const Duration(milliseconds: 100));
    opacity = tester.widget<Opacity>(find.byType(Opacity));
    expect(opacity.opacity, inExclusiveRange(0, 1));

    await tester.pump(const Duration(milliseconds: 100));
    opacity = tester.widget<Opacity>(find.byType(Opacity));
    expect(opacity.opacity, 1);
  });

  testWidgets('PixaImage progress builder receives controller progress', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-progress-');
    final Completer<Uint8List> bytes = Completer<Uint8List>();
    final PixaController controller = PixaController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PixaImage(
          controller: controller,
          request: PixaRequest(
            source: PixaSource.custom('progress', () => bytes.future),
            cachePolicy: const PixaCachePolicy.noStore(),
          ),
          progressBuilder: (BuildContext context, PixaProgress? progress) {
            return Text(
              progress?.fraction?.toStringAsFixed(2) ?? 'none',
              key: const Key('progress'),
            );
          },
        ),
      ),
    );
    await tester.pump();

    controller.setState(
      const PixaLoading(
        progress: PixaProgress(
          requestId: 7,
          stage: PixaStage.fetch,
          receivedBytes: 1,
          expectedBytes: 4,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('0.25'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('PixaImage renders real pipeline progress before completion', (
    WidgetTester tester,
  ) async {
    final Completer<void> fetchEntered = Completer<void>();
    final Completer<PixaBytePayload> payload = Completer<PixaBytePayload>();
    await _configure(
      'pixa-widget-real-progress-',
      plugins: <PixaPlugin>[
        _ProgressFetcherPlugin(
          fetchEntered: fetchEntered,
          payload: payload.future,
        ),
      ],
    );
    final PixaController controller = PixaController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PixaImage(
          controller: controller,
          request: PixaRequest(
            source: PixaSource.custom(
              'test-progress',
              () async => throw StateError('plugin fetcher must run'),
            ),
            targetSize: const PixaTargetSize(width: 1, height: 1),
            cachePolicy: const PixaCachePolicy.noStore(),
            pluginExecutionPolicy:
                const PixaPluginExecutionPolicy.runtimeFirstWithDart(),
          ),
          progressBuilder: (BuildContext context, PixaProgress? progress) {
            return Text(
              progress?.message ?? 'waiting',
              key: const Key('real-progress'),
            );
          },
        ),
      ),
    );
    await tester.runAsync(
      () => fetchEntered.future.timeout(const Duration(seconds: 5)),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('plugin-progress'), findsOneWidget);
    expect(controller.state, isA<PixaLoading>());

    payload.complete(
      PixaBytePayload(bytes: _minimalGif(), mimeType: 'image/gif'),
    );
    await tester.runAsync(_allowAsyncWork);
    await _pumpUntil(tester, find.byType(RawImage));
  });

  testWidgets('Flutter Image receives Pixa pipeline progress while loading', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-image-progress-');
    final Completer<void> fetchStarted = Completer<void>();
    final Completer<Uint8List> bytes = Completer<Uint8List>();
    final List<PixaProgress> progressEvents = <PixaProgress>[];
    final PixaProvider provider = PixaProvider(
      request: PixaRequest(
        source: PixaSource.custom('image-progress', () {
          fetchStarted.complete();
          return bytes.future;
        }),
        targetSize: const PixaTargetSize(width: 1, height: 1),
        cachePolicy: const PixaCachePolicy.noStore(),
      ),
      onProgress: progressEvents.add,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(width: 1, height: 1, child: Image(image: provider)),
      ),
    );
    await tester.runAsync(
      () => fetchStarted.future.timeout(const Duration(seconds: 5)),
    );
    bytes.complete(_minimalGif());
    await tester.runAsync(_allowAsyncWork);
    await _pumpUntil(tester, find.byType(RawImage));

    expect(progressEvents, isNotEmpty);
  });

  testWidgets('PixaImage renders progressive preview from load progress', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-progressive-preview-');
    final Completer<Uint8List> bytes = Completer<Uint8List>();
    final PixaController controller = PixaController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PixaImage(
          controller: controller,
          request: PixaRequest(
            source: PixaSource.custom(
              'progressive-preview',
              () => bytes.future,
            ),
            cachePolicy: const PixaCachePolicy.noStore(),
          ),
          placeholder: const PixaPlaceholder.widget(
            SizedBox(key: Key('placeholder')),
          ),
        ),
      ),
    );
    await tester.pump();

    controller.setState(
      PixaLoading(
        progress: PixaProgress(
          requestId: 8,
          stage: PixaStage.fetch,
          receivedBytes: 24,
          expectedBytes: 48,
          progressivePreview: PixaProgressivePreview(
            bytes: _progressiveJpegWithScan(),
            mimeType: 'image/jpeg',
            sequence: 1,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const Key('placeholder')), findsNothing);
    expect(
      find.byWidgetPredicate(
        (Widget widget) => widget is Image && widget.image is MemoryImage,
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('PixaImage error builder retry reloads the provider generation', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-retry-');
    const PixaTargetSize layoutTarget = PixaTargetSize(width: 1, height: 1);
    final PixaController controller = PixaController();
    addTearDown(controller.dispose);
    final ui.Image retryImage =
        await tester.runAsync(() => createTestImage(width: 1, height: 1)) ??
        (throw StateError('Failed to create decoded retry image.'));
    addTearDown(retryImage.dispose);
    var attempts = 0;
    late final PixaRequest request;
    request = PixaRequest(
      source: PixaSource.custom('retry', () async {
        attempts += 1;
        throw StateError('transient failure');
      }),
      cachePolicy: const PixaCachePolicy.noStore(),
    );
    controller.addListener(() {
      if (controller.generation == 1) {
        _seedDecodedCacheSync(
          request.copyWith(targetSize: layoutTarget),
          generation: controller.generation,
          image: retryImage,
        );
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 1),
          child: PixaImage(
            controller: controller,
            width: 1,
            height: 1,
            request: request,
            errorBuilder:
                (
                  BuildContext context,
                  PixaFailure failure,
                  VoidCallback retry,
                ) {
                  return TextButton(
                    key: const Key('retry'),
                    onPressed: retry,
                    child: const Text('retry'),
                  );
                },
          ),
        ),
      ),
    );
    await tester.runAsync(_allowAsyncWork);
    await tester.pump();

    expect(find.byKey(const Key('retry')), findsOneWidget);
    expect(attempts, 1);

    await tester.tap(find.byKey(const Key('retry')));
    await tester.pump();
    await _pumpUntil(tester, find.byType(RawImage));

    expect(tester.takeException(), isNull);
    expect(find.byType(RawImage), findsOneWidget);
    expect(controller.generation, 1);
  });

  testWidgets('PixaImage detaches external controller on dispose', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-dispose-');
    final PixaController controller = PixaController();
    addTearDown(controller.dispose);
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('dispose', () async {
        throw StateError('decoded cache should satisfy this widget test');
      }),
      cachePolicy: const PixaCachePolicy.noStore(),
    );
    await _seedDecodedCache(tester, request);

    await tester.pumpWidget(
      MaterialApp(
        home: PixaImage(controller: controller, request: request),
      ),
    );
    await tester.pump();

    expect(controller.isAttached, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    expect(controller.isAttached, isFalse);
  });

  testWidgets(
    'PixaImage disposal preserves pending work for an external controller',
    (WidgetTester tester) async {
      await _configure('pixa-widget-external-pending-dispose-');
      final Completer<Uint8List> bytes = Completer<Uint8List>();
      final PixaController controller = PixaController();
      addTearDown(controller.dispose);
      var sourceLoads = 0;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('external-pending-dispose', () {
          sourceLoads += 1;
          return bytes.future;
        }),
        targetSize: const PixaTargetSize(width: 1, height: 1),
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: PixaImage(controller: controller, request: request),
        ),
      );
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();

      expect(sourceLoads, 1);
      final Image initialImage = tester.widget<Image>(find.byType(Image));
      final PixaProvider provider = initialImage.image as PixaProvider;
      final ImageStreamCompleter completer = PaintingBinding.instance.imageCache
          .putIfAbsent(
            provider,
            () => throw StateError('pending completer must already exist'),
          )!;
      expect(
        PaintingBinding.instance.imageCache.statusForKey(provider).pending,
        isTrue,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      expect(controller.isAttached, isFalse);
      expect(
        PaintingBinding.instance.imageCache.statusForKey(provider).pending,
        isTrue,
      );
      expect(
        PaintingBinding.instance.imageCache.putIfAbsent(
          provider,
          () => throw StateError('external pending work must be preserved'),
        ),
        same(completer),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: PixaImage(controller: controller, request: request),
        ),
      );
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();

      expect(sourceLoads, 1);
      final Image reattachedImage = tester.widget<Image>(find.byType(Image));
      expect(reattachedImage.image, provider);
      expect(
        PaintingBinding.instance.imageCache.putIfAbsent(
          provider,
          () => throw StateError('reattached widget must reuse pending work'),
        ),
        same(completer),
      );

      bytes.complete(_minimalGif());
      await tester.runAsync(_allowAsyncWork);
      await _pumpUntil(tester, find.byType(RawImage));
    },
  );

  testWidgets(
    'PixaImage pause and cancel evict pending decoded work for external controller',
    (WidgetTester tester) async {
      await _configure('pixa-widget-controller-active-work-');
      final Completer<Uint8List> bytes = Completer<Uint8List>();
      final PixaController controller = PixaController();
      addTearDown(controller.dispose);
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('controller-active-work', () => bytes.future),
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: PixaImage(
            controller: controller,
            request: request,
            placeholder: const PixaPlaceholder.widget(
              SizedBox(key: Key('controller-placeholder')),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final Image initialImage = tester.widget<Image>(find.byType(Image));
      final PixaProvider provider = initialImage.image as PixaProvider;
      expect(PaintingBinding.instance.imageCache.containsKey(provider), isTrue);

      controller.pause();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(Image), findsNothing);
      expect(find.byKey(const Key('controller-placeholder')), findsOneWidget);
      expect(
        PaintingBinding.instance.imageCache.containsKey(provider),
        isFalse,
      );

      controller.resume();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(Image), findsOneWidget);
      expect(PaintingBinding.instance.imageCache.containsKey(provider), isTrue);

      controller.cancel();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(Image), findsNothing);
      expect(
        PaintingBinding.instance.imageCache.containsKey(provider),
        isFalse,
      );

      bytes.complete(_progressiveJpegWithScan());
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'PixaImage updates controller visibility when scrolled offscreen',
    (WidgetTester tester) async {
      await _configure('pixa-widget-scroll-');
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final PixaController controller = PixaController();
      addTearDown(controller.dispose);
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('scroll', () async {
          throw StateError('decoded cache should satisfy this widget test');
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      await _seedDecodedCache(tester, request);

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            height: 100,
            child: SingleChildScrollView(
              controller: scrollController,
              child: Column(
                children: <Widget>[
                  SizedBox(
                    height: 60,
                    child: PixaImage(controller: controller, request: request),
                  ),
                  const SizedBox(height: 600),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(controller.isVisible, isTrue);

      scrollController.jumpTo(200);
      await tester.pump();
      await tester.pump();

      expect(controller.isVisible, isFalse);

      scrollController.jumpTo(0);
      await tester.pump();
      await tester.pump();

      expect(controller.isVisible, isTrue);
    },
  );

  testWidgets(
    'PixaImage owned controller does not rebuild on scroll visibility',
    (WidgetTester tester) async {
      await _configure('pixa-widget-owned-scroll-');
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final Completer<Uint8List> bytes = Completer<Uint8List>();
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('owned-scroll', () => bytes.future),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      var placeholderBuilds = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            height: 100,
            child: SingleChildScrollView(
              controller: scrollController,
              child: Column(
                children: <Widget>[
                  SizedBox(
                    height: 60,
                    child: PixaImage(
                      request: request,
                      placeholder: PixaPlaceholder.widget(
                        _BuildCounter(
                          onBuild: () => placeholderBuilds++,
                          child: const SizedBox(key: Key('owned-placeholder')),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 600),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final int initialBuilds = placeholderBuilds;

      scrollController.jumpTo(200);
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('owned-placeholder')), findsOneWidget);
      expect(placeholderBuilds, initialBuilds);
    },
  );

  testWidgets('PixaImage evaluates deferral with the scrollable context', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-scroll-context-');
    final ScrollController scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    final Completer<Uint8List> bytes = Completer<Uint8List>();
    final List<BuildContext> recommendationContexts = <BuildContext>[];

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 100,
          child: SingleChildScrollView(
            controller: scrollController,
            physics: _ControlledDeferredLoadingPhysics(
              shouldDefer: () => false,
              onRecommendation: () {},
              onContext: recommendationContexts.add,
            ),
            child: Column(
              children: <Widget>[
                PixaImage(
                  width: 40,
                  height: 40,
                  request: PixaRequest(
                    source: PixaSource.custom(
                      'scroll-context',
                      () => bytes.future,
                    ),
                    cachePolicy: const PixaCachePolicy.noStore(),
                  ),
                ),
                const SizedBox(height: 600),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      recommendationContexts,
      contains(same(scrollController.position.context.notificationContext)),
    );
  });

  testWidgets(
    'PixaImage keeps horizontal carousel work active while scrolling',
    (WidgetTester tester) async {
      await _configure('pixa-widget-horizontal-scroll-');
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final Completer<Uint8List> bytes = Completer<Uint8List>();
      var shouldDefer = false;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('horizontal-scroll', () => bytes.future),
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 100,
            height: 100,
            child: SingleChildScrollView(
              controller: scrollController,
              scrollDirection: Axis.horizontal,
              physics: _ControlledDeferredLoadingPhysics(
                shouldDefer: () => shouldDefer,
                onRecommendation: () {},
              ),
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 40,
                    height: 40,
                    child: PixaImage(
                      width: 40,
                      height: 40,
                      request: request,
                      placeholder: const PixaPlaceholder.widget(
                        SizedBox(key: Key('horizontal-placeholder')),
                      ),
                    ),
                  ),
                  const SizedBox(width: 600),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();

      final Image initialImage = tester.widget<Image>(find.byType(Image));
      final PixaProvider provider = initialImage.image as PixaProvider;
      expect(
        PaintingBinding.instance.imageCache.statusForKey(provider).pending,
        isTrue,
      );

      shouldDefer = true;
      scrollController.position.isScrollingNotifier.value = true;
      await tester.pump();
      await tester.pump();

      expect(find.byType(Image), findsOneWidget);
      expect(find.byKey(const Key('horizontal-placeholder')), findsOneWidget);
      expect(
        PaintingBinding.instance.imageCache.statusForKey(provider).pending,
        isTrue,
      );

      bytes.complete(_minimalGif());
      await tester.runAsync(_allowAsyncWork);
      await _pumpUntil(tester, find.byType(RawImage));
      await tester.pump();
    },
  );

  testWidgets(
    'PixaImage starts horizontal carousel loads during fast scrolling',
    (WidgetTester tester) async {
      await _configure('pixa-widget-horizontal-prefetch-');
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final Completer<Uint8List> bytes = Completer<Uint8List>();
      var sourceLoads = 0;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('horizontal-prefetch', () {
          sourceLoads += 1;
          return bytes.future;
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 100,
            height: 100,
            child: SingleChildScrollView(
              controller: scrollController,
              scrollDirection: Axis.horizontal,
              physics: _ControlledDeferredLoadingPhysics(
                shouldDefer: () => true,
                onRecommendation: () {},
              ),
              child: SizedBox(
                width: 600,
                height: 40,
                child: PixaImage(width: 40, height: 40, request: request),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();

      expect(sourceLoads, 1);
      bytes.complete(_minimalGif());
      await tester.runAsync(_allowAsyncWork);
      await _pumpUntil(tester, find.byType(RawImage));
      await tester.pump();
    },
  );

  testWidgets(
    'PixaImage suspends pending owned work during deferred scrolling and resumes on activity stop',
    (WidgetTester tester) async {
      final List<PixaEvent> events = <PixaEvent>[];
      await _configure(
        'pixa-widget-deferred-scroll-',
        observers: <PixaObserver>[PixaCallbackObserver(events.add)],
      );
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final Completer<Uint8List> bytes = Completer<Uint8List>();
      var sourceLoads = 0;
      var recommendations = 0;
      var shouldDefer = false;
      PixaFailure? observedFailure;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('deferred-scroll', () {
          sourceLoads += 1;
          return bytes.future;
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            height: 100,
            child: SingleChildScrollView(
              controller: scrollController,
              physics: _ControlledDeferredLoadingPhysics(
                shouldDefer: () => shouldDefer,
                onRecommendation: () => recommendations += 1,
              ),
              child: Column(
                children: <Widget>[
                  SizedBox(
                    width: 40,
                    height: 40,
                    child: PixaImage(
                      width: 40,
                      height: 40,
                      request: request,
                      placeholder: const PixaPlaceholder.widget(
                        SizedBox(key: Key('deferred-placeholder')),
                      ),
                      errorBuilder:
                          (
                            BuildContext context,
                            PixaFailure failure,
                            VoidCallback retry,
                          ) {
                            observedFailure = failure;
                            return const SizedBox(key: Key('deferred-error'));
                          },
                    ),
                  ),
                  const SizedBox(height: 600),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();

      expect(sourceLoads, 1);
      final Image initialImage = tester.widget<Image>(find.byType(Image));
      final PixaProvider provider = initialImage.image as PixaProvider;
      expect(
        PaintingBinding.instance.imageCache.statusForKey(provider).pending,
        isTrue,
      );

      recommendations = 0;
      shouldDefer = true;
      scrollController.jumpTo(10);
      await tester.pump();
      await tester.pump();

      expect(recommendations, 1);
      expect(find.byType(Image), findsNothing);
      expect(find.byKey(const Key('deferred-placeholder')), findsOneWidget);
      expect(
        PaintingBinding.instance.imageCache.statusForKey(provider).pending,
        isFalse,
      );
      expect(
        PaintingBinding.instance.imageCache.statusForKey(provider).live,
        isFalse,
      );

      scrollController.position.isScrollingNotifier.value = true;
      await tester.pump();
      shouldDefer = false;
      scrollController.position.isScrollingNotifier.value = false;
      await tester.pump();
      await tester.pump();

      expect(find.byType(Image), findsOneWidget);
      expect(
        PaintingBinding.instance.imageCache.statusForKey(provider).pending,
        isTrue,
      );

      bytes.complete(_minimalGif());
      await tester.runAsync(_allowAsyncWork);
      await _pumpUntil(tester, find.byType(RawImage));
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();
      expect(sourceLoads, 2);
      expect(observedFailure, isNull);
      expect(
        events.where((PixaEvent event) => event.name == 'request.complete'),
        isNotEmpty,
      );
      expect(
        events.where((PixaEvent event) => event.name == 'decode.complete'),
        isNotEmpty,
      );
      expect(find.byType(RawImage), findsOneWidget);
    },
  );

  testWidgets(
    'PixaImage keeps failed UI visible during scroll deferral when tap retry is disabled',
    (WidgetTester tester) async {
      await _configure('pixa-widget-deferred-failure-');
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      var shouldDefer = false;
      var sourceLoads = 0;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('deferred-failure', () async {
          sourceLoads += 1;
          throw StateError('expected deferred failure');
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            height: 100,
            child: SingleChildScrollView(
              controller: scrollController,
              physics: _ControlledDeferredLoadingPhysics(
                shouldDefer: () => shouldDefer,
                onRecommendation: () {},
              ),
              child: Column(
                children: <Widget>[
                  SizedBox(
                    width: 40,
                    height: 40,
                    child: PixaImage(
                      width: 40,
                      height: 40,
                      request: request,
                      tapToRetry: false,
                      placeholder: const PixaPlaceholder.widget(
                        SizedBox(key: Key('failed-deferred-placeholder')),
                      ),
                      errorBuilder:
                          (
                            BuildContext context,
                            PixaFailure failure,
                            VoidCallback retry,
                          ) {
                            return TextButton(
                              key: const Key('failed-deferred-retry'),
                              onPressed: retry,
                              child: const Text('retry'),
                            );
                          },
                    ),
                  ),
                  const SizedBox(height: 600),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await _pumpUntil(tester, find.byKey(const Key('failed-deferred-retry')));
      await tester.pump();

      expect(sourceLoads, 1);
      expect(find.byKey(const Key('failed-deferred-retry')), findsOneWidget);

      shouldDefer = true;
      scrollController.position.isScrollingNotifier.value = true;
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('failed-deferred-retry')), findsOneWidget);
      expect(
        find.byKey(const Key('failed-deferred-placeholder')),
        findsNothing,
      );
      expect(sourceLoads, 1);
    },
  );

  testWidgets(
    'PixaImage defers a replacement request after the previous provider failed',
    (WidgetTester tester) async {
      await _configure('pixa-widget-deferred-failed-replacement-');
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final Completer<Uint8List> replacementBytes = Completer<Uint8List>();
      var shouldDefer = false;
      var replacementLoads = 0;
      PixaRequest currentRequest = PixaRequest(
        source: PixaSource.custom('failed-before-replacement', () async {
          throw StateError('expected replacement precursor failure');
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      final PixaRequest replacementRequest = PixaRequest(
        source: PixaSource.custom('deferred-replacement', () {
          replacementLoads += 1;
          return replacementBytes.future;
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      late StateSetter updateHost;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              updateHost = setState;
              return SizedBox(
                height: 100,
                child: SingleChildScrollView(
                  controller: scrollController,
                  physics: _ControlledDeferredLoadingPhysics(
                    shouldDefer: () => shouldDefer,
                    onRecommendation: () {},
                  ),
                  child: Column(
                    children: <Widget>[
                      SizedBox(
                        width: 40,
                        height: 40,
                        child: PixaImage(
                          width: 40,
                          height: 40,
                          request: currentRequest,
                          placeholder: const PixaPlaceholder.widget(
                            SizedBox(
                              key: Key('replacement-deferred-placeholder'),
                            ),
                          ),
                          errorBuilder:
                              (
                                BuildContext context,
                                PixaFailure failure,
                                VoidCallback retry,
                              ) {
                                return const SizedBox(
                                  key: Key('replacement-precursor-error'),
                                );
                              },
                        ),
                      ),
                      const SizedBox(height: 600),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await _pumpUntil(
        tester,
        find.byKey(const Key('replacement-precursor-error')),
      );

      shouldDefer = true;
      scrollController.position.isScrollingNotifier.value = true;
      await tester.pump();
      updateHost(() => currentRequest = replacementRequest);
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();

      expect(replacementLoads, 0);
      expect(
        find.byKey(const Key('replacement-deferred-placeholder')),
        findsOneWidget,
      );
      expect(find.byType(Image), findsNothing);

      shouldDefer = false;
      scrollController.position.isScrollingNotifier.value = false;
      await tester.pump();
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();

      expect(replacementLoads, 1);
      expect(find.byType(Image), findsOneWidget);

      replacementBytes.complete(_minimalGif());
      await tester.runAsync(_allowAsyncWork);
      await _pumpUntil(tester, find.byType(RawImage));
    },
  );

  testWidgets(
    'PixaImage shares one deferred-loading recommendation across owned items',
    (WidgetTester tester) async {
      await _configure('pixa-widget-shared-scroll-defer-');
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final List<Completer<Uint8List>> bytes =
          List<Completer<Uint8List>>.generate(3, (_) => Completer<Uint8List>());
      var sourceLoads = 0;
      var recommendations = 0;
      var shouldDefer = false;

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            height: 100,
            child: SingleChildScrollView(
              controller: scrollController,
              physics: _ControlledDeferredLoadingPhysics(
                shouldDefer: () => shouldDefer,
                onRecommendation: () => recommendations += 1,
              ),
              child: Column(
                children: <Widget>[
                  for (var index = 0; index < bytes.length; index++)
                    SizedBox(
                      width: 40,
                      height: 40,
                      child: PixaImage(
                        request: PixaRequest(
                          source: PixaSource.custom(
                            'shared-scroll-defer-$index',
                            () {
                              sourceLoads += 1;
                              return bytes[index].future;
                            },
                          ),
                          cachePolicy: const PixaCachePolicy.noStore(),
                        ),
                        placeholder: PixaPlaceholder.widget(
                          SizedBox(key: Key('shared-placeholder-$index')),
                        ),
                      ),
                    ),
                  const SizedBox(height: 600),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();

      expect(sourceLoads, 3);
      recommendations = 0;
      shouldDefer = true;
      scrollController.jumpTo(10);
      await tester.pump();
      await tester.pump();

      expect(recommendations, 1);
      expect(find.byType(Image), findsNothing);
      for (var index = 0; index < bytes.length; index++) {
        expect(find.byKey(Key('shared-placeholder-$index')), findsOneWidget);
      }
    },
  );

  testWidgets(
    'PixaImage keeps a decoded cache hit visible during initial deferral',
    (WidgetTester tester) async {
      await _configure('pixa-widget-deferred-cache-hit-');
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('deferred-cache-hit', () async {
          throw StateError('decoded cache should satisfy this widget test');
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      const PixaTargetSize target = PixaTargetSize(width: 1, height: 1);
      final PixaProvider provider = PixaProvider(
        request: request.copyWith(targetSize: target),
      );
      await _seedDecodedCache(tester, provider.request);
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();
      expect(
        PaintingBinding.instance.imageCache.statusForKey(provider).keepAlive,
        isTrue,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 1),
            child: SizedBox(
              height: 100,
              child: SingleChildScrollView(
                controller: scrollController,
                physics: _ControlledDeferredLoadingPhysics(
                  shouldDefer: () => true,
                  onRecommendation: () {},
                ),
                child: Column(
                  children: <Widget>[
                    SizedBox(
                      width: 1,
                      height: 1,
                      child: PixaImage(
                        width: 1,
                        height: 1,
                        request: request,
                        placeholder: const PixaPlaceholder.widget(
                          SizedBox(key: Key('cache-hit-placeholder')),
                        ),
                      ),
                    ),
                    const SizedBox(height: 600),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpUntil(tester, find.byType(RawImage));

      expect(find.byType(RawImage), findsOneWidget);
      expect(find.byKey(const Key('cache-hit-placeholder')), findsNothing);
      expect(
        PaintingBinding.instance.imageCache.statusForKey(provider).keepAlive,
        isTrue,
      );
    },
  );

  testWidgets(
    'PixaImage keeps its primary frame visible after scrolling defers new work',
    (WidgetTester tester) async {
      await _configure('pixa-widget-deferred-primary-frame-');
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      var shouldDefer = false;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('deferred-primary-frame', () async {
          throw StateError('decoded cache should satisfy this widget test');
        }),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      await _seedDecodedCache(
        tester,
        request.copyWith(targetSize: const PixaTargetSize(width: 1, height: 1)),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 1),
            child: SizedBox(
              height: 100,
              child: SingleChildScrollView(
                controller: scrollController,
                physics: _ControlledDeferredLoadingPhysics(
                  shouldDefer: () => shouldDefer,
                  onRecommendation: () {},
                ),
                child: Column(
                  children: <Widget>[
                    SizedBox(
                      width: 1,
                      height: 1,
                      child: PixaImage(
                        width: 1,
                        height: 1,
                        request: request,
                        placeholder: const PixaPlaceholder.widget(
                          SizedBox(key: Key('primary-frame-placeholder')),
                        ),
                      ),
                    ),
                    const SizedBox(height: 600),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpUntil(tester, find.byType(RawImage));

      shouldDefer = true;
      scrollController.jumpTo(10);
      await tester.pump();
      await tester.pump();

      expect(find.byType(RawImage), findsOneWidget);
      expect(find.byKey(const Key('primary-frame-placeholder')), findsNothing);
    },
  );

  testWidgets(
    'PixaImage deferral preserves an external shared-key consumer and completer',
    (WidgetTester tester) async {
      final List<PixaEvent> events = <PixaEvent>[];
      await _configure(
        'pixa-widget-deferred-shared-key-',
        observers: <PixaObserver>[PixaCallbackObserver(events.add)],
      );
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final PixaController externalController = PixaController();
      addTearDown(externalController.dispose);
      final Completer<Uint8List> bytes = Completer<Uint8List>();
      var sourceLoads = 0;
      var shouldDefer = false;
      PixaFailure? observedFailure;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('deferred-shared-key', () {
          sourceLoads += 1;
          return bytes.future;
        }),
        targetSize: const PixaTargetSize(width: 1, height: 1),
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            height: 100,
            child: SingleChildScrollView(
              controller: scrollController,
              physics: _ControlledDeferredLoadingPhysics(
                shouldDefer: () => shouldDefer,
                onRecommendation: () {},
              ),
              child: Column(
                children: <Widget>[
                  PixaImage(
                    key: const Key('owned-shared-image'),
                    width: 1,
                    height: 1,
                    request: request,
                    placeholder: const PixaPlaceholder.widget(
                      SizedBox(key: Key('owned-shared-placeholder')),
                    ),
                    errorBuilder:
                        (
                          BuildContext context,
                          PixaFailure failure,
                          VoidCallback retry,
                        ) {
                          observedFailure = failure;
                          return const SizedBox(key: Key('shared-error'));
                        },
                  ),
                  PixaImage(
                    key: const Key('external-shared-image'),
                    controller: externalController,
                    width: 1,
                    height: 1,
                    request: request,
                    placeholder: const PixaPlaceholder.widget(
                      SizedBox(key: Key('external-shared-placeholder')),
                    ),
                    errorBuilder:
                        (
                          BuildContext context,
                          PixaFailure failure,
                          VoidCallback retry,
                        ) {
                          observedFailure = failure;
                          return const SizedBox(key: Key('shared-error'));
                        },
                  ),
                  const SizedBox(height: 600),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();

      expect(sourceLoads, 1);
      final Image externalImage = tester.widget<Image>(
        find.descendant(
          of: find.byKey(const Key('external-shared-image')),
          matching: find.byType(Image),
        ),
      );
      final PixaProvider provider = externalImage.image as PixaProvider;
      final ImageStreamCompleter completer = PaintingBinding.instance.imageCache
          .putIfAbsent(
            provider,
            () => throw StateError('shared completer must already exist'),
          )!;

      shouldDefer = true;
      scrollController.position.isScrollingNotifier.value = true;
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('owned-shared-placeholder')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('external-shared-image')),
          matching: find.byType(Image),
        ),
        findsOneWidget,
      );
      expect(sourceLoads, 1);
      expect(
        PaintingBinding.instance.imageCache.putIfAbsent(
          provider,
          () => throw StateError('live shared completer must be preserved'),
        ),
        same(completer),
      );

      shouldDefer = false;
      scrollController.position.isScrollingNotifier.value = false;
      await tester.pump();
      await tester.pump();

      expect(find.byType(Image), findsNWidgets(2));
      expect(sourceLoads, 1);
      expect(
        PaintingBinding.instance.imageCache.putIfAbsent(
          provider,
          () => throw StateError('resumed item must reuse shared completer'),
        ),
        same(completer),
      );

      bytes.complete(_minimalGif());
      await tester.runAsync(_allowAsyncWork);
      await _pumpUntil(tester, find.byType(RawImage));
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();
      expect(
        find.byType(RawImage),
        findsNWidgets(2),
        reason:
            'failure=$observedFailure events=${events.map((PixaEvent event) => event.name).toList()} status=${PaintingBinding.instance.imageCache.statusForKey(provider)}',
      );
      expect(sourceLoads, 1);
    },
  );

  testWidgets(
    'PixaImage disposed during deferral does not resume source work',
    (WidgetTester tester) async {
      await _configure('pixa-widget-deferred-dispose-');
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final Completer<Uint8List> bytes = Completer<Uint8List>();
      var sourceLoads = 0;
      var recommendations = 0;
      var shouldDefer = false;
      var showImage = true;
      late StateSetter setHostState;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('deferred-dispose', () {
          sourceLoads += 1;
          return bytes.future;
        }),
        targetSize: const PixaTargetSize(width: 1, height: 1),
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              setHostState = setState;
              return SizedBox(
                height: 100,
                child: SingleChildScrollView(
                  controller: scrollController,
                  physics: _ControlledDeferredLoadingPhysics(
                    shouldDefer: () => shouldDefer,
                    onRecommendation: () => recommendations += 1,
                  ),
                  child: Column(
                    children: <Widget>[
                      if (showImage)
                        PixaImage(
                          width: 1,
                          height: 1,
                          request: request,
                          placeholder: const PixaPlaceholder.widget(
                            SizedBox(key: Key('dispose-deferred-placeholder')),
                          ),
                        ),
                      const SizedBox(height: 600),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();
      expect(sourceLoads, 1);

      shouldDefer = true;
      scrollController.position.isScrollingNotifier.value = true;
      await tester.pump();
      expect(
        find.byKey(const Key('dispose-deferred-placeholder')),
        findsOneWidget,
      );

      setHostState(() => showImage = false);
      await tester.pump();
      recommendations = 0;
      shouldDefer = false;
      scrollController.position.isScrollingNotifier.value = false;
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();

      expect(recommendations, 0);
      expect(sourceLoads, 1);
      expect(find.byType(PixaImage), findsNothing);
    },
  );

  testWidgets(
    'PixaImage resumes only the latest request after a deferred replacement',
    (WidgetTester tester) async {
      await _configure('pixa-widget-deferred-request-replacement-');
      final ScrollController scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final Completer<Uint8List> firstBytes = Completer<Uint8List>();
      final Completer<Uint8List> secondBytes = Completer<Uint8List>();
      var firstLoads = 0;
      var secondLoads = 0;
      var shouldDefer = false;
      PixaFailure? observedFailure;
      final PixaRequest firstRequest = PixaRequest(
        source: PixaSource.custom('deferred-request-first', () {
          firstLoads += 1;
          return firstBytes.future;
        }),
        targetSize: const PixaTargetSize(width: 1, height: 1),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      final PixaRequest secondRequest = PixaRequest(
        source: PixaSource.custom('deferred-request-second', () {
          secondLoads += 1;
          return secondBytes.future;
        }),
        targetSize: const PixaTargetSize(width: 1, height: 1),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      PixaRequest currentRequest = firstRequest;
      late StateSetter setHostState;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              setHostState = setState;
              return SizedBox(
                height: 100,
                child: SingleChildScrollView(
                  controller: scrollController,
                  physics: _ControlledDeferredLoadingPhysics(
                    shouldDefer: () => shouldDefer,
                    onRecommendation: () {},
                  ),
                  child: Column(
                    children: <Widget>[
                      PixaImage(
                        width: 1,
                        height: 1,
                        request: currentRequest,
                        placeholder: const PixaPlaceholder.widget(
                          SizedBox(key: Key('replacement-placeholder')),
                        ),
                        errorBuilder:
                            (
                              BuildContext context,
                              PixaFailure failure,
                              VoidCallback retry,
                            ) {
                              observedFailure = failure;
                              return const SizedBox(
                                key: Key('replacement-error'),
                              );
                            },
                      ),
                      const SizedBox(height: 600),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();
      expect(firstLoads, 1);
      expect(secondLoads, 0);

      shouldDefer = true;
      scrollController.position.isScrollingNotifier.value = true;
      await tester.pump();
      setHostState(() => currentRequest = secondRequest);
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();

      expect(firstLoads, 1);
      expect(secondLoads, 0);
      expect(find.byKey(const Key('replacement-placeholder')), findsOneWidget);

      shouldDefer = false;
      scrollController.position.isScrollingNotifier.value = false;
      await tester.pump();
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();
      expect(firstLoads, 1);
      expect(secondLoads, 1);

      secondBytes.complete(_minimalGif());
      await tester.runAsync(_allowAsyncWork);
      await _pumpUntil(tester, find.byType(RawImage));
      await tester.runAsync(_allowAsyncWork);
      await tester.pump();

      expect(observedFailure, isNull);
      expect(find.byType(RawImage), findsOneWidget);
      expect(firstLoads, 1);
      expect(secondLoads, 1);
      firstBytes.complete(_minimalGif());
    },
  );

  testWidgets(
    'PixaImage replaces its scroll coordinator without stale callbacks',
    (WidgetTester tester) async {
      await _configure('pixa-widget-scroll-position-replacement-');
      final ScrollController firstController = ScrollController();
      final ScrollController secondController = ScrollController();
      addTearDown(firstController.dispose);
      addTearDown(secondController.dispose);
      final Completer<Uint8List> bytes = Completer<Uint8List>();
      final GlobalKey imageKey = GlobalKey();
      var firstRecommendations = 0;
      var secondRecommendations = 0;
      var shouldDefer = false;
      var useFirstPosition = true;
      late StateSetter setHostState;
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom(
          'scroll-position-replacement',
          () => bytes.future,
        ),
        targetSize: const PixaTargetSize(width: 1, height: 1),
        cachePolicy: const PixaCachePolicy.noStore(),
      );

      Widget image() => PixaImage(
        key: imageKey,
        width: 1,
        height: 1,
        request: request,
        placeholder: const PixaPlaceholder.widget(
          SizedBox(key: Key('position-replacement-placeholder')),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              setHostState = setState;
              return Column(
                children: <Widget>[
                  SizedBox(
                    height: 100,
                    child: SingleChildScrollView(
                      controller: firstController,
                      physics: _ControlledDeferredLoadingPhysics(
                        shouldDefer: () => shouldDefer,
                        onRecommendation: () => firstRecommendations += 1,
                      ),
                      child: Column(
                        children: <Widget>[
                          if (useFirstPosition) image(),
                          const SizedBox(height: 600),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 100,
                    child: SingleChildScrollView(
                      controller: secondController,
                      physics: _ControlledDeferredLoadingPhysics(
                        shouldDefer: () => shouldDefer,
                        onRecommendation: () => secondRecommendations += 1,
                      ),
                      child: Column(
                        children: <Widget>[
                          if (!useFirstPosition) image(),
                          const SizedBox(height: 600),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
      await tester.pump();

      setHostState(() => useFirstPosition = false);
      await tester.pump();
      await tester.pump();
      firstRecommendations = 0;
      secondRecommendations = 0;
      shouldDefer = true;

      firstController.jumpTo(10);
      await tester.pump();
      await tester.pump();
      expect(firstRecommendations, 0);
      expect(find.byType(Image), findsOneWidget);

      secondController.jumpTo(10);
      await tester.pump();
      await tester.pump();
      expect(secondRecommendations, 1);
      expect(
        find.byKey(const Key('position-replacement-placeholder')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('PixaImage ignores stale visibility callbacks after disposal', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-stale-visibility-');
    final ScrollController scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    final PixaController controller = PixaController();
    addTearDown(controller.dispose);
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('stale-visibility', () async {
        throw StateError('decoded cache should satisfy this widget test');
      }),
      cachePolicy: const PixaCachePolicy.noStore(),
    );
    await _seedDecodedCache(tester, request);

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 100,
          child: SingleChildScrollView(
            controller: scrollController,
            child: Column(
              children: <Widget>[
                SizedBox(
                  height: 60,
                  child: PixaImage(controller: controller, request: request),
                ),
                const SizedBox(height: 600),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    scrollController.jumpTo(200);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(controller.isAttached, isFalse);
  });

  testWidgets('PixaImage forwards gapless playback to Flutter Image', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-gapless-');
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('gapless', () async {
        throw StateError('decoded cache should satisfy this widget test');
      }),
      cachePolicy: const PixaCachePolicy.noStore(),
    );
    await _seedDecodedCache(tester, request);

    await tester.pumpWidget(
      MaterialApp(home: PixaImage(gaplessPlayback: true, request: request)),
    );
    await tester.pump();

    final Image image = tester.widget<Image>(find.byType(Image).first);
    expect(image.gaplessPlayback, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('PixaImage derives target size from layout and DPR', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-layout-target-');
    final Completer<Uint8List> bytes = Completer<Uint8List>();
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('layout-target', () => bytes.future),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 2),
          child: Center(
            child: SizedBox(
              width: 80,
              height: 40,
              child: PixaImage(request: request),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final Image image = tester.widget<Image>(find.byType(Image).first);
    final PixaProvider provider = image.image as PixaProvider;
    expect(
      provider.request.targetSize,
      const PixaTargetSize(width: 160, height: 80),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'PixaImage reuses provider across semantically equal request rebuilds',
    (WidgetTester tester) async {
      await _configure('pixa-widget-provider-rebuild-');
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom(
          'provider-rebuild',
          () async => _minimalGif(),
        ),
        targetSize: const PixaTargetSize(width: 1, height: 1),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      final ui.Image cachedImage =
          await tester.runAsync(() => createTestImage(width: 1, height: 1)) ??
          (throw StateError('Failed to create provider rebuild image.'));
      addTearDown(cachedImage.dispose);
      _seedDecodedCacheSync(request, image: cachedImage);
      late StateSetter rebuild;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuild = setState;
              return SizedBox(
                width: 40,
                height: 40,
                child: PixaImage(request: request.copyWith()),
              );
            },
          ),
        ),
      );
      await tester.pump();
      final PixaProvider first =
          tester.widget<Image>(find.byType(Image)).image as PixaProvider;
      final Element firstImageElement = tester.element(find.byType(Image));

      for (var rebuildIndex = 0; rebuildIndex < 256; rebuildIndex += 1) {
        rebuild(() {});
        await tester.pump();
        final PixaProvider current =
            tester.widget<Image>(find.byType(Image)).image as PixaProvider;
        expect(current, same(first), reason: 'rebuild $rebuildIndex');
        expect(
          tester.element(find.byType(Image)),
          same(firstImageElement),
          reason: 'stream rebuild $rebuildIndex',
        );
      }

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'PixaImage ignores animation options without an animation controller',
    (WidgetTester tester) async {
      await _configure('pixa-widget-animation-options-');
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom(
          'animation-options',
          () async => _minimalGif(),
        ),
        targetSize: const PixaTargetSize(width: 1, height: 1),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      final ui.Image cachedImage =
          await tester.runAsync(() => createTestImage(width: 1, height: 1)) ??
          (throw StateError('Failed to create animation options image.'));
      addTearDown(cachedImage.dispose);
      _seedDecodedCacheSync(request, image: cachedImage);
      var animationOptions = const PixaAnimationOptions();
      late StateSetter rebuild;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuild = setState;
              return PixaImage(
                request: request,
                animationOptions: animationOptions,
              );
            },
          ),
        ),
      );
      await tester.pump();
      final PixaProvider firstProvider =
          tester.widget<Image>(find.byType(Image)).image as PixaProvider;
      final Element firstImageElement = tester.element(find.byType(Image));

      rebuild(() {
        animationOptions = const PixaAnimationOptions(
          disposalPolicy: PixaAnimationDisposalPolicy.disposeDecodedFrames,
        );
      });
      await tester.pump();

      expect(
        tester.widget<Image>(find.byType(Image)).image,
        same(firstProvider),
      );
      expect(tester.element(find.byType(Image)), same(firstImageElement));
    },
  );

  testWidgets(
    'PixaImage replaces the stream lifecycle when request priority changes',
    (WidgetTester tester) async {
      await _configure('pixa-widget-provider-priority-');
      final PixaRequest lowPriorityRequest = PixaRequest(
        source: PixaSource.custom(
          'provider-priority',
          () async => _minimalGif(),
        ),
        targetSize: const PixaTargetSize(width: 1, height: 1),
        cachePolicy: const PixaCachePolicy.noStore(),
        priority: PixaPriority.low,
      );
      final ui.Image cachedImage =
          await tester.runAsync(() => createTestImage(width: 1, height: 1)) ??
          (throw StateError('Failed to create provider priority image.'));
      addTearDown(cachedImage.dispose);
      _seedDecodedCacheSync(lowPriorityRequest, image: cachedImage);
      PixaRequest currentRequest = lowPriorityRequest;
      late StateSetter rebuild;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuild = setState;
              return PixaImage(request: currentRequest);
            },
          ),
        ),
      );
      await tester.pump();
      final PixaProvider firstProvider =
          tester.widget<Image>(find.byType(Image)).image as PixaProvider;
      final Element firstImageElement = tester.element(find.byType(Image));

      rebuild(() {
        currentRequest = lowPriorityRequest.copyWith(
          priority: PixaPriority.immediate,
        );
      });
      await tester.pump();
      final PixaProvider promotedProvider =
          tester.widget<Image>(find.byType(Image)).image as PixaProvider;

      expect(promotedProvider, isNot(same(firstProvider)));
      expect(promotedProvider.request.priority, PixaPriority.immediate);
      expect(
        tester.element(find.byType(Image)),
        isNot(same(firstImageElement)),
      );
    },
  );

  testWidgets(
    'PixaImage recreates its Image stream when progress mode changes',
    (WidgetTester tester) async {
      await _configure('pixa-widget-progress-mode-');
      final PixaRequest request = PixaRequest(
        source: PixaSource.custom('progress-mode', () async => _minimalGif()),
        targetSize: const PixaTargetSize(width: 1, height: 1),
        cachePolicy: const PixaCachePolicy.noStore(),
      );
      final ui.Image cachedImage =
          await tester.runAsync(() => createTestImage(width: 1, height: 1)) ??
          (throw StateError('Failed to create progress mode image.'));
      addTearDown(cachedImage.dispose);
      _seedDecodedCacheSync(request, image: cachedImage);
      var showProgress = false;
      late StateSetter rebuild;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) {
              rebuild = setState;
              return PixaImage(
                request: request,
                progressBuilder: showProgress
                    ? (BuildContext context, PixaProgress? progress) =>
                          const SizedBox(key: Key('dynamic-progress'))
                    : null,
              );
            },
          ),
        ),
      );
      await tester.pump();
      final Element withoutProgress = tester.element(find.byType(Image));

      rebuild(() => showProgress = true);
      await tester.pump();
      final Element withProgress = tester.element(find.byType(Image));
      expect(withProgress, isNot(same(withoutProgress)));

      rebuild(() => showProgress = false);
      await tester.pump();
      expect(tester.element(find.byType(Image)), isNot(same(withProgress)));
    },
  );

  testWidgets('PixaImage ignores queued progress from a replaced request', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-stale-progress-');
    final Completer<Uint8List> firstBytes = Completer<Uint8List>();
    final Completer<Uint8List> secondBytes = Completer<Uint8List>();
    addTearDown(() {
      if (!firstBytes.isCompleted) {
        firstBytes.complete(_minimalGif());
      }
      if (!secondBytes.isCompleted) {
        secondBytes.complete(_minimalGif());
      }
    });
    final PixaController controller = PixaController();
    addTearDown(controller.dispose);
    final List<int?> publishedProgressRequestIds = <int?>[];
    controller.addListener(() {
      final PixaLoadState state = controller.state;
      if (state is PixaLoading) {
        publishedProgressRequestIds.add(state.progress?.requestId);
      }
    });
    final PixaRequest firstRequest = PixaRequest(
      source: PixaSource.custom(
        'stale-progress-first',
        () => firstBytes.future,
      ),
      targetSize: const PixaTargetSize(width: 1, height: 1),
      cachePolicy: const PixaCachePolicy.noStore(),
    );
    final PixaRequest secondRequest = PixaRequest(
      source: PixaSource.custom(
        'stale-progress-second',
        () => secondBytes.future,
      ),
      targetSize: const PixaTargetSize(width: 1, height: 1),
      cachePolicy: const PixaCachePolicy.noStore(),
    );
    PixaRequest currentRequest = firstRequest;
    late StateSetter rebuild;

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (BuildContext context, StateSetter setState) {
            rebuild = setState;
            return PixaImage(controller: controller, request: currentRequest);
          },
        ),
      ),
    );
    await tester.pump();
    final PixaProvider firstProvider =
        tester.widget<Image>(find.byType(Image)).image as PixaProvider;
    expect(firstProvider.onProgress, isNotNull);

    rebuild(() => currentRequest = secondRequest);
    await tester.pump();
    firstProvider.onProgress!(
      const PixaProgress(
        requestId: 4242,
        stage: PixaStage.fetch,
        receivedBytes: 1,
        expectedBytes: 2,
      ),
    );
    await tester.pump();

    expect(publishedProgressRequestIds, isNot(contains(4242)));
  });

  testWidgets('PixaImage applies widget fit to its automatic request', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-layout-fit-');
    final Completer<Uint8List> bytes = Completer<Uint8List>();
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('layout-fit', () => bytes.future),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 2),
          child: SizedBox(
            width: 80,
            height: 40,
            child: PixaImage(request: request, fit: BoxFit.cover),
          ),
        ),
      ),
    );
    await tester.pump();

    final Image image = tester.widget<Image>(find.byType(Image).first);
    final PixaProvider provider = image.image as PixaProvider;
    expect(provider.request.fit, BoxFit.cover);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('PixaImage preserves request fit during automatic targeting', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-request-fit-');
    final Completer<Uint8List> bytes = Completer<Uint8List>();
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('request-fit', () => bytes.future),
      fit: BoxFit.cover,
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 2),
          child: SizedBox(
            width: 80,
            height: 40,
            child: PixaImage(request: request),
          ),
        ),
      ),
    );
    await tester.pump();

    final Image image = tester.widget<Image>(find.byType(Image).first);
    final PixaProvider provider = image.image as PixaProvider;
    expect(provider.request.fit, BoxFit.cover);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('PixaImage preserves explicit request target size', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-explicit-target-');
    final Completer<Uint8List> bytes = Completer<Uint8List>();
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('explicit-target', () => bytes.future),
      targetSize: const PixaTargetSize(width: 500, height: 300),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 3),
          child: Center(
            child: SizedBox(
              width: 80,
              height: 40,
              child: PixaImage(request: request),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final Image image = tester.widget<Image>(find.byType(Image).first);
    final PixaProvider provider = image.image as PixaProvider;
    expect(
      provider.request.targetSize,
      const PixaTargetSize(width: 500, height: 300),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('PixaImage skips layout probing for explicit target size', (
    WidgetTester tester,
  ) async {
    await _configure('pixa-widget-explicit-target-layout-');
    final Completer<Uint8List> bytes = Completer<Uint8List>();
    final PixaRequest request = PixaRequest(
      source: PixaSource.custom('explicit-target-layout', () => bytes.future),
      targetSize: const PixaTargetSize(width: 320, height: 180),
      cachePolicy: const PixaCachePolicy.noStore(),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: PixaImage(
          request: request,
          placeholder: const PixaPlaceholder.widget(
            SizedBox(key: Key('explicit-target-placeholder')),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(PixaImage),
        matching: find.byType(LayoutBuilder),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const Key('explicit-target-placeholder')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

Future<void> _configure(
  String prefix, {
  List<PixaObserver> observers = const <PixaObserver>[],
  List<PixaPlugin> plugins = const <PixaPlugin>[],
}) async {
  final ImageCache imageCache = PaintingBinding.instance.imageCache;
  imageCache.clear();
  imageCache.clearLiveImages();
  addTearDown(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });
  final Directory cacheRoot = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() => cacheRoot.delete(recursive: true));
  await Pixa.configure(
    PixaConfig(
      cacheRootPath: cacheRoot.path,
      observers: observers,
      plugins: plugins,
    ),
  );
}

Future<void> _pumpUntil(
  WidgetTester tester,
  Finder finder, {
  int maxPumps = 20,
}) async {
  for (var attempt = 0; attempt < maxPumps; attempt++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) {
      return;
    }
  }
}

Future<void> _allowAsyncWork() {
  return Future<void>.delayed(const Duration(milliseconds: 100));
}

Future<void> _seedDecodedCache(
  WidgetTester tester,
  PixaRequest request, {
  int generation = 0,
}) async {
  final ui.Image image =
      await tester.runAsync(() => createTestImage(width: 1, height: 1)) ??
      (throw StateError('Failed to create decoded test image.'));
  addTearDown(image.dispose);
  _seedDecodedCacheSync(request, generation: generation, image: image);
}

void _seedDecodedCacheSync(
  PixaRequest request, {
  int generation = 0,
  required ui.Image image,
}) {
  PaintingBinding.instance.imageCache.putIfAbsent(
    PixaProvider(request: request, generation: generation),
    () => OneFrameImageStreamCompleter(
      Future<ImageInfo>.value(ImageInfo(image: image.clone())),
    ),
  );
}

final class _BuildCounter extends StatelessWidget {
  const _BuildCounter({required this.onBuild, required this.child});

  final VoidCallback onBuild;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return child;
  }
}

final class _ControlledDeferredLoadingPhysics extends ScrollPhysics {
  const _ControlledDeferredLoadingPhysics({
    required this.shouldDefer,
    required this.onRecommendation,
    this.onContext,
    super.parent,
  });

  final bool Function() shouldDefer;
  final VoidCallback onRecommendation;
  final ValueChanged<BuildContext>? onContext;

  @override
  _ControlledDeferredLoadingPhysics applyTo(ScrollPhysics? ancestor) {
    return _ControlledDeferredLoadingPhysics(
      shouldDefer: shouldDefer,
      onRecommendation: onRecommendation,
      onContext: onContext,
      parent: buildParent(ancestor),
    );
  }

  @override
  bool recommendDeferredLoading(
    double velocity,
    ScrollMetrics metrics,
    BuildContext context,
  ) {
    onRecommendation();
    onContext?.call(context);
    return shouldDefer();
  }
}

final class _ProgressFetcherPlugin implements PixaPlugin {
  const _ProgressFetcherPlugin({
    required this.fetchEntered,
    required this.payload,
  });

  final Completer<void> fetchEntered;
  final Future<PixaBytePayload> payload;

  @override
  String get id => 'test-progress-fetcher';

  @override
  PixaVersionConstraint get compatiblePixaVersions =>
      const PixaVersionConstraint(
        minimumInclusive: '1.0.0',
        maximumExclusive: '2.0.0',
      );

  @override
  void register(PixaRegistry registry) {
    registry.registerFetcher(
      _ProgressFetcherDescriptor(fetchEntered: fetchEntered, payload: payload),
    );
  }
}

final class _ProgressFetcherDescriptor implements PixaDartFetcherDescriptor {
  _ProgressFetcherDescriptor({
    required Completer<void> fetchEntered,
    required Future<PixaBytePayload> payload,
  }) : fetcher = _ProgressFetcher(fetchEntered, payload);

  @override
  String get id => 'test-progress-fetcher';

  @override
  PixaPluginExecutionKind get executionKind => PixaPluginExecutionKind.dart;

  @override
  Set<String> get sourceKinds => const <String>{'test-progress'};

  @override
  final PixaFetcher fetcher;
}

final class _ProgressFetcher implements PixaFetcher {
  const _ProgressFetcher(this.fetchEntered, this.payload);

  final Completer<void> fetchEntered;
  final Future<PixaBytePayload> payload;

  @override
  Future<PixaBytePayload> fetch(
    PixaSource source,
    PixaExecutionContext context,
  ) async {
    if (!fetchEntered.isCompleted) {
      fetchEntered.complete();
    }
    context.emit(
      PixaProgress(
        requestId: context.requestId,
        stage: PixaStage.fetch,
        receivedBytes: 1,
        expectedBytes: 2,
        message: 'plugin-progress',
      ),
    );
    return payload;
  }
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
