/// Properties and traits, as Flutter's channel can carry them: null, booleans, whole numbers and
/// decimals — each kept as its type, so an event's property types match a native app's — strings,
/// lists and maps. A `DateTime` becomes its ISO 8601 text in UTC; anything else, its `toString()`.
Map<String, Object?> channelValues(Map<String, Object?> values) =>
    {for (final entry in values.entries) entry.key: _value(entry.value)};

Object? _value(Object? value) {
  if (value == null || value is bool || value is int || value is double || value is String) {
    return value;
  }
  if (value is DateTime) return value.toUtc().toIso8601String();
  if (value is Map) return {for (final entry in value.entries) '${entry.key}': _value(entry.value)};
  if (value is Iterable) return [for (final item in value) _value(item)];
  return value.toString();
}
