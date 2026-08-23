import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'runtime/runtime_bridge.dart';

/// Internal canonical request material shared by identity checks and hashing.
///
/// The top-level parts are copied. Nested values must already be recursively
/// immutable, deterministic cache-key data owned by Pixa request snapshots.
@internal
@immutable
final class PixaCacheKeyMaterial {
  /// Copies trusted immutable cache-key parts into a fixed ordered list.
  factory PixaCacheKeyMaterial.fromParts(Iterable<Object?> parts) {
    return PixaCacheKeyMaterial._(List<Object?>.unmodifiable(parts));
  }

  const PixaCacheKeyMaterial._(this.parts);

  /// Ordered values consumed by the canonical cache-key encoder.
  final List<Object?> parts;

  /// Whether both materials would encode to the same canonical bytes.
  bool isEquivalentTo(PixaCacheKeyMaterial other) {
    return _canonicalValuesEqual(parts, other.parts);
  }
}

/// Stable, redacted key used by Pixa caches and Flutter ImageCache.
@immutable
final class PixaCacheKey {
  /// Creates a cache key from normalized key material.
  factory PixaCacheKey.fromParts(
    Iterable<Object?> parts, {
    String? debugLabel,
  }) {
    return PixaCacheKey.fromMaterial(
      PixaCacheKeyMaterial.fromParts(parts),
      debugLabel: debugLabel,
    );
  }

  /// Creates a key from already snapshotted canonical material.
  factory PixaCacheKey.fromMaterial(
    PixaCacheKeyMaterial material, {
    String? debugLabel,
  }) {
    final Uint8List encoded = _CanonicalCacheKeyEncoder.encode(material.parts);
    final PixaRuntimeHashPair hashes = PixaRuntimeBridge.cacheKeyHashPair(
      encoded,
    );
    final String primaryHex = PixaRuntimeBridge.uint64Hex(hashes.primary);
    final String secondaryHex = PixaRuntimeBridge.uint64Hex(hashes.secondary);
    return PixaCacheKey._(
      value: '$primaryHex$secondaryHex',
      materialHash: hashes.secondary,
      debugLabel: debugLabel ?? 'pixa:$primaryHex$secondaryHex',
    );
  }

  const PixaCacheKey._({
    required this.value,
    required this.materialHash,
    required this.debugLabel,
  });

  /// Hex-encoded stable key safe for filenames and logs.
  final String value;

  /// Secondary hash used to reduce accidental collisions in memory structures.
  final int materialHash;

  /// Redacted human-readable label.
  final String debugLabel;

  @override
  bool operator ==(Object other) {
    return other is PixaCacheKey &&
        other.value == value &&
        other.materialHash == materialHash;
  }

  @override
  int get hashCode => Object.hash(value, materialHash);

  @override
  String toString() => debugLabel;
}

bool _canonicalValuesEqual(Object? first, Object? second) {
  if (identical(first, second)) {
    return true;
  }
  if (first == null || second == null) {
    return false;
  }
  if (first is bool || second is bool) {
    return first is bool && second is bool && first == second;
  }
  if (first is int || second is int) {
    return first is int && second is int && first == second;
  }
  if (first is double || second is double) {
    return first is double &&
        second is double &&
        _doubleBits(first) == _doubleBits(second);
  }
  if (first is String || second is String) {
    return first is String &&
        second is String &&
        _canonicalStringsEqual(first, second);
  }
  if (first is Uint8List || second is Uint8List) {
    return first is Uint8List &&
        second is Uint8List &&
        _byteListsEqual(first, second);
  }
  if (first is List || second is List) {
    if (first is! List || second is! List || first.length != second.length) {
      return false;
    }
    for (var index = 0; index < first.length; index += 1) {
      if (!_canonicalValuesEqual(first[index], second[index])) {
        return false;
      }
    }
    return true;
  }
  if (first is Map || second is Map) {
    if (first is! Map || second is! Map || first.length != second.length) {
      return false;
    }
    return _canonicalMapsEqual(first, second);
  }
  return false;
}

bool _canonicalMapsEqual(
  Map<dynamic, dynamic> first,
  Map<dynamic, dynamic> second,
) {
  if (_hasOnlyStringKeys(first) && _hasOnlyStringKeys(second)) {
    for (final MapEntry<dynamic, dynamic> entry in first.entries) {
      final String key = entry.key as String;
      if (!second.containsKey(key) ||
          !_canonicalValuesEqual(entry.value, second[key])) {
        return _canonicalEncodedMapsEqual(first, second);
      }
    }
    return true;
  }

  return _canonicalEncodedMapsEqual(first, second);
}

bool _canonicalEncodedMapsEqual(
  Map<dynamic, dynamic> first,
  Map<dynamic, dynamic> second,
) {
  final Uint8List firstEncoded = _CanonicalCacheKeyEncoder._encodeValue(
    first,
    'firstMap',
    HashSet<Object>.identity(),
  );
  final Uint8List secondEncoded = _CanonicalCacheKeyEncoder._encodeValue(
    second,
    'secondMap',
    HashSet<Object>.identity(),
  );
  return _byteListsEqual(firstEncoded, secondEncoded);
}

bool _canonicalStringsEqual(String first, String second) {
  return first == second ||
      _byteListsEqual(utf8.encode(first), utf8.encode(second));
}

bool _hasOnlyStringKeys(Map<dynamic, dynamic> value) {
  for (final Object? key in value.keys) {
    if (key is! String) {
      return false;
    }
  }
  return true;
}

int _doubleBits(double value) {
  return (ByteData(
    8,
  )..setFloat64(0, value, Endian.big)).getUint64(0, Endian.big);
}

bool _byteListsEqual(List<int> first, List<int> second) {
  if (first.length != second.length) {
    return false;
  }
  for (var index = 0; index < first.length; index += 1) {
    if (first[index] != second[index]) {
      return false;
    }
  }
  return true;
}

final class _CanonicalCacheKeyEncoder {
  _CanonicalCacheKeyEncoder._();

  static Uint8List encode(Iterable<Object?> parts) {
    final List<Object?> snapshot = List<Object?>.unmodifiable(parts);
    return _encodeValue(snapshot, 'parts', HashSet<Object>.identity());
  }

  static Uint8List _encodeValue(
    Object? value,
    String path,
    Set<Object> activeCollections,
  ) {
    if (value == null) {
      return _frame(0x00, Uint8List(0));
    }
    if (value is bool) {
      return _frame(0x01, Uint8List.fromList(<int>[value ? 1 : 0]));
    }
    if (value is int) {
      return _frame(0x02, Uint8List.fromList(utf8.encode(value.toString())));
    }
    if (value is double) {
      if (!value.isFinite) {
        throw ArgumentError('Non-finite double at $path is not deterministic.');
      }
      final ByteData data = ByteData(8)..setFloat64(0, value, Endian.big);
      return _frame(0x03, data.buffer.asUint8List());
    }
    if (value is String) {
      return _frame(0x04, Uint8List.fromList(utf8.encode(value)));
    }
    if (value is Uint8List) {
      return _frame(0x05, value);
    }
    if (value is List) {
      _enterCollection(value, path, activeCollections);
      try {
        final BytesBuilder payload = BytesBuilder(copy: false);
        for (int index = 0; index < value.length; index++) {
          payload.add(
            _encodeValue(value[index], '$path[$index]', activeCollections),
          );
        }
        return _frame(0x06, payload.takeBytes());
      } finally {
        activeCollections.remove(value);
      }
    }
    if (value is Map) {
      _enterCollection(value, path, activeCollections);
      try {
        final List<_CanonicalMapEntry> entries = <_CanonicalMapEntry>[];
        int index = 0;
        for (final MapEntry<dynamic, dynamic> entry in value.entries) {
          entries.add(
            _CanonicalMapEntry(
              _encodeValue(entry.key, '$path.key[$index]', activeCollections),
              _encodeValue(
                entry.value,
                '$path.value[$index]',
                activeCollections,
              ),
            ),
          );
          index += 1;
        }
        entries.sort(_compareEntries);
        final BytesBuilder payload = BytesBuilder(copy: false);
        for (final _CanonicalMapEntry entry in entries) {
          payload
            ..add(entry.key)
            ..add(entry.value);
        }
        return _frame(0x07, payload.takeBytes());
      } finally {
        activeCollections.remove(value);
      }
    }
    throw ArgumentError(
      'Unsupported cache-key value type ${value.runtimeType} at $path; '
      'use null, bool, int, finite double, String, Uint8List, List, or Map.',
    );
  }

  static void _enterCollection(
    Object value,
    String path,
    Set<Object> activeCollections,
  ) {
    if (!activeCollections.add(value)) {
      throw ArgumentError(
        'Cache-key material contains an identity cycle at $path.',
      );
    }
  }

  static Uint8List _frame(int tag, Uint8List payload) {
    final ByteData length = ByteData(8)
      ..setUint64(0, payload.length, Endian.big);
    return (BytesBuilder(copy: false)
          ..addByte(tag)
          ..add(length.buffer.asUint8List())
          ..add(payload))
        .takeBytes();
  }

  static int _compareEntries(
    _CanonicalMapEntry first,
    _CanonicalMapEntry second,
  ) {
    final int keyOrder = _compareBytes(first.key, second.key);
    return keyOrder != 0 ? keyOrder : _compareBytes(first.value, second.value);
  }

  static int _compareBytes(Uint8List first, Uint8List second) {
    final int commonLength = first.length < second.length
        ? first.length
        : second.length;
    for (int index = 0; index < commonLength; index++) {
      final int order = first[index].compareTo(second[index]);
      if (order != 0) {
        return order;
      }
    }
    return first.length.compareTo(second.length);
  }
}

final class _CanonicalMapEntry {
  const _CanonicalMapEntry(this.key, this.value);

  final Uint8List key;
  final Uint8List value;
}
