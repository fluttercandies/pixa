import 'dart:collection';

import 'package:flutter/widgets.dart';

final _PixaScrollCoordinatorRegistry _pixaScrollCoordinatorRegistry =
    _PixaScrollCoordinatorRegistry();

/// Package-internal registration for shared scroll deferral state.
final class PixaScrollDeferRegistration {
  PixaScrollDeferRegistration._({
    required this.position,
    required _PixaScrollCoordinatorRegistry registry,
    required Object token,
    required this.deferred,
  }) : _registry = registry,
       _token = token;

  /// Scroll position whose coordinator owns this registration.
  final ScrollPosition position;
  final _PixaScrollCoordinatorRegistry _registry;
  final Object _token;

  /// Deferral state observed when the registration was created.
  final bool deferred;
  bool _isDisposed = false;

  /// Removes this item from the shared scroll coordinator.
  void dispose() {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    _registry.unregister(position, _token);
  }
}

/// Registers one owned image with the coordinator for [position].
PixaScrollDeferRegistration registerPixaScrollDeferral({
  required ScrollPosition position,
  required BuildContext? Function() context,
  required ValueChanged<bool> onChanged,
}) {
  return _pixaScrollCoordinatorRegistry.register(
    position: position,
    context: context,
    onChanged: onChanged,
  );
}

final class _PixaScrollCoordinatorRegistry {
  final HashMap<ScrollPosition, _PixaScrollCoordinator> _coordinators =
      HashMap<ScrollPosition, _PixaScrollCoordinator>.identity();

  PixaScrollDeferRegistration register({
    required ScrollPosition position,
    required BuildContext? Function() context,
    required ValueChanged<bool> onChanged,
  }) {
    final _PixaScrollCoordinator coordinator = _coordinators.putIfAbsent(
      position,
      () => _PixaScrollCoordinator(
        position: position,
        onEmpty: () => _coordinators.remove(position),
      ),
    );
    final Object token = Object();
    final bool deferred = coordinator.register(
      token: token,
      context: context,
      onChanged: onChanged,
    );
    return PixaScrollDeferRegistration._(
      position: position,
      registry: this,
      token: token,
      deferred: deferred,
    );
  }

  void unregister(ScrollPosition position, Object token) {
    _coordinators[position]?.unregister(token);
  }
}

final class _PixaScrollCoordinator {
  _PixaScrollCoordinator({required this.position, required this.onEmpty}) {
    position.addListener(_evaluate);
    position.isScrollingNotifier.addListener(_evaluate);
  }

  final ScrollPosition position;
  final VoidCallback onEmpty;
  final LinkedHashMap<Object, _PixaScrollEntry> _entries =
      LinkedHashMap<Object, _PixaScrollEntry>();
  bool _deferred = false;
  bool _hasEvaluated = false;

  bool register({
    required Object token,
    required BuildContext? Function() context,
    required ValueChanged<bool> onChanged,
  }) {
    _entries[token] = _PixaScrollEntry(context: context, onChanged: onChanged);
    if (!_hasEvaluated) {
      _evaluate();
    }
    return _deferred;
  }

  void unregister(Object token) {
    _entries.remove(token);
    if (_entries.isNotEmpty) {
      return;
    }
    position.removeListener(_evaluate);
    position.isScrollingNotifier.removeListener(_evaluate);
    onEmpty();
  }

  void _evaluate() {
    if (_firstActiveContext() == null) {
      return;
    }
    final BuildContext context =
        position.context.notificationContext ?? position.context.storageContext;
    if (View.maybeOf(context) == null) {
      return;
    }
    final bool next = position.recommendDeferredLoading(context);
    final bool changed = !_hasEvaluated || next != _deferred;
    _hasEvaluated = true;
    _deferred = next;
    if (!changed) {
      return;
    }
    final List<_PixaScrollEntry> entries = _entries.values.toList(
      growable: false,
    );
    for (final _PixaScrollEntry entry in entries) {
      if (entry.context() != null) {
        entry.onChanged(next);
      }
    }
  }

  BuildContext? _firstActiveContext() {
    for (final _PixaScrollEntry entry in _entries.values) {
      final BuildContext? context = entry.context();
      if (context != null) {
        return context;
      }
    }
    return null;
  }
}

final class _PixaScrollEntry {
  const _PixaScrollEntry({required this.context, required this.onChanged});

  final BuildContext? Function() context;
  final ValueChanged<bool> onChanged;
}
