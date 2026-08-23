import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

import 'animation.dart';
import 'cache/decoded_cache_registry.dart';
import 'cache/decoded_progress_registry.dart';
import 'display_decoder.dart';
import 'pixa.dart';
import 'pipeline.dart';
import 'progress.dart';
import 'request.dart';
import 'request_load_policy.dart';
import 'source.dart';

/// Flutter ImageProvider backed by the Rust Pixa pipeline.
@immutable
final class PixaProvider extends ImageProvider<PixaProvider> {
  /// Creates a provider from a request.
  PixaProvider({
    required this.request,
    this.generation = 0,
    this.onProgress,
    this.animationController,
    this.animationOptions = const PixaAnimationOptions(),
  }) : _decodedCacheBypassIdentity = _bypassesDecodedCache(request)
           ? Object()
           : null,
       _loadPolicyKey = PixaRequestLoadPolicyKey.fromRequest(request),
       _progressListener = onProgress == null
           ? null
           : PixaDecodedProgressListener(onProgress);

  /// Creates a network provider.
  factory PixaProvider.network(
    String url, {
    int? targetWidth,
    int? targetHeight,
    double scale = 1.0,
    Map<String, String> headers = const <String, String>{},
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaRedirectPolicy redirectPolicy = const PixaRedirectPolicy(),
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaAnimationController? animationController,
    PixaAnimationOptions animationOptions = const PixaAnimationOptions(),
    ValueChanged<PixaProgress>? onProgress,
  }) {
    return PixaProvider(
      request: PixaRequest(
        source: PixaSource.network(Uri.parse(url)),
        headers: headers,
        targetSize: PixaTargetSize(width: targetWidth, height: targetHeight),
        scale: scale,
        cachePolicy: cachePolicy,
        priority: priority,
        retryPolicy: retryPolicy,
        redirectPolicy: redirectPolicy,
        pluginExecutionPolicy: pluginExecutionPolicy,
      ),
      onProgress: onProgress,
      animationController: animationController,
      animationOptions: animationOptions,
    );
  }

  /// Creates a file provider.
  factory PixaProvider.file(
    String path, {
    int? targetWidth,
    int? targetHeight,
    double scale = 1.0,
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaAnimationController? animationController,
    PixaAnimationOptions animationOptions = const PixaAnimationOptions(),
    ValueChanged<PixaProgress>? onProgress,
  }) {
    return PixaProvider(
      request: PixaRequest.file(
        path,
        targetSize: PixaTargetSize(width: targetWidth, height: targetHeight),
        scale: scale,
        cachePolicy: cachePolicy,
        priority: priority,
        retryPolicy: retryPolicy,
        pluginExecutionPolicy: pluginExecutionPolicy,
      ),
      onProgress: onProgress,
      animationController: animationController,
      animationOptions: animationOptions,
    );
  }

  /// Creates an asset provider.
  factory PixaProvider.asset(
    String name, {
    String? package,
    AssetBundle? bundle,
    int? targetWidth,
    int? targetHeight,
    double scale = 1.0,
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaAnimationController? animationController,
    PixaAnimationOptions animationOptions = const PixaAnimationOptions(),
    ValueChanged<PixaProgress>? onProgress,
  }) {
    return PixaProvider(
      request: PixaRequest(
        source: PixaSource.asset(name, package: package, bundle: bundle),
        targetSize: PixaTargetSize(width: targetWidth, height: targetHeight),
        scale: scale,
        cachePolicy: cachePolicy,
        priority: priority,
        retryPolicy: retryPolicy,
        pluginExecutionPolicy: pluginExecutionPolicy,
      ),
      onProgress: onProgress,
      animationController: animationController,
      animationOptions: animationOptions,
    );
  }

  /// Creates a memory provider.
  factory PixaProvider.memory(
    String id,
    Uint8List bytes, {
    int? targetWidth,
    int? targetHeight,
    double scale = 1.0,
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaAnimationController? animationController,
    PixaAnimationOptions animationOptions = const PixaAnimationOptions(),
    ValueChanged<PixaProgress>? onProgress,
  }) {
    return PixaProvider(
      request: PixaRequest(
        source: PixaSource.memory(id, bytes),
        targetSize: PixaTargetSize(width: targetWidth, height: targetHeight),
        scale: scale,
        cachePolicy: cachePolicy,
        priority: priority,
        retryPolicy: retryPolicy,
        pluginExecutionPolicy: pluginExecutionPolicy,
      ),
      onProgress: onProgress,
      animationController: animationController,
      animationOptions: animationOptions,
    );
  }

  /// Creates a bytes provider.
  factory PixaProvider.bytes(
    Uint8List bytes, {
    String? id,
    int? targetWidth,
    int? targetHeight,
    double scale = 1.0,
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaAnimationController? animationController,
    PixaAnimationOptions animationOptions = const PixaAnimationOptions(),
    ValueChanged<PixaProgress>? onProgress,
  }) {
    return PixaProvider(
      request: PixaRequest(
        source: PixaSource.bytes(bytes, id: id),
        targetSize: PixaTargetSize(width: targetWidth, height: targetHeight),
        scale: scale,
        cachePolicy: cachePolicy,
        priority: priority,
        retryPolicy: retryPolicy,
        pluginExecutionPolicy: pluginExecutionPolicy,
      ),
      onProgress: onProgress,
      animationController: animationController,
      animationOptions: animationOptions,
    );
  }

  /// Creates a custom-source provider.
  factory PixaProvider.custom(
    String id,
    PixaCustomSourceLoader loader, {
    int? targetWidth,
    int? targetHeight,
    double scale = 1.0,
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaAnimationController? animationController,
    PixaAnimationOptions animationOptions = const PixaAnimationOptions(),
    ValueChanged<PixaProgress>? onProgress,
  }) {
    return PixaProvider(
      request: PixaRequest.custom(
        id,
        loader,
        targetSize: PixaTargetSize(width: targetWidth, height: targetHeight),
        scale: scale,
        cachePolicy: cachePolicy,
        priority: priority,
        retryPolicy: retryPolicy,
        pluginExecutionPolicy: pluginExecutionPolicy,
      ),
      onProgress: onProgress,
      animationController: animationController,
      animationOptions: animationOptions,
    );
  }

  /// Creates a provider routed through a runtime fetcher source kind.
  factory PixaProvider.runtimePlugin({
    required String sourceKind,
    required String locator,
    int? targetWidth,
    int? targetHeight,
    double scale = 1.0,
    Map<String, String> headers = const <String, String>{},
    PixaHeadersPolicy headersPolicy = const PixaHeadersPolicy(),
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaRedirectPolicy redirectPolicy = const PixaRedirectPolicy(),
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaAnimationController? animationController,
    PixaAnimationOptions animationOptions = const PixaAnimationOptions(),
    ValueChanged<PixaProgress>? onProgress,
  }) {
    return PixaProvider(
      request: PixaRequest.runtimePlugin(
        sourceKind: sourceKind,
        locator: locator,
        headers: headers,
        headersPolicy: headersPolicy,
        targetSize: PixaTargetSize(width: targetWidth, height: targetHeight),
        scale: scale,
        cachePolicy: cachePolicy,
        priority: priority,
        retryPolicy: retryPolicy,
        redirectPolicy: redirectPolicy,
        pluginExecutionPolicy: pluginExecutionPolicy,
      ),
      onProgress: onProgress,
      animationController: animationController,
      animationOptions: animationOptions,
    );
  }

  /// Creates a provider for a still frame extracted from a video.
  factory PixaProvider.videoFrame(
    String locator, {
    required Duration timestamp,
    PixaVideoFrameSelection frameSelection = PixaVideoFrameSelection.nearest,
    String? backend,
    int? targetWidth,
    int? targetHeight,
    double scale = 1.0,
    Map<String, String> headers = const <String, String>{},
    PixaHeadersPolicy headersPolicy = const PixaHeadersPolicy(),
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaRedirectPolicy redirectPolicy = const PixaRedirectPolicy(),
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaAnimationController? animationController,
    PixaAnimationOptions animationOptions = const PixaAnimationOptions(),
    ValueChanged<PixaProgress>? onProgress,
  }) {
    return PixaProvider(
      request: PixaRequest.videoFrame(
        locator,
        timestamp: timestamp,
        frameSelection: frameSelection,
        backend: backend,
        headers: headers,
        headersPolicy: headersPolicy,
        targetSize: PixaTargetSize(width: targetWidth, height: targetHeight),
        scale: scale,
        cachePolicy: cachePolicy,
        priority: priority,
        retryPolicy: retryPolicy,
        redirectPolicy: redirectPolicy,
        pluginExecutionPolicy: pluginExecutionPolicy,
      ),
      onProgress: onProgress,
      animationController: animationController,
      animationOptions: animationOptions,
    );
  }

  /// runtime request.
  final PixaRequest request;

  /// Reload generation.
  final int generation;

  /// Listener-level progress callback.
  final ValueChanged<PixaProgress>? onProgress;

  /// Optional animated image playback controller.
  final PixaAnimationController? animationController;

  /// Animated image playback options.
  final PixaAnimationOptions animationOptions;

  final Object? _decodedCacheBypassIdentity;
  final PixaRequestLoadPolicyKey _loadPolicyKey;
  final PixaDecodedProgressListener? _progressListener;

  @override
  Future<PixaProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<PixaProvider>(this);
  }

  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    PixaProvider key,
    ImageErrorListener handleError,
  ) {
    if (Pixa.isConfigured &&
        PaintingBinding.instance.imageCache.statusForKey(key).pending) {
      Pixa.pipeline.promotePriority(key.request);
    }
    final PixaDecodedProgressListener? listener = key._progressListener;
    if (listener == null) {
      super.resolveStreamForKey(configuration, stream, key, handleError);
      return;
    }

    if (stream.completer != null) {
      super.resolveStreamForKey(configuration, stream, key, handleError);
      return;
    }
    final ImageStreamCompleter? completer = PaintingBinding.instance.imageCache
        .putIfAbsent(
          key,
          () => loadImage(
            key,
            PaintingBinding.instance.instantiateImageCodecWithSize,
          ),
          onError: handleError,
        );
    if (completer == null) {
      return;
    }
    stream.setCompleter(
      _PixaProgressImageStreamCompleter(
        delegate: completer,
        subscribe: () => pixaDecodedProgressRegistry.track(
          key: key._progressIdentity,
          listener: listener,
        ),
      ),
    );
  }

  @override
  ImageStreamCompleter loadImage(
    PixaProvider key,
    ImageDecoderCallback decode,
  ) {
    pixaDecodedCacheRegistry.track(
      namespace: key.request.cacheNamespace,
      cacheKey: key.request.cacheKey.value,
      key: key,
    );
    final _ProviderLoadTicket ticket = _ProviderLoadTicket();
    final ImageStreamCompleter completer = pixaDisplayDecoder.loadImage(
      request: key.request,
      startLoad: () => _startPipelineLoad(key, ticket),
      engineDecode: decode,
      scale: key.request.scale,
      debugLabel: key.request.cacheKey.debugLabel,
      informationCollector: () => <DiagnosticsNode>[
        ErrorDescription('Pixa source: ${key.request.source.safeLabel}'),
      ],
      maxConcurrent: Pixa.config.decodeConcurrency,
      maxQueued: Pixa.config.maxQueuedDecodes,
      maxCompletionsPerFrame: Pixa.config.maxImageCompletionsPerFrame,
      cancelled: ticket.whenCancelled,
      isCancelled: () => ticket.isCancelled,
      animationController: key.animationController,
      animationOptions: key.animationOptions,
    );
    completer.addOnLastListenerRemovedCallback(ticket.cancel);
    return completer;
  }

  Future<PixaDisplayPipelineLoad> _startPipelineLoad(
    PixaProvider key,
    _ProviderLoadTicket ticket,
  ) async {
    assert(key == this);
    await Pixa.ensureConfigured();
    final PixaPipeline pipeline = Pixa.pipeline;
    final PixaDecodedProgressListener? progressListener = key._progressListener;
    final PixaPipelineHandle handle = pipeline.startLoad(
      key.request,
      onProgress: progressListener == null
          ? null
          : (PixaProgress progress) {
              pixaDecodedProgressRegistry.emit(key._progressIdentity, progress);
            },
    );
    ticket.attach(handle);
    final PixaPipelineLoad load = await handle.future;
    return PixaDisplayPipelineLoad(pipeline: pipeline, load: load);
  }

  @override
  bool operator ==(Object other) {
    return other is PixaProvider &&
        other.request.cacheKey == request.cacheKey &&
        other._loadPolicyKey == _loadPolicyKey &&
        other.generation == generation &&
        other._decodedCacheBypassIdentity == _decodedCacheBypassIdentity &&
        other._animationKey == _animationKey;
  }

  @override
  int get hashCode => Object.hash(
    request.cacheKey,
    _loadPolicyKey,
    generation,
    _decodedCacheBypassIdentity,
    _animationKey,
  );

  Object? get _animationKey {
    final PixaAnimationController? controller = animationController;
    if (controller == null) {
      return null;
    }
    return Object.hash(identityHashCode(controller), animationOptions);
  }

  Object get _progressIdentity => _PixaProviderProgressIdentity(
    request.cacheKey.value,
    _loadPolicyKey,
    generation,
    _decodedCacheBypassIdentity,
    _animationKey,
  );

  @override
  String toString() => 'PixaProvider(${request.source.safeLabel})';
}

final class _PixaProviderProgressIdentity {
  const _PixaProviderProgressIdentity(
    this.cacheKey,
    this.loadPolicyKey,
    this.generation,
    this.decodedCacheBypassIdentity,
    this.animationKey,
  );

  final String cacheKey;
  final PixaRequestLoadPolicyKey loadPolicyKey;
  final int generation;
  final Object? decodedCacheBypassIdentity;
  final Object? animationKey;

  @override
  bool operator ==(Object other) {
    return other is _PixaProviderProgressIdentity &&
        other.cacheKey == cacheKey &&
        other.loadPolicyKey == loadPolicyKey &&
        other.generation == generation &&
        other.decodedCacheBypassIdentity == decodedCacheBypassIdentity &&
        other.animationKey == animationKey;
  }

  @override
  int get hashCode => Object.hash(
    cacheKey,
    loadPolicyKey,
    generation,
    decodedCacheBypassIdentity,
    animationKey,
  );
}

final class _PixaProgressImageStreamCompleter extends ImageStreamCompleter {
  _PixaProgressImageStreamCompleter({
    required this.delegate,
    required this.subscribe,
  }) {
    debugLabel = delegate.debugLabel;
    _delegateListener = ImageStreamListener(
      _handleDelegateImage,
      onChunk: _handleDelegateChunk,
      onError: _handleDelegateError,
    );
  }

  final ImageStreamCompleter delegate;
  final PixaDecodedProgressSubscription Function() subscribe;
  late final ImageStreamListener _delegateListener;
  PixaDecodedProgressSubscription? _progressSubscription;
  ImageStreamCompleterHandle? _delegateKeepAlive;
  ImageInfo? _capturedImage;
  _PixaCapturedImageError? _capturedError;
  bool _delegateAttached = false;
  bool _capturingDelegateState = false;

  @override
  void addListener(ImageStreamListener listener) {
    final bool wasEmpty = !hasListeners;
    try {
      if (wasEmpty) {
        _progressSubscription = subscribe();
        _attachDelegate();
      }
      super.addListener(listener);
      if (wasEmpty) {
        _flushCapturedError();
      }
    } on Object {
      if (!hasListeners) {
        _deactivateDelegate();
      }
      rethrow;
    }
  }

  @override
  void removeListener(ImageStreamListener listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _deactivateDelegate();
    }
  }

  @override
  ImageStreamCompleterHandle keepAlive() {
    _delegateKeepAlive ??= delegate.keepAlive();
    return super.keepAlive();
  }

  @override
  void onDisposed() {
    _deactivateDelegate();
    _delegateKeepAlive?.dispose();
    _delegateKeepAlive = null;
    super.onDisposed();
  }

  void _attachDelegate() {
    if (_delegateAttached) {
      return;
    }
    _delegateAttached = true;
    _capturingDelegateState = true;
    try {
      delegate.addListener(_delegateListener);
    } on Object {
      _delegateAttached = false;
      rethrow;
    } finally {
      _capturingDelegateState = false;
    }
    final ImageInfo? capturedImage = _capturedImage;
    _capturedImage = null;
    if (capturedImage != null) {
      setImage(capturedImage);
    }
  }

  void _deactivateDelegate() {
    _progressSubscription?.dispose();
    _progressSubscription = null;
    _capturedImage?.dispose();
    _capturedImage = null;
    _capturedError = null;
    if (!_delegateAttached) {
      return;
    }
    _delegateAttached = false;
    delegate.removeListener(_delegateListener);
  }

  void _handleDelegateImage(ImageInfo image, bool synchronousCall) {
    if (_capturingDelegateState) {
      _capturedImage?.dispose();
      _capturedImage = image;
      return;
    }
    setImage(image);
  }

  void _handleDelegateChunk(ImageChunkEvent event) {
    if (!_capturingDelegateState) {
      reportImageChunkEvent(event);
    }
  }

  void _handleDelegateError(Object error, StackTrace? stackTrace) {
    if (_capturingDelegateState) {
      _capturedError = _PixaCapturedImageError(error, stackTrace);
      return;
    }
    reportError(
      context: ErrorDescription('while resolving a Pixa image'),
      exception: error,
      stack: stackTrace,
      silent: true,
    );
  }

  void _flushCapturedError() {
    final _PixaCapturedImageError? capturedError = _capturedError;
    _capturedError = null;
    if (capturedError == null || !hasListeners) {
      return;
    }
    reportError(
      context: ErrorDescription('while resolving a cached Pixa image'),
      exception: capturedError.error,
      stack: capturedError.stackTrace,
      silent: true,
    );
  }
}

final class _PixaCapturedImageError {
  const _PixaCapturedImageError(this.error, this.stackTrace);

  final Object error;
  final StackTrace? stackTrace;
}

bool _bypassesDecodedCache(PixaRequest request) {
  return switch (request.cachePolicy.mode) {
    PixaCacheMode.networkOnly || PixaCacheMode.refresh => true,
    _ => false,
  };
}

final class _ProviderLoadTicket {
  PixaPipelineHandle? _handle;
  Completer<void>? _cancelled;
  bool _isCancelled = false;

  bool get isCancelled => _isCancelled;

  Future<void> get whenCancelled {
    if (_isCancelled) {
      return Future<void>.value();
    }
    return (_cancelled ??= Completer<void>.sync()).future;
  }

  void attach(PixaPipelineHandle handle) {
    if (_isCancelled) {
      handle.cancel();
      return;
    }
    _handle = handle;
  }

  void cancel() {
    if (_isCancelled) {
      return;
    }
    _isCancelled = true;
    _handle?.cancel();
    final Completer<void>? cancelled = _cancelled;
    if (cancelled != null && !cancelled.isCompleted) {
      cancelled.complete();
    }
  }
}
