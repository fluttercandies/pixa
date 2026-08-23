import 'dart:async';
import 'dart:collection';

import '../progress.dart';

/// Weak fanout for listener-level progress on shared Flutter ImageCache keys.
final PixaDecodedProgressRegistry pixaDecodedProgressRegistry =
    PixaDecodedProgressRegistry();

/// Progress listener retained by its owning provider, not by the registry.
final class PixaDecodedProgressListener {
  /// Creates a weakly tracked progress listener.
  PixaDecodedProgressListener(this.callback);

  /// Consumer callback.
  final void Function(PixaProgress progress) callback;
}

/// One active stream registration in the decoded progress registry.
final class PixaDecodedProgressSubscription {
  PixaDecodedProgressSubscription._(this._registry, this._entry);

  PixaDecodedProgressRegistry? _registry;
  _TrackedProgressListener? _entry;

  /// Releases this stream registration once.
  void dispose() {
    final PixaDecodedProgressRegistry? registry = _registry;
    final _TrackedProgressListener? entry = _entry;
    if (registry == null || entry == null) {
      return;
    }
    _registry = null;
    _entry = null;
    registry._release(entry);
  }
}

/// Fans progress out without strongly retaining providers or callbacks.
final class PixaDecodedProgressRegistry {
  /// Creates a weak progress registry.
  PixaDecodedProgressRegistry() {
    _finalizer = Finalizer<_TrackedProgressListener>(_removeCollected);
  }

  late final Finalizer<_TrackedProgressListener> _finalizer;
  final Map<Object, LinkedHashSet<_TrackedProgressListener>> _listenersByKey =
      <Object, LinkedHashSet<_TrackedProgressListener>>{};

  /// Tracks one consumer for an equal decoded cache identity.
  PixaDecodedProgressSubscription track({
    required Object key,
    required PixaDecodedProgressListener listener,
  }) {
    final LinkedHashSet<_TrackedProgressListener> listeners = _listenersByKey
        .putIfAbsent(key, LinkedHashSet<_TrackedProgressListener>.identity);
    for (final _TrackedProgressListener entry
        in List<_TrackedProgressListener>.of(listeners)) {
      final PixaDecodedProgressListener? existing = entry.listener.target;
      if (existing == null) {
        _remove(entry);
        continue;
      }
      if (identical(existing, listener)) {
        entry.retainCount += 1;
        return PixaDecodedProgressSubscription._(this, entry);
      }
    }

    final _TrackedProgressListener entry = _TrackedProgressListener(
      key: key,
      listener: WeakReference<PixaDecodedProgressListener>(listener),
      retainCount: 1,
    );
    listeners.add(entry);
    _finalizer.attach(listener, entry, detach: entry);
    return PixaDecodedProgressSubscription._(this, entry);
  }

  /// Delivers progress to every live consumer sharing [key].
  void emit(Object key, PixaProgress progress) {
    final LinkedHashSet<_TrackedProgressListener>? listeners =
        _listenersByKey[key];
    if (listeners == null) {
      return;
    }
    for (final _TrackedProgressListener entry
        in List<_TrackedProgressListener>.of(listeners)) {
      final PixaDecodedProgressListener? listener = entry.listener.target;
      if (listener == null) {
        _remove(entry);
        continue;
      }
      try {
        listener.callback(progress);
      } on Object catch (error, stackTrace) {
        Zone.current.handleUncaughtError(error, stackTrace);
      }
    }
  }

  void _removeCollected(_TrackedProgressListener entry) {
    _remove(entry, detachFinalizer: false);
  }

  void _release(_TrackedProgressListener entry) {
    if (entry.retainCount <= 0) {
      return;
    }
    entry.retainCount -= 1;
    if (entry.retainCount == 0) {
      _remove(entry);
    }
  }

  void _remove(_TrackedProgressListener entry, {bool detachFinalizer = true}) {
    final LinkedHashSet<_TrackedProgressListener>? listeners =
        _listenersByKey[entry.key];
    if (listeners == null || !listeners.remove(entry)) {
      return;
    }
    if (detachFinalizer) {
      _finalizer.detach(entry);
    }
    if (listeners.isEmpty) {
      _listenersByKey.remove(entry.key);
    }
  }
}

final class _TrackedProgressListener {
  _TrackedProgressListener({
    required this.key,
    required this.listener,
    required this.retainCount,
  });

  final Object key;
  final WeakReference<PixaDecodedProgressListener> listener;
  int retainCount;
}
