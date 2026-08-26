import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'pixa.dart';
import 'request.dart';
import 'request_load_policy.dart';

/// Builds a request for an item index.
typedef PixaIndexedRequestBuilder = PixaRequest? Function(int index);

/// Runs one prefetch operation.
typedef PixaPrefetchRunner =
    Future<void> Function(
      PixaRequest request, {
      required PixaPrefetchTarget target,
    });

/// Queue snapshot for predictive prefetch debug surfaces and benchmarks.
final class PixaPredictivePrefetcherSnapshot {
  /// Creates a predictive prefetch snapshot.
  const PixaPredictivePrefetcherSnapshot({
    required this.generation,
    required this.active,
    required this.inFlight,
    required this.pending,
    required this.currentPending,
    required this.stalePending,
    required this.recent,
    required this.skippedPending,
  });

  /// Current viewport generation.
  final int generation;

  /// Active prefetch operations.
  final int active;

  /// In-flight dedupe keys.
  final int inFlight;

  /// Pending queued operations.
  final int pending;

  /// Pending operations that belong to the current generation.
  final int currentPending;

  /// Pending operations retained from older generations.
  final int stalePending;

  /// Recently completed dedupe keys.
  final int recent;

  /// Pending operations skipped because a newer viewport superseded them.
  final int skippedPending;

  /// JSON-like representation for debug UIs.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'generation': generation,
      'active': active,
      'inFlight': inFlight,
      'pending': pending,
      'currentPending': currentPending,
      'stalePending': stalePending,
      'recent': recent,
      'skippedPending': skippedPending,
    };
  }
}

/// Component-agnostic predictive prefetcher for scrollable galleries.
final class PixaPredictivePrefetcher {
  /// Creates a predictive prefetcher.
  PixaPredictivePrefetcher({
    required this.requestBuilder,
    this.target = PixaPrefetchTarget.diskOnly,
    this.forwardItemCount = 12,
    this.backwardItemCount = 2,
    this.maxConcurrent = 2,
    this.recentCapacity = 256,
    PixaPrefetchRunner? runPrefetch,
  }) : assert(forwardItemCount >= 0),
       assert(backwardItemCount >= 0),
       assert(maxConcurrent > 0),
       assert(recentCapacity >= 0),
       _runPrefetch = runPrefetch;

  /// Creates requests for item indexes.
  final PixaIndexedRequestBuilder requestBuilder;

  /// Cache target used by default.
  final PixaPrefetchTarget target;

  /// Number of items to prefetch after the visible range.
  final int forwardItemCount;

  /// Number of items to prefetch before the visible range.
  final int backwardItemCount;

  /// Maximum concurrent prefetch operations owned by this prefetcher.
  final int maxConcurrent;

  /// Number of completed cache keys remembered for dedupe.
  final int recentCapacity;

  final PixaPrefetchRunner? _runPrefetch;
  final Set<Object> _inFlight = <Object>{};
  final Set<Object> _pendingKeys = <Object>{};
  final LinkedHashSet<Object> _recent = LinkedHashSet<Object>();
  final ListQueue<_QueuedPrefetch> _pending = ListQueue<_QueuedPrefetch>();
  int _active = 0;
  int _generation = 0;
  int _skippedPending = 0;
  bool _reusePendingOnNextPlan = true;
  _PrefetchViewport? _lastPlannedViewport;
  _PrefetchBatch? _currentBatch;

  /// Captures current queue state for debug surfaces and benchmarks.
  PixaPredictivePrefetcherSnapshot snapshot() {
    return PixaPredictivePrefetcherSnapshot(
      generation: _generation,
      active: _active,
      inFlight: _inFlight.length,
      pending: _pending.length,
      currentPending: _pending.length,
      stalePending: 0,
      recent: _recent.length,
      skippedPending: _skippedPending,
    );
  }

  /// Prefetches around a visible index range.
  Future<void> prefetchAround({
    required int firstVisibleIndex,
    required int lastVisibleIndex,
    required int itemCount,
    PixaPrefetchTarget? target,
    BuildContext? context,
  }) async {
    if (itemCount < 0) {
      throw ArgumentError.value(itemCount, 'itemCount', 'must not be negative');
    }
    if (firstVisibleIndex > lastVisibleIndex) {
      throw ArgumentError.value(
        firstVisibleIndex,
        'firstVisibleIndex',
        'must be <= lastVisibleIndex',
      );
    }
    if (itemCount == 0 ||
        lastVisibleIndex < 0 ||
        firstVisibleIndex >= itemCount) {
      return;
    }

    final int first = firstVisibleIndex.clamp(0, itemCount - 1).toInt();
    final int last = lastVisibleIndex.clamp(0, itemCount - 1).toInt();
    final PixaPrefetchTarget effectiveTarget = target ?? this.target;
    final _PrefetchViewport viewport = _PrefetchViewport(
      first: first,
      last: last,
      itemCount: itemCount,
      target: effectiveTarget,
      context: context,
    );
    if (_pending.isNotEmpty && _canReusePendingPlan(viewport)) {
      final List<int> retainedIndexes = <int>[
        for (final _QueuedPrefetch work in _pending)
          if (work.index < viewport.first || work.index > viewport.last)
            work.index,
      ];
      if (retainedIndexes.length == _pending.length) {
        final Future<void>? current = _currentBatch?.future;
        if (current != null) {
          await current;
        }
        return;
      }
      final Future<void>? previous = _currentBatch?.future;
      final int generation = ++_generation;
      final List<_QueuedPrefetch> retained = _takeOverlappingPending(
        retainedIndexes,
        effectiveTarget,
        context,
      );
      if (retained.isNotEmpty) {
        await _enqueueBatch(
          const <_PlannedPrefetch>[],
          effectiveTarget,
          context,
          generation,
          retained: retained,
        );
      } else if (previous != null) {
        await previous;
      }
      return;
    }
    final List<int> plannedIndexes = _plannedIndexes(
      first,
      last,
      itemCount,
    ).toList(growable: false);
    if (_pending.isEmpty) {
      final List<_PlannedPrefetch> requests = _plannedRequests(
        plannedIndexes,
        effectiveTarget,
      );
      if (requests.isEmpty) {
        return;
      }
      _reusePendingOnNextPlan = true;
      final int generation = ++_generation;
      _lastPlannedViewport = viewport;
      return _enqueueBatch(requests, effectiveTarget, context, generation);
    }
    final int generation = ++_generation;
    final List<_QueuedPrefetch> retained = _takeOverlappingPending(
      plannedIndexes,
      effectiveTarget,
      context,
    );
    final List<_PlannedPrefetch> requests = _plannedRequests(
      plannedIndexes,
      effectiveTarget,
      retained: retained,
    );
    if (requests.isEmpty && retained.isEmpty) {
      return;
    }
    _lastPlannedViewport = viewport;
    return _enqueueBatch(
      requests,
      effectiveTarget,
      context,
      generation,
      retained: retained,
    );
  }

  /// Clears in-memory dedupe history. Does not cancel active operations.
  void clearHistory() {
    _recent.clear();
    _reusePendingOnNextPlan = false;
    _lastPlannedViewport = null;
  }

  bool _canReusePendingPlan(_PrefetchViewport viewport) {
    final _PrefetchViewport? previous = _lastPlannedViewport;
    if (previous == null ||
        previous.itemCount != viewport.itemCount ||
        previous.target != viewport.target ||
        !identical(previous.context, viewport.context)) {
      return false;
    }
    if (previous.first == viewport.first && previous.last == viewport.last) {
      return true;
    }
    final bool movingForward =
        viewport.first >= previous.first && viewport.last >= previous.last;
    if (movingForward) {
      final int threshold = math.max(1, forwardItemCount ~/ 2);
      return viewport.last - previous.last < threshold;
    }
    final bool movingBackward =
        viewport.first <= previous.first && viewport.last <= previous.last;
    if (movingBackward) {
      final int threshold = math.max(1, backwardItemCount ~/ 2);
      return previous.first - viewport.first < threshold;
    }
    return false;
  }

  List<_PlannedPrefetch> _plannedRequests(
    List<int> indexes,
    PixaPrefetchTarget target, {
    List<_QueuedPrefetch> retained = const <_QueuedPrefetch>[],
  }) {
    final Set<int> retainedIndexes = <int>{
      for (final _QueuedPrefetch work in retained) work.index,
    };
    final Set<Object> scheduled = <Object>{
      for (final _QueuedPrefetch work in retained) work.key,
    };
    final List<_PlannedPrefetch> requests = <_PlannedPrefetch>[];
    for (final int index in indexes) {
      if (retainedIndexes.contains(index)) {
        continue;
      }
      final PixaRequest? request = requestBuilder(index);
      if (request == null) {
        continue;
      }
      final Object key = _dedupeKeyFor(request, target);
      if (_inFlight.contains(key) ||
          _pendingKeys.contains(key) ||
          _recent.contains(key) ||
          !scheduled.add(key)) {
        continue;
      }
      requests.add(_PlannedPrefetch(index: index, request: request, key: key));
    }
    return requests;
  }

  Iterable<int> _plannedIndexes(int first, int last, int itemCount) sync* {
    final int forwardEnd = math.min(
      itemCount - 1,
      last.saturatingAdd(forwardItemCount),
    );
    for (int index = last + 1; index <= forwardEnd; index++) {
      yield index;
    }

    final int backwardEnd = math.max(0, first - backwardItemCount);
    for (int index = first - 1; index >= backwardEnd; index--) {
      yield index;
    }
  }

  Future<void> _enqueueBatch(
    List<_PlannedPrefetch> requests,
    PixaPrefetchTarget target,
    BuildContext? context,
    int generation, {
    List<_QueuedPrefetch> retained = const <_QueuedPrefetch>[],
  }) {
    final _PrefetchBatch batch = _PrefetchBatch(
      requests.length + retained.length,
    );
    _currentBatch = batch;
    for (final _QueuedPrefetch work in retained) {
      work
        ..generation = generation
        ..batch = batch;
      _pendingKeys.add(work.key);
      _pending.add(work);
    }
    for (final _PlannedPrefetch planned in requests) {
      _pendingKeys.add(planned.key);
      _pending.add(
        _QueuedPrefetch(
          index: planned.index,
          request: planned.request,
          key: planned.key,
          target: target,
          context: context,
          generation: generation,
          batch: batch,
        ),
      );
    }
    _pumpQueue();
    return batch.future;
  }

  List<_QueuedPrefetch> _takeOverlappingPending(
    List<int> plannedIndexes,
    PixaPrefetchTarget target,
    BuildContext? context,
  ) {
    final Set<int> desired = plannedIndexes.toSet();
    final List<_QueuedPrefetch> retained = <_QueuedPrefetch>[];
    final Map<_PrefetchBatch, int> releasedByBatch = <_PrefetchBatch, int>{};
    while (_pending.isNotEmpty) {
      final _QueuedPrefetch work = _pending.removeFirst();
      _pendingKeys.remove(work.key);
      releasedByBatch.update(
        work.batch,
        (int count) => count + 1,
        ifAbsent: () => 1,
      );
      final bool overlaps =
          _reusePendingOnNextPlan &&
          work.target == target &&
          identical(work.context, context) &&
          desired.remove(work.index);
      if (overlaps) {
        retained.add(work);
      } else {
        _skippedPending++;
      }
    }
    for (final MapEntry<_PrefetchBatch, int> entry in releasedByBatch.entries) {
      entry.key.completeSkipped(entry.value);
    }
    _reusePendingOnNextPlan = true;
    return retained;
  }

  void _pumpQueue() {
    while (_active < maxConcurrent && _pending.isNotEmpty) {
      final _QueuedPrefetch work = _pending.removeFirst();
      _pendingKeys.remove(work.key);
      _active++;
      _inFlight.add(work.key);
      unawaited(_runWork(work));
    }
  }

  Future<void> _runWork(_QueuedPrefetch work) async {
    var completed = false;
    try {
      await _run(work.request, work.target, work.context);
      completed = true;
      if (work.generation == _generation) {
        _remember(work.key);
        work.batch.completeOne();
      } else {
        work.batch.completeSkipped(1);
      }
    } on Object catch (error, stackTrace) {
      if (work.generation == _generation) {
        work.batch.completeOne(error: error, stackTrace: stackTrace);
      } else {
        work.batch.completeSkipped(1);
      }
    } finally {
      _inFlight.remove(work.key);
      _active--;
      if (!completed && work.generation != _generation) {
        _recent.remove(work.key);
      }
      _pumpQueue();
    }
  }

  Future<void> _run(
    PixaRequest request,
    PixaPrefetchTarget target,
    BuildContext? context,
  ) {
    final PixaPrefetchRunner? runner = _runPrefetch;
    if (runner != null) {
      return runner(request, target: target);
    }
    return Pixa.prefetch(request, target: target, context: context);
  }

  void _remember(Object key) {
    if (recentCapacity == 0) {
      return;
    }
    if (!_recent.add(key)) {
      _recent.remove(key);
      _recent.add(key);
    }
    while (_recent.length > recentCapacity) {
      _recent.remove(_recent.first);
    }
  }

  Object _dedupeKeyFor(PixaRequest request, PixaPrefetchTarget target) {
    return switch (target) {
      PixaPrefetchTarget.diskOnly ||
      PixaPrefetchTarget.encodedMemory => request.encodedCacheKey.value,
      PixaPrefetchTarget.decodedPrewarm => _DecodedPrefetchDedupeKey(
        cacheKey: request.cacheKey.value,
        loadPolicy: PixaRequestLoadPolicyKey.fromRequest(request),
      ),
    };
  }
}

final class _DecodedPrefetchDedupeKey {
  const _DecodedPrefetchDedupeKey({
    required this.cacheKey,
    required this.loadPolicy,
  });

  final String cacheKey;
  final PixaRequestLoadPolicyKey loadPolicy;

  @override
  bool operator ==(Object other) {
    return other is _DecodedPrefetchDedupeKey &&
        other.cacheKey == cacheKey &&
        other.loadPolicy == loadPolicy;
  }

  @override
  int get hashCode => Object.hash(cacheKey, loadPolicy);
}

final class _QueuedPrefetch {
  _QueuedPrefetch({
    required this.index,
    required this.request,
    required this.key,
    required this.target,
    required this.context,
    required this.generation,
    required this.batch,
  });

  final int index;
  final PixaRequest request;
  final Object key;
  final PixaPrefetchTarget target;
  final BuildContext? context;
  int generation;
  _PrefetchBatch batch;
}

final class _PlannedPrefetch {
  const _PlannedPrefetch({
    required this.index,
    required this.request,
    required this.key,
  });

  final int index;
  final PixaRequest request;
  final Object key;
}

final class _PrefetchViewport {
  const _PrefetchViewport({
    required this.first,
    required this.last,
    required this.itemCount,
    required this.target,
    required this.context,
  });

  final int first;
  final int last;
  final int itemCount;
  final PixaPrefetchTarget target;
  final BuildContext? context;
}

final class _PrefetchBatch {
  _PrefetchBatch(this._remaining);

  final Completer<void> _completer = Completer<void>();
  int _remaining;
  Object? _firstError;
  StackTrace? _firstStackTrace;

  Future<void> get future => _completer.future;

  void completeSkipped(int count) {
    if (count <= 0 || _completer.isCompleted) {
      return;
    }
    _remaining -= count;
    _finishIfComplete();
  }

  void completeOne({Object? error, StackTrace? stackTrace}) {
    _firstError ??= error;
    _firstStackTrace ??= stackTrace;
    _complete();
  }

  void _complete() {
    if (_completer.isCompleted) {
      return;
    }
    _remaining--;
    _finishIfComplete();
  }

  void _finishIfComplete() {
    if (_remaining > 0) {
      return;
    }
    if (_firstError != null) {
      _completer.completeError(_firstError!, _firstStackTrace);
      return;
    }
    _completer.complete();
  }
}

extension on int {
  int saturatingAdd(int value) {
    final int result = this + value;
    if (result < this) {
      return 0x7fffffffffffffff;
    }
    return result;
  }
}
