import 'request.dart';

/// Package-internal identity for request policies that affect load behavior.
final class PixaRequestLoadPolicyKey {
  /// Builds the identity used by provider and pipeline coalescing.
  PixaRequestLoadPolicyKey.fromRequest(PixaRequest request)
    : cachePolicy = request.cachePolicy,
      limits = request.limits,
      redirectPolicy = request.redirectPolicy,
      retryMode = request.retryPolicy.mode,
      retryMaxAttempts = request.retryPolicy.maxAttempts,
      retryDelay = request.retryPolicy.delay,
      retryJitter = request.retryPolicy.jitter;

  /// Cache read, write, freshness, and privacy behavior.
  final PixaCachePolicy cachePolicy;

  /// Resource and timeout limits enforced for this consumer.
  final PixaRequestLimits limits;

  /// Redirect boundaries enforced while fetching this request.
  final PixaRedirectPolicy redirectPolicy;

  /// Retry algorithm.
  final PixaRetryMode retryMode;

  /// Maximum attempts including the initial request.
  final int retryMaxAttempts;

  /// Base retry delay.
  final Duration retryDelay;

  /// Maximum retry jitter.
  final Duration retryJitter;

  @override
  bool operator ==(Object other) {
    return other is PixaRequestLoadPolicyKey &&
        other.cachePolicy == cachePolicy &&
        other.limits == limits &&
        other.redirectPolicy == redirectPolicy &&
        other.retryMode == retryMode &&
        other.retryMaxAttempts == retryMaxAttempts &&
        other.retryDelay == retryDelay &&
        other.retryJitter == retryJitter;
  }

  @override
  int get hashCode => Object.hash(
    cachePolicy,
    limits,
    redirectPolicy,
    retryMode,
    retryMaxAttempts,
    retryDelay,
    retryJitter,
  );
}
