import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

import 'cache_key.dart';
import 'redaction.dart';
import 'source.dart';

/// Image priority used by the scheduler.
enum PixaPriority {
  /// Off-screen prefetch work.
  low,

  /// Normal visible work.
  normal,

  /// User-blocking visible work.
  high,

  /// Immediate work such as hero images.
  immediate,
}

/// Cache behavior for a request.
enum PixaCacheMode {
  /// Do not read or write Pixa encoded caches.
  noStore,

  /// Use encoded memory cache only.
  memoryOnly,

  /// Use encoded disk cache only.
  diskOnly,

  /// Use encoded memory and disk cache.
  memoryAndDisk,

  /// Read cache only and fail on miss.
  cacheOnly,

  /// Skip cache reads but allow policy-controlled writes.
  networkOnly,

  /// Force refresh from source.
  refresh,

  /// Return stale cache while refreshing in the background.
  staleWhileRevalidate,
}

/// Prefetch destination.
enum PixaPrefetchTarget {
  /// Fetch encoded bytes and retain only the Rust disk cache entry.
  diskOnly,

  /// Fetch encoded bytes and retain only the Rust encoded-memory entry.
  encodedMemory,

  /// Prewarm Flutter's decoded image cache.
  decodedPrewarm,
}

/// Per-request plugin execution boundary.
///
/// The default keeps gallery hot paths inside Pixa's runtime.
/// Dart and external execution must be enabled explicitly for requests that
/// accept those trade-offs.
@immutable
final class PixaPluginExecutionPolicy {
  /// Creates an explicit plugin execution policy.
  const PixaPluginExecutionPolicy({
    this.runtime = true,
    this.dart = false,
    this.platform = false,
    this.external = false,
  });

  /// Uses only runtime modules on the hot path.
  const PixaPluginExecutionPolicy.runtimeOnly()
    : runtime = true,
      dart = false,
      platform = false,
      external = false;

  /// Prefers runtime modules but permits explicit Dart plugins.
  const PixaPluginExecutionPolicy.runtimeFirstWithDart()
    : runtime = true,
      dart = true,
      platform = false,
      external = false;

  /// Prefers runtime modules but permits explicit platform-channel plugins.
  const PixaPluginExecutionPolicy.runtimeFirstWithPlatform()
    : runtime = true,
      dart = false,
      platform = true,
      external = false;

  /// Allows an external boundary for requests that explicitly opt into it.
  const PixaPluginExecutionPolicy.withExternal({
    this.runtime = true,
    this.dart = false,
    this.platform = false,
  }) : external = true;

  /// Runtime modules may run through the shared Pixa host.
  final bool runtime;

  /// Dart plugin handlers may run for this request.
  final bool dart;

  /// Platform-channel plugin handlers may run for this request.
  final bool platform;

  /// External plugin boundaries may run for this request.
  final bool external;

  /// True for the default production gallery hot path.
  bool get usesRuntimeOnly => runtime && !dart && !platform && !external;

  @override
  bool operator ==(Object other) {
    return other is PixaPluginExecutionPolicy &&
        other.runtime == runtime &&
        other.dart == dart &&
        other.platform == platform &&
        other.external == external;
  }

  @override
  int get hashCode => Object.hash(runtime, dart, platform, external);
}

/// Cache policy attached to a request.
@immutable
final class PixaCachePolicy {
  /// Creates a cache policy.
  const PixaCachePolicy({
    this.mode = PixaCacheMode.memoryAndDisk,
    this.maxAge,
    this.privateDiskCache = false,
  });

  /// Public cache with optional maximum age.
  const PixaCachePolicy.public({Duration? maxAge})
    : this(mode: PixaCacheMode.memoryAndDisk, maxAge: maxAge);

  /// Cache-only policy.
  const PixaCachePolicy.cacheOnly() : this(mode: PixaCacheMode.cacheOnly);

  /// No-store policy.
  const PixaCachePolicy.noStore() : this(mode: PixaCacheMode.noStore);

  /// Selected cache mode.
  final PixaCacheMode mode;

  /// Optional maximum age for encoded entries.
  final Duration? maxAge;

  /// Whether authenticated/private responses may be stored on disk.
  final bool privateDiskCache;

  /// Returns a policy with selected fields changed.
  PixaCachePolicy copyWith({
    PixaCacheMode? mode,
    Duration? maxAge,
    bool? privateDiskCache,
  }) {
    return PixaCachePolicy(
      mode: mode ?? this.mode,
      maxAge: maxAge ?? this.maxAge,
      privateDiskCache: privateDiskCache ?? this.privateDiskCache,
    );
  }

  /// Whether encoded memory cache reads are allowed.
  bool get readMemory {
    return switch (mode) {
      PixaCacheMode.memoryOnly ||
      PixaCacheMode.memoryAndDisk ||
      PixaCacheMode.cacheOnly ||
      PixaCacheMode.staleWhileRevalidate => true,
      _ => false,
    };
  }

  /// Whether encoded disk cache reads are allowed.
  bool get readDisk {
    return switch (mode) {
      PixaCacheMode.diskOnly ||
      PixaCacheMode.memoryAndDisk ||
      PixaCacheMode.cacheOnly ||
      PixaCacheMode.staleWhileRevalidate => true,
      _ => false,
    };
  }

  /// Whether encoded memory cache writes are allowed.
  bool get writeMemory {
    return switch (mode) {
      PixaCacheMode.memoryOnly ||
      PixaCacheMode.memoryAndDisk ||
      PixaCacheMode.networkOnly ||
      PixaCacheMode.refresh ||
      PixaCacheMode.staleWhileRevalidate => true,
      _ => false,
    };
  }

  /// Whether encoded disk cache writes are allowed.
  bool get writeDisk {
    return switch (mode) {
      PixaCacheMode.diskOnly ||
      PixaCacheMode.memoryAndDisk ||
      PixaCacheMode.networkOnly ||
      PixaCacheMode.refresh ||
      PixaCacheMode.staleWhileRevalidate => true,
      _ => false,
    };
  }

  @override
  bool operator ==(Object other) {
    return other is PixaCachePolicy &&
        other.mode == mode &&
        other.maxAge == maxAge &&
        other.privateDiskCache == privateDiskCache;
  }

  @override
  int get hashCode => Object.hash(mode, maxAge, privateDiskCache);
}

/// Retry strategy.
enum PixaRetryMode {
  /// No retry.
  none,

  /// Fixed delay between attempts.
  fixed,

  /// Exponential backoff.
  exponential,
}

/// Retry policy used by fetch and decode stages.
@immutable
final class PixaRetryPolicy {
  /// Creates a retry policy.
  const PixaRetryPolicy({
    this.mode = PixaRetryMode.none,
    this.maxAttempts = 1,
    this.delay = const Duration(milliseconds: 250),
    this.jitter = Duration.zero,
  });

  /// No retry.
  const PixaRetryPolicy.none() : this();

  /// Exponential retry policy.
  const PixaRetryPolicy.exponential({
    int maxAttempts = 3,
    Duration delay = const Duration(milliseconds: 250),
    Duration jitter = const Duration(milliseconds: 100),
  }) : this(
         mode: PixaRetryMode.exponential,
         maxAttempts: maxAttempts,
         delay: delay,
         jitter: jitter,
       );

  /// Retry mode.
  final PixaRetryMode mode;

  /// Maximum attempts including the initial attempt.
  final int maxAttempts;

  /// Base retry delay.
  final Duration delay;

  /// Maximum random jitter added to retry delay.
  final Duration jitter;

  /// Delay before the given one-based attempt.
  Duration delayForAttempt(int attempt) {
    if (mode == PixaRetryMode.none || attempt <= 1) {
      return Duration.zero;
    }
    final int multiplier = mode == PixaRetryMode.exponential
        ? 1 << (attempt - 2)
        : 1;
    return delay * multiplier;
  }
}

/// Target encoded or decoded size.
@immutable
final class PixaTargetSize {
  /// Creates a target size.
  const PixaTargetSize({this.width, this.height});

  /// Creates a target size from a Flutter size.
  factory PixaTargetSize.fromSize(Size size, double devicePixelRatio) {
    return PixaTargetSize(
      width: size.width.isFinite
          ? (size.width * devicePixelRatio).round()
          : null,
      height: size.height.isFinite
          ? (size.height * devicePixelRatio).round()
          : null,
    );
  }

  /// Target pixel width.
  final int? width;

  /// Target pixel height.
  final int? height;

  /// True when no target dimension is specified.
  bool get isEmpty => width == null && height == null;

  @override
  bool operator ==(Object other) {
    return other is PixaTargetSize &&
        other.width == width &&
        other.height == height;
  }

  @override
  int get hashCode => Object.hash(width, height);
}

/// Limits protecting memory, network, and decoder resources.
@immutable
final class PixaRequestLimits {
  /// Creates request limits.
  const PixaRequestLimits({
    this.maxEncodedBytes = 32 * 1024 * 1024,
    this.maxDecodedPixels = 64 * 1000 * 1000,
    this.maxAnimationFrames = 600,
    this.maxAnimationDuration = const Duration(seconds: 60),
    this.maxProcessorOutputBytes = 64 * 1024 * 1024,
    this.maxRedirects = 5,
    this.timeout = const Duration(seconds: 30),
    this.connectTimeout = const Duration(seconds: 10),
    this.idleTimeout = const Duration(seconds: 15),
  });

  /// Maximum encoded byte length.
  final int maxEncodedBytes;

  /// Maximum decoded pixel count.
  final int maxDecodedPixels;

  /// Maximum animation frames.
  final int maxAnimationFrames;

  /// Maximum cumulative animation duration.
  final Duration maxAnimationDuration;

  /// Maximum encoded byte length produced by runtime processors.
  final int maxProcessorOutputBytes;

  /// Maximum network redirects.
  final int maxRedirects;

  /// Overall request timeout.
  final Duration timeout;

  /// Network connection timeout.
  final Duration connectTimeout;

  /// Network idle timeout.
  final Duration idleTimeout;

  @override
  bool operator ==(Object other) {
    return other is PixaRequestLimits &&
        other.maxEncodedBytes == maxEncodedBytes &&
        other.maxDecodedPixels == maxDecodedPixels &&
        other.maxAnimationFrames == maxAnimationFrames &&
        other.maxAnimationDuration == maxAnimationDuration &&
        other.maxProcessorOutputBytes == maxProcessorOutputBytes &&
        other.maxRedirects == maxRedirects &&
        other.timeout == timeout &&
        other.connectTimeout == connectTimeout &&
        other.idleTimeout == idleTimeout;
  }

  @override
  int get hashCode {
    return Object.hash(
      maxEncodedBytes,
      maxDecodedPixels,
      maxAnimationFrames,
      maxAnimationDuration,
      maxProcessorOutputBytes,
      maxRedirects,
      timeout,
      connectTimeout,
      idleTimeout,
    );
  }
}

/// Redirect safety policy for network image requests.
@immutable
final class PixaRedirectPolicy {
  /// Creates a redirect policy.
  const PixaRedirectPolicy({
    this.allowCrossHostRedirects = true,
    this.allowHttpsToHttp = false,
  });

  /// Whether redirects may change host.
  final bool allowCrossHostRedirects;

  /// Whether an HTTPS request may redirect to HTTP.
  final bool allowHttpsToHttp;

  @override
  bool operator ==(Object other) {
    return other is PixaRedirectPolicy &&
        other.allowCrossHostRedirects == allowCrossHostRedirects &&
        other.allowHttpsToHttp == allowHttpsToHttp;
  }

  @override
  int get hashCode => Object.hash(allowCrossHostRedirects, allowHttpsToHttp);
}

/// Header policy for cache-key participation.
@immutable
final class PixaHeadersPolicy {
  /// Creates a header policy.
  const PixaHeadersPolicy({this.varyHeaders = const <String>{}});

  /// Headers allowed to affect cache identity.
  final Set<String> varyHeaders;

  /// Returns redacted key material for selected headers.
  Map<String, Object?> keyMaterial(Map<String, String> headers) {
    final Map<String, String> lookup = <String, String>{
      for (final MapEntry<String, String> entry in headers.entries)
        entry.key.toLowerCase(): entry.value,
    };
    final Map<String, Object?> material = <String, Object?>{};
    for (final String name in varyHeaders) {
      final String normalizedName = name.toLowerCase();
      final String? value = lookup[normalizedName];
      if (value == null) {
        continue;
      }
      material[normalizedName] = PixaRedactor.isSensitiveHeader(name)
          ? '<sensitive>'
          : value;
    }
    return material;
  }

  PixaHeadersPolicy _snapshot() {
    return PixaHeadersPolicy(
      varyHeaders: Set<String>.unmodifiable(
        varyHeaders.map((String name) => name.toLowerCase()),
      ),
    );
  }
}

/// Immutable request consumed by the image pipeline.
@immutable
final class PixaRequest {
  /// Creates an image request.
  factory PixaRequest({
    required PixaSource source,
    Map<String, String> headers = const <String, String>{},
    PixaHeadersPolicy headersPolicy = const PixaHeadersPolicy(),
    String cacheNamespace = 'default',
    PixaTargetSize? targetSize,
    double scale = 1.0,
    BoxFit? fit,
    List<String> processors = const <String>[],
    Map<String, Object?> decoderOptions = const <String, Object?>{},
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaRequestLimits limits = const PixaRequestLimits(),
    PixaRedirectPolicy redirectPolicy = const PixaRedirectPolicy(),
    Map<String, Object?> metadata = const <String, Object?>{},
    PixaRequest? lowRes,
    List<PixaSource> sources = const <PixaSource>[],
  }) {
    _validateRuntimeRequestValues(
      scale: scale,
      targetSize: targetSize,
      retryPolicy: retryPolicy,
      limits: limits,
      pluginExecutionPolicy: pluginExecutionPolicy,
      cachePolicy: cachePolicy,
    );
    return PixaRequest._(
      source: source,
      headers: _snapshotHeaders(headers),
      headersPolicy: headersPolicy._snapshot(),
      cacheNamespace: cacheNamespace,
      targetSize: targetSize,
      scale: scale,
      fit: fit,
      processors: List<String>.unmodifiable(processors),
      decoderOptions: _snapshotObjectMap(
        decoderOptions,
        argumentName: 'decoderOptions',
      ),
      pluginExecutionPolicy: pluginExecutionPolicy,
      cachePolicy: cachePolicy,
      priority: priority,
      retryPolicy: retryPolicy,
      limits: limits,
      redirectPolicy: redirectPolicy,
      metadata: _snapshotObjectMap(metadata, argumentName: 'metadata'),
      lowRes: lowRes,
      sources: List<PixaSource>.unmodifiable(sources),
    );
  }

  const PixaRequest._({
    required this.source,
    required this.headers,
    required this.headersPolicy,
    required this.cacheNamespace,
    required this.targetSize,
    required this.scale,
    required this.fit,
    required this.processors,
    required this.decoderOptions,
    required this.pluginExecutionPolicy,
    required this.cachePolicy,
    required this.priority,
    required this.retryPolicy,
    required this.limits,
    required this.redirectPolicy,
    required this.metadata,
    required this.lowRes,
    required this.sources,
  });

  /// Creates a network request.
  factory PixaRequest.network(
    String url, {
    Map<String, String> headers = const <String, String>{},
    PixaTargetSize? targetSize,
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaRedirectPolicy redirectPolicy = const PixaRedirectPolicy(),
    Map<String, Object?> decoderOptions = const <String, Object?>{},
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
  }) {
    return PixaRequest(
      source: PixaSource.network(Uri.parse(url)),
      headers: headers,
      targetSize: targetSize,
      decoderOptions: decoderOptions,
      pluginExecutionPolicy: pluginExecutionPolicy,
      cachePolicy: cachePolicy,
      priority: priority,
      retryPolicy: retryPolicy,
      redirectPolicy: redirectPolicy,
    );
  }

  /// Creates an asset request.
  factory PixaRequest.asset(
    String name, {
    String? package,
    AssetBundle? bundle,
    String cacheNamespace = 'default',
    PixaTargetSize? targetSize,
    double scale = 1.0,
    BoxFit? fit,
    List<String> processors = const <String>[],
    Map<String, Object?> decoderOptions = const <String, Object?>{},
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaRequestLimits limits = const PixaRequestLimits(),
    Map<String, Object?> metadata = const <String, Object?>{},
    PixaRequest? lowRes,
  }) {
    return PixaRequest(
      source: PixaSource.asset(name, package: package, bundle: bundle),
      cacheNamespace: cacheNamespace,
      targetSize: targetSize,
      scale: scale,
      fit: fit,
      processors: processors,
      decoderOptions: decoderOptions,
      pluginExecutionPolicy: pluginExecutionPolicy,
      cachePolicy: cachePolicy,
      priority: priority,
      retryPolicy: retryPolicy,
      limits: limits,
      metadata: metadata,
      lowRes: lowRes,
    );
  }

  /// Creates a memory-object request with a caller-provided stable id.
  factory PixaRequest.memory(
    String id,
    Uint8List bytes, {
    String cacheNamespace = 'default',
    PixaTargetSize? targetSize,
    double scale = 1.0,
    BoxFit? fit,
    List<String> processors = const <String>[],
    Map<String, Object?> decoderOptions = const <String, Object?>{},
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaRequestLimits limits = const PixaRequestLimits(),
    Map<String, Object?> metadata = const <String, Object?>{},
    PixaRequest? lowRes,
  }) {
    return PixaRequest(
      source: PixaSource.memory(id, bytes),
      cacheNamespace: cacheNamespace,
      targetSize: targetSize,
      scale: scale,
      fit: fit,
      processors: processors,
      decoderOptions: decoderOptions,
      pluginExecutionPolicy: pluginExecutionPolicy,
      cachePolicy: cachePolicy,
      priority: priority,
      retryPolicy: retryPolicy,
      limits: limits,
      metadata: metadata,
      lowRes: lowRes,
    );
  }

  /// Creates a raw encoded bytes request.
  factory PixaRequest.bytes(
    Uint8List bytes, {
    String? id,
    String cacheNamespace = 'default',
    PixaTargetSize? targetSize,
    double scale = 1.0,
    BoxFit? fit,
    List<String> processors = const <String>[],
    Map<String, Object?> decoderOptions = const <String, Object?>{},
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaRequestLimits limits = const PixaRequestLimits(),
    Map<String, Object?> metadata = const <String, Object?>{},
    PixaRequest? lowRes,
  }) {
    return PixaRequest(
      source: PixaSource.bytes(bytes, id: id),
      cacheNamespace: cacheNamespace,
      targetSize: targetSize,
      scale: scale,
      fit: fit,
      processors: processors,
      decoderOptions: decoderOptions,
      pluginExecutionPolicy: pluginExecutionPolicy,
      cachePolicy: cachePolicy,
      priority: priority,
      retryPolicy: retryPolicy,
      limits: limits,
      metadata: metadata,
      lowRes: lowRes,
    );
  }

  /// Creates a custom-source request routed by the source id.
  factory PixaRequest.custom(
    String id,
    PixaCustomSourceLoader loader, {
    String cacheNamespace = 'default',
    PixaTargetSize? targetSize,
    double scale = 1.0,
    BoxFit? fit,
    List<String> processors = const <String>[],
    Map<String, Object?> decoderOptions = const <String, Object?>{},
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaRequestLimits limits = const PixaRequestLimits(),
    Map<String, Object?> metadata = const <String, Object?>{},
    PixaRequest? lowRes,
  }) {
    return PixaRequest(
      source: PixaSource.custom(id, loader),
      cacheNamespace: cacheNamespace,
      targetSize: targetSize,
      scale: scale,
      fit: fit,
      processors: processors,
      decoderOptions: decoderOptions,
      pluginExecutionPolicy: pluginExecutionPolicy,
      cachePolicy: cachePolicy,
      priority: priority,
      retryPolicy: retryPolicy,
      limits: limits,
      metadata: metadata,
      lowRes: lowRes,
    );
  }

  /// Creates a request routed through a runtime fetcher source kind.
  factory PixaRequest.runtimePlugin({
    required String sourceKind,
    required String locator,
    Map<String, String> headers = const <String, String>{},
    PixaHeadersPolicy headersPolicy = const PixaHeadersPolicy(),
    String cacheNamespace = 'default',
    PixaTargetSize? targetSize,
    double scale = 1.0,
    BoxFit? fit,
    List<String> processors = const <String>[],
    Map<String, Object?> decoderOptions = const <String, Object?>{},
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaRequestLimits limits = const PixaRequestLimits(),
    PixaRedirectPolicy redirectPolicy = const PixaRedirectPolicy(),
    Map<String, Object?> metadata = const <String, Object?>{},
    PixaRequest? lowRes,
  }) {
    return PixaRequest(
      source: PixaSource.runtimePlugin(
        sourceKind: sourceKind,
        locator: locator,
      ),
      headers: headers,
      headersPolicy: headersPolicy,
      cacheNamespace: cacheNamespace,
      targetSize: targetSize,
      scale: scale,
      fit: fit,
      processors: processors,
      decoderOptions: decoderOptions,
      pluginExecutionPolicy: pluginExecutionPolicy,
      cachePolicy: cachePolicy,
      priority: priority,
      retryPolicy: retryPolicy,
      limits: limits,
      redirectPolicy: redirectPolicy,
      metadata: metadata,
      lowRes: lowRes,
    );
  }

  /// Creates a file request.
  factory PixaRequest.file(
    String path, {
    PixaTargetSize? targetSize,
    double scale = 1.0,
    BoxFit? fit,
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    Map<String, Object?> decoderOptions = const <String, Object?>{},
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaRequest? lowRes,
    bool exifThumbnailFirst = false,
  }) {
    return PixaRequest(
      source: PixaSource.file(path),
      targetSize: targetSize,
      scale: scale,
      fit: fit,
      decoderOptions: decoderOptions,
      pluginExecutionPolicy: pluginExecutionPolicy,
      cachePolicy: cachePolicy,
      priority: priority,
      retryPolicy: retryPolicy,
      lowRes:
          lowRes ??
          (exifThumbnailFirst
              ? PixaRequest.exifThumbnail(
                  path,
                  targetSize: targetSize,
                  cachePolicy: cachePolicy,
                  priority: priority,
                  retryPolicy: retryPolicy,
                  decoderOptions: decoderOptions,
                  pluginExecutionPolicy: pluginExecutionPolicy,
                )
              : null),
    );
  }

  /// Creates a request for an embedded JPEG EXIF thumbnail.
  factory PixaRequest.exifThumbnail(
    String path, {
    PixaTargetSize? targetSize,
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.high,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    Map<String, Object?> decoderOptions = const <String, Object?>{},
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
  }) {
    return PixaRequest(
      source: PixaSource.exifThumbnail(path),
      targetSize: targetSize,
      decoderOptions: decoderOptions,
      pluginExecutionPolicy: pluginExecutionPolicy,
      cachePolicy: cachePolicy,
      priority: priority,
      retryPolicy: retryPolicy,
    );
  }

  /// Creates a request for a still frame extracted from a video.
  factory PixaRequest.videoFrame(
    String locator, {
    required Duration timestamp,
    PixaVideoFrameSelection frameSelection = PixaVideoFrameSelection.nearest,
    String? backend,
    Map<String, String> headers = const <String, String>{},
    PixaHeadersPolicy headersPolicy = const PixaHeadersPolicy(),
    String cacheNamespace = 'default',
    PixaTargetSize? targetSize,
    double scale = 1.0,
    BoxFit? fit,
    List<String> processors = const <String>[],
    Map<String, Object?> decoderOptions = const <String, Object?>{},
    PixaPluginExecutionPolicy pluginExecutionPolicy =
        const PixaPluginExecutionPolicy.runtimeOnly(),
    PixaCachePolicy cachePolicy = const PixaCachePolicy(),
    PixaPriority priority = PixaPriority.normal,
    PixaRetryPolicy retryPolicy = const PixaRetryPolicy.none(),
    PixaRequestLimits limits = const PixaRequestLimits(),
    PixaRedirectPolicy redirectPolicy = const PixaRedirectPolicy(),
    Map<String, Object?> metadata = const <String, Object?>{},
  }) {
    return PixaRequest(
      source: PixaSource.videoFrame(
        locator,
        timestamp: timestamp,
        frameSelection: frameSelection,
        backend: backend,
      ),
      headers: headers,
      headersPolicy: headersPolicy,
      cacheNamespace: cacheNamespace,
      targetSize: targetSize,
      scale: scale,
      fit: fit,
      processors: processors,
      decoderOptions: decoderOptions,
      pluginExecutionPolicy: pluginExecutionPolicy,
      cachePolicy: cachePolicy,
      priority: priority,
      retryPolicy: retryPolicy,
      limits: limits,
      redirectPolicy: redirectPolicy,
      metadata: metadata,
    );
  }

  /// Primary image source.
  final PixaSource source;

  /// Optional secondary sources for cache-first or multi-source selection.
  final List<PixaSource> sources;

  /// HTTP headers for network requests.
  final Map<String, String> headers;

  /// Policy controlling which headers affect cache identity.
  final PixaHeadersPolicy headersPolicy;

  /// Cache namespace.
  final String cacheNamespace;

  /// Target decode size.
  final PixaTargetSize? targetSize;

  /// Image scale.
  final double scale;

  /// Intended fit.
  final BoxFit? fit;

  /// Stable processor descriptors.
  final List<String> processors;

  /// Stable decoder option material that affects decoded output identity.
  ///
  /// Values must be deterministic null/bool/int/finite-double/String,
  /// Uint8List, List, or Map data without identity cycles. Common typed lists
  /// remain typed after the immutable snapshot. These options do not affect the
  /// original encoded byte cache key, so decode variants can still share the
  /// same source fetch and encoded cache entry.
  final Map<String, Object?> decoderOptions;

  /// Which plugin execution layers this request explicitly permits.
  final PixaPluginExecutionPolicy pluginExecutionPolicy;

  /// Cache behavior.
  final PixaCachePolicy cachePolicy;

  /// Scheduler priority.
  final PixaPriority priority;

  /// Retry behavior.
  final PixaRetryPolicy retryPolicy;

  /// Resource limits.
  final PixaRequestLimits limits;

  /// Redirect safety policy.
  final PixaRedirectPolicy redirectPolicy;

  /// Caller metadata that does not affect cache identity.
  final Map<String, Object?> metadata;

  /// Optional low-resolution request displayed before this request.
  final PixaRequest? lowRes;

  /// Stable cache key.
  PixaCacheKey get cacheKey => _pixaRequestCacheKeys[this] ??= _buildCacheKey();

  PixaCacheKeyMaterial get _cacheKeyMaterial =>
      _pixaRequestCacheKeyMaterials[this] ??= _buildCacheKeyMaterial();

  PixaCacheKeyMaterial _buildCacheKeyMaterial() {
    return PixaCacheKeyMaterial.fromParts(<Object?>[
      cacheNamespace,
      source.cacheMaterial,
      sources
          .map((PixaSource source) => source.cacheMaterial)
          .toList(growable: false),
      headersPolicy.keyMaterial(headers),
      _privatePartitionMaterial,
      targetSize?.width,
      targetSize?.height,
      scale,
      fit?.name,
      processors,
      decoderOptions,
      pluginExecutionPolicy.runtime,
      pluginExecutionPolicy.dart,
      pluginExecutionPolicy.platform,
      pluginExecutionPolicy.external,
      cachePolicy.privateDiskCache,
      redirectPolicy.allowCrossHostRedirects,
      redirectPolicy.allowHttpsToHttp,
    ]);
  }

  PixaCacheKey _buildCacheKey() {
    return PixaCacheKey.fromMaterial(
      _cacheKeyMaterial,
      debugLabel: '${source.safeLabel}#$cacheNamespace',
    );
  }

  /// Stable key for the original encoded bytes before decode-size or processor variants.
  PixaCacheKey get encodedCacheKey =>
      _pixaRequestEncodedCacheKeys[this] ??= _buildEncodedCacheKey();

  PixaCacheKey _buildEncodedCacheKey() {
    return PixaCacheKey.fromParts(<Object?>[
      cacheNamespace,
      source.cacheMaterial,
      headersPolicy.keyMaterial(headers),
      _privatePartitionMaterial,
      cachePolicy.privateDiskCache,
      redirectPolicy.allowCrossHostRedirects,
      redirectPolicy.allowHttpsToHttp,
    ], debugLabel: 'encoded:${source.safeLabel}#$cacheNamespace');
  }

  Object get _privatePartitionMaterial {
    return switch (source) {
      PixaNetworkSource(:final uri) =>
        PixaRedactor.privateNetworkPartitionMaterial(uri, headers),
      _ => PixaRedactor.privateHeaderPartitionMaterial(headers),
    };
  }

  /// Copy with selected overrides.
  PixaRequest copyWith({
    PixaSource? source,
    List<PixaSource>? sources,
    Map<String, String>? headers,
    PixaHeadersPolicy? headersPolicy,
    String? cacheNamespace,
    PixaTargetSize? targetSize,
    double? scale,
    BoxFit? fit,
    List<String>? processors,
    Map<String, Object?>? decoderOptions,
    PixaPluginExecutionPolicy? pluginExecutionPolicy,
    PixaCachePolicy? cachePolicy,
    PixaPriority? priority,
    PixaRetryPolicy? retryPolicy,
    PixaRequestLimits? limits,
    PixaRedirectPolicy? redirectPolicy,
    Map<String, Object?>? metadata,
    PixaRequest? lowRes,
  }) {
    final PixaRequest copy = PixaRequest._(
      source: source ?? this.source,
      headers: headers == null ? this.headers : _snapshotHeaders(headers),
      headersPolicy: headersPolicy == null
          ? this.headersPolicy
          : headersPolicy._snapshot(),
      cacheNamespace: cacheNamespace ?? this.cacheNamespace,
      targetSize: targetSize ?? this.targetSize,
      scale: scale ?? this.scale,
      fit: fit ?? this.fit,
      processors: processors == null
          ? this.processors
          : List<String>.unmodifiable(processors),
      decoderOptions: decoderOptions == null
          ? this.decoderOptions
          : _snapshotObjectMap(decoderOptions, argumentName: 'decoderOptions'),
      pluginExecutionPolicy:
          pluginExecutionPolicy ?? this.pluginExecutionPolicy,
      cachePolicy: cachePolicy ?? this.cachePolicy,
      priority: priority ?? this.priority,
      retryPolicy: retryPolicy ?? this.retryPolicy,
      limits: limits ?? this.limits,
      redirectPolicy: redirectPolicy ?? this.redirectPolicy,
      metadata: metadata == null
          ? this.metadata
          : _snapshotObjectMap(metadata, argumentName: 'metadata'),
      lowRes: lowRes ?? this.lowRes,
      sources: sources == null
          ? this.sources
          : List<PixaSource>.unmodifiable(sources),
    );
    _validateRuntimeRequestValues(
      scale: copy.scale,
      targetSize: copy.targetSize,
      retryPolicy: copy.retryPolicy,
      limits: copy.limits,
      pluginExecutionPolicy: copy.pluginExecutionPolicy,
      cachePolicy: copy.cachePolicy,
    );
    return copy;
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is PixaRequest &&
            other._cacheKeyMaterial.isEquivalentTo(_cacheKeyMaterial);
  }

  @override
  int get hashCode => cacheKey.hashCode;
}

const int _maxPortableUsize = 0xffffffff;

Map<String, String> _snapshotHeaders(Map<String, String> headers) {
  final Map<String, String> canonicalNames = <String, String>{};
  final Map<String, String> snapshot = <String, String>{};
  for (final MapEntry<String, String> entry in headers.entries) {
    final String normalized = entry.key.toLowerCase();
    if (canonicalNames.containsKey(normalized)) {
      throw ArgumentError(
        'headers contains duplicate names that differ only by case: '
        '$normalized',
      );
    }
    canonicalNames[normalized] = entry.key;
    snapshot[entry.key] = entry.value;
  }
  return Map<String, String>.unmodifiable(snapshot);
}

Map<String, Object?> _snapshotObjectMap(
  Map<String, Object?> values, {
  required String argumentName,
}) {
  return _snapshotSupportedValue(
        values,
        argumentName: argumentName,
        path: argumentName,
        activeCollections: HashSet<Object>.identity(),
      )
      as Map<String, Object?>;
}

Object? _snapshotSupportedValue(
  Object? value, {
  required String argumentName,
  required String path,
  required Set<Object> activeCollections,
}) {
  if (value == null || value is bool || value is int || value is String) {
    return value;
  }
  if (value is double) {
    if (!value.isFinite) {
      throw ArgumentError(
        '$argumentName contains a non-finite double at $path.',
      );
    }
    return value;
  }
  if (value is Uint8List) {
    return Uint8List.fromList(value).asUnmodifiableView();
  }
  if (value is List) {
    return _snapshotList(
      value,
      argumentName: argumentName,
      path: path,
      activeCollections: activeCollections,
    );
  }
  if (value is Map) {
    return _snapshotMap(
      value,
      argumentName: argumentName,
      path: path,
      activeCollections: activeCollections,
    );
  }
  throw ArgumentError(
    '$argumentName contains unsupported value type ${value.runtimeType} at '
    '$path; use null, bool, int, finite double, String, Uint8List, List, or '
    'Map.',
  );
}

Object _snapshotList(
  List<dynamic> value, {
  required String argumentName,
  required String path,
  required Set<Object> activeCollections,
}) {
  _enterSnapshotCollection(value, path, activeCollections);
  try {
    if (value is List<int>) {
      return List<int>.unmodifiable(value);
    }
    if (value is List<double>) {
      return List<double>.unmodifiable(<double>[
        for (int index = 0; index < value.length; index++)
          _snapshotSupportedValue(
                value[index],
                argumentName: argumentName,
                path: '$path[$index]',
                activeCollections: activeCollections,
              )
              as double,
      ]);
    }
    if (value is List<String>) {
      return List<String>.unmodifiable(value);
    }
    if (value is List<bool>) {
      return List<bool>.unmodifiable(value);
    }
    if (value is List<Uint8List>) {
      return List<Uint8List>.unmodifiable(<Uint8List>[
        for (int index = 0; index < value.length; index++)
          _snapshotSupportedValue(
                value[index],
                argumentName: argumentName,
                path: '$path[$index]',
                activeCollections: activeCollections,
              )
              as Uint8List,
      ]);
    }
    if (value is List<Map<String, Object?>>) {
      return List<Map<String, Object?>>.unmodifiable(<Map<String, Object?>>[
        for (int index = 0; index < value.length; index++)
          _snapshotSupportedValue(
                value[index],
                argumentName: argumentName,
                path: '$path[$index]',
                activeCollections: activeCollections,
              )
              as Map<String, Object?>,
      ]);
    }
    return List<Object?>.unmodifiable(<Object?>[
      for (int index = 0; index < value.length; index++)
        _snapshotSupportedValue(
          value[index],
          argumentName: argumentName,
          path: '$path[$index]',
          activeCollections: activeCollections,
        ),
    ]);
  } finally {
    activeCollections.remove(value);
  }
}

Object _snapshotMap(
  Map<dynamic, dynamic> value, {
  required String argumentName,
  required String path,
  required Set<Object> activeCollections,
}) {
  _enterSnapshotCollection(value, path, activeCollections);
  try {
    if (value is Map<String, String>) {
      return Map<String, String>.unmodifiable(value);
    }
    if (value is Map<String, int>) {
      return Map<String, int>.unmodifiable(value);
    }
    if (value is Map<String, double>) {
      return Map<String, double>.unmodifiable(<String, double>{
        for (final MapEntry<String, double> entry in value.entries)
          entry.key:
              _snapshotSupportedValue(
                    entry.value,
                    argumentName: argumentName,
                    path: '$path.${entry.key}',
                    activeCollections: activeCollections,
                  )
                  as double,
      });
    }
    if (value is Map<String, bool>) {
      return Map<String, bool>.unmodifiable(value);
    }
    if (value is Map<String, Object?>) {
      final Map<String, Object?> snapshot = <String, Object?>{};
      for (final MapEntry<String, Object?> entry in value.entries) {
        snapshot[entry.key] = _snapshotSupportedValue(
          entry.value,
          argumentName: argumentName,
          path: '$path.${entry.key}',
          activeCollections: activeCollections,
        );
      }
      return Map<String, Object?>.unmodifiable(snapshot);
    }
    final Map<Object?, Object?> snapshot = <Object?, Object?>{};
    int index = 0;
    for (final MapEntry<dynamic, dynamic> entry in value.entries) {
      final Object? key = _snapshotSupportedValue(
        entry.key,
        argumentName: argumentName,
        path: '$path.key[$index]',
        activeCollections: activeCollections,
      );
      snapshot[key] = _snapshotSupportedValue(
        entry.value,
        argumentName: argumentName,
        path: '$path.value[$index]',
        activeCollections: activeCollections,
      );
      index += 1;
    }
    return Map<Object?, Object?>.unmodifiable(snapshot);
  } finally {
    activeCollections.remove(value);
  }
}

void _enterSnapshotCollection(
  Object value,
  String path,
  Set<Object> activeCollections,
) {
  if (!activeCollections.add(value)) {
    throw ArgumentError('Request data contains an identity cycle at $path.');
  }
}

void _validateRuntimeRequestValues({
  required double scale,
  required PixaTargetSize? targetSize,
  required PixaRetryPolicy retryPolicy,
  required PixaRequestLimits limits,
  required PixaPluginExecutionPolicy pluginExecutionPolicy,
  required PixaCachePolicy cachePolicy,
}) {
  if (!scale.isFinite || scale <= 0) {
    throw ArgumentError.value(scale, 'scale', 'must be finite and positive');
  }
  _validateDimension(targetSize?.width, 'targetSize.width');
  _validateDimension(targetSize?.height, 'targetSize.height');
  if (retryPolicy.maxAttempts < 1 || retryPolicy.maxAttempts > 16) {
    throw ArgumentError.value(
      retryPolicy.maxAttempts,
      'retryPolicy.maxAttempts',
      'must be between 1 and the runtime maximum of 16',
    );
  }
  if (retryPolicy.delay.isNegative) {
    throw ArgumentError.value(
      retryPolicy.delay,
      'retryPolicy.delay',
      'must not be negative',
    );
  }
  if (retryPolicy.jitter.isNegative) {
    throw ArgumentError.value(
      retryPolicy.jitter,
      'retryPolicy.jitter',
      'must not be negative',
    );
  }
  if (!pluginExecutionPolicy.runtime &&
      !pluginExecutionPolicy.dart &&
      !pluginExecutionPolicy.platform &&
      !pluginExecutionPolicy.external) {
    throw ArgumentError.value(
      pluginExecutionPolicy,
      'pluginExecutionPolicy',
      'must enable at least one execution layer',
    );
  }
  if (cachePolicy.maxAge?.isNegative ?? false) {
    throw ArgumentError.value(
      cachePolicy.maxAge,
      'cachePolicy.maxAge',
      'must not be negative',
    );
  }
  _validatePositivePortableUsize(
    limits.maxEncodedBytes,
    'limits.maxEncodedBytes',
  );
  _validatePositive(limits.maxDecodedPixels, 'limits.maxDecodedPixels');
  _validatePositivePortableUsize(
    limits.maxAnimationFrames,
    'limits.maxAnimationFrames',
  );
  _validatePositiveMilliseconds(
    limits.maxAnimationDuration,
    'limits.maxAnimationDuration',
  );
  _validatePositivePortableUsize(
    limits.maxProcessorOutputBytes,
    'limits.maxProcessorOutputBytes',
  );
  if (limits.maxRedirects < 0 || limits.maxRedirects > _maxPortableUsize) {
    throw ArgumentError.value(
      limits.maxRedirects,
      'limits.maxRedirects',
      'must be between 0 and $_maxPortableUsize',
    );
  }
  _validatePositiveMilliseconds(limits.timeout, 'limits.timeout');
  _validatePositiveMilliseconds(limits.connectTimeout, 'limits.connectTimeout');
  _validatePositiveMilliseconds(limits.idleTimeout, 'limits.idleTimeout');
}

void _validateDimension(int? value, String name) {
  if (value != null && (value <= 0 || value > 0xffffffff)) {
    throw ArgumentError.value(value, name, 'must fit a positive uint32');
  }
}

void _validatePositivePortableUsize(int value, String name) {
  if (value <= 0 || value > _maxPortableUsize) {
    throw ArgumentError.value(
      value,
      name,
      'must be between 1 and $_maxPortableUsize',
    );
  }
}

void _validatePositive(int value, String name) {
  if (value <= 0) {
    throw ArgumentError.value(value, name, 'must be positive');
  }
}

void _validatePositiveMilliseconds(Duration value, String name) {
  if (value.inMilliseconds <= 0) {
    throw ArgumentError.value(value, name, 'must be at least 1 millisecond');
  }
}

final Expando<PixaCacheKey> _pixaRequestCacheKeys = Expando<PixaCacheKey>(
  'PixaRequest.cacheKey',
);
final Expando<PixaCacheKeyMaterial> _pixaRequestCacheKeyMaterials =
    Expando<PixaCacheKeyMaterial>('PixaRequest.cacheKeyMaterial');
final Expando<PixaCacheKey> _pixaRequestEncodedCacheKeys =
    Expando<PixaCacheKey>('PixaRequest.encodedCacheKey');
