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
  bool _needsDeferral = true;

  /// Controls whether this image needs scroll deferral notifications.
  ///
  /// Resolved images remain registered so a provider replacement can reuse the
  /// coordinator, but they do not need to participate in the hot scroll path.
  void setNeedsDeferral(bool value) {
    if (_isDisposed || value == _needsDeferral) {
      return;
    }
    _needsDeferral = value;
    _registry.setNeedsDeferral(position, _token, value);
  }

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
    // Deferral is intended for large vertical feeds. Horizontal carousels are
    // typically small, user-visible collections; deferring their unresolved
    // images makes a swipe replace the banner with a placeholder until the
    // gesture ends. Keep those requests active so Flutter can show them as
    // soon as the encoded bytes and decode are ready.
    if (position.axis != Axis.vertical) {
      return PixaScrollDeferRegistration._(
        position: position,
        registry: this,
        token: Object(),
        deferred: false,
      );
    }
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

  void setNeedsDeferral(ScrollPosition position, Object token, bool value) {
    _coordinators[position]?.setNeedsDeferral(token, value);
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
  bool _hasViewContext = false;
  BuildContext? _viewContext;

  bool register({
    required Object token,
    required BuildContext? Function() context,
    required ValueChanged<bool> onChanged,
  }) {
    _entries[token] = _PixaScrollEntry(context: context, onChanged: onChanged);
    final BuildContext? candidate = context();
    if (candidate != null && View.maybeOf(candidate) != null) {
      _viewContext = candidate;
    }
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

  void setNeedsDeferral(Object token, bool value) {
    final _PixaScrollEntry? entry = _entries[token];
    if (entry == null || entry.needsDeferral == value) {
      return;
    }
    entry.needsDeferral = value;
    if (value && _deferred && entry.context() != null) {
      entry.onChanged(true);
    }
  }

  void _evaluate() {
    BuildContext context =
        position.context.notificationContext ?? position.context.storageContext;
    if (View.maybeOf(context) == null && _viewContext != null) {
      context = _viewContext!;
    }
    if (!_hasViewContext && View.maybeOf(context) == null) {
      return;
    }
    _hasViewContext = true;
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
      if (entry.needsDeferral && entry.context() != null) {
        entry.onChanged(next);
      }
    }
  }
}

final class _PixaScrollEntry {
  _PixaScrollEntry({required this.context, required this.onChanged});

  final BuildContext? Function() context;
  final ValueChanged<bool> onChanged;
  bool needsDeferral = true;
}
