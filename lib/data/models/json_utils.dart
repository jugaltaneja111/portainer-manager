String asString(Object? value, [String fallback = '']) {
  if (value == null) return fallback;
  if (value is String) return value;
  return value.toString();
}

String? asStringOrNull(Object? value) {
  if (value == null) return null;
  final text = value.toString();
  return text.isEmpty ? null : text;
}

String? asTrimmedOrNull(Object? value) {
  final text = asStringOrNull(value)?.trim();
  if (text == null || text.isEmpty) return null;
  return text;
}

int asInt(Object? value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.round();
  if (value is String) return int.tryParse(value) ?? fallback;
  return fallback;
}

int? asIntOrNull(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.round();
  if (value is String) return int.tryParse(value);
  return null;
}

double asDouble(Object? value, [double fallback = 0]) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value) ?? fallback;
  return fallback;
}

double? asDoubleOrNull(Object? value) {
  if (value == null) return null;
  if (value is double) return value;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}

bool asBool(Object? value, [bool fallback = false]) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final lower = value.toLowerCase();
    if (lower == 'true' || lower == '1' || lower == 'yes') return true;
    if (lower == 'false' || lower == '0' || lower == 'no') return false;
  }
  return fallback;
}

bool? asBoolOrNull(Object? value) {
  if (value == null) return null;
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final lower = value.toLowerCase();
    if (lower == 'true' || lower == '1') return true;
    if (lower == 'false' || lower == '0') return false;
  }
  return null;
}

List<dynamic> asList(Object? value) {
  if (value is List) return value;
  return const [];
}

List<String> asStringList(Object? value) {
  return asList(value)
      .where((element) => element != null)
      .map((element) => element.toString())
      .toList(growable: false);
}

Map<String, dynamic> asMap(Object? value) {
  if (value is Map) {
    return value.map((key, item) => MapEntry(key.toString(), item));
  }
  return const {};
}

Map<String, num> asNumMap(Object? value) {
  final result = <String, num>{};
  asMap(value).forEach((key, item) {
    if (item is num) {
      result[key] = item;
    } else if (item is String) {
      final parsed = num.tryParse(item);
      if (parsed != null) result[key] = parsed;
    }
  });
  return result;
}

Map<String, String> asStringMap(Object? value) {
  final result = <String, String>{};
  asMap(value).forEach((key, item) {
    if (item != null) result[key] = item.toString();
  });
  return result;
}

DateTime? asDate(Object? value) {
  if (value == null) return null;
  if (value is DateTime) return value.toLocal();
  if (value is num) {
    return DateTime.fromMillisecondsSinceEpoch(value.toInt()).toLocal();
  }
  final text = value.toString().trim();
  if (text.isEmpty) return null;
  if (RegExp(r'^\d+$').hasMatch(text)) {
    return DateTime.fromMillisecondsSinceEpoch(int.parse(text)).toLocal();
  }
  return DateTime.tryParse(text)?.toLocal();
}

Map<String, dynamic> pruneNulls(Map<String, dynamic> map) {
  map.removeWhere((key, value) => value == null);
  return map;
}
