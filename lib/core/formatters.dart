import 'package:intl/intl.dart';

final NumberFormat _integer = NumberFormat.decimalPattern();
final DateFormat _dateTime = DateFormat('yyyy-MM-dd HH:mm:ss');
final DateFormat _dateTimeShort = DateFormat('MMM d, HH:mm');
final DateFormat _clock = DateFormat('HH:mm:ss');

String formatInt(num? value) {
  if (value == null) return '0';
  return _integer.format(value.round());
}

String formatPercentValue(num? value, {int digits = 1}) {
  if (value == null || value.isNaN) return '0%';
  return '${value.toStringAsFixed(digits)}%';
}

String formatDurationShort(Duration? duration) {
  if (duration == null || duration <= Duration.zero) return '0s';
  final days = duration.inDays;
  final hours = duration.inHours % 24;
  final minutes = duration.inMinutes % 60;
  final seconds = duration.inSeconds % 60;
  if (days > 0) return '${days}d ${hours}h';
  if (hours > 0) return '${hours}h ${minutes}m';
  if (minutes > 0) return '${minutes}m ${seconds}s';
  return '${seconds}s';
}

/// Binary units, like `docker` and Portainer show them.
String formatBytes(num? bytes, {int digits = 1}) {
  if (bytes == null || bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final precision = value >= 100 || unit == 0 ? 0 : digits;
  return '${value.toStringAsFixed(precision)} ${units[unit]}';
}

String formatBytesPerSecond(num? bytes) => '${formatBytes(bytes)}/s';

String formatDateTime(DateTime? value, {bool short = false}) {
  if (value == null) return 'unknown';
  return short ? _dateTimeShort.format(value) : _dateTime.format(value);
}

String formatClock(DateTime? value) {
  if (value == null) return '--:--:--';
  return _clock.format(value);
}

String formatRelative(DateTime? value, {DateTime? now}) {
  if (value == null) return 'never';
  final difference = (now ?? DateTime.now()).difference(value);
  if (difference.isNegative || difference.inSeconds < 60) return 'just now';
  if (difference.inMinutes < 60) return '${difference.inMinutes} min ago';
  if (difference.inHours < 24) return '${difference.inHours} h ago';
  if (difference.inDays < 30) return '${difference.inDays} d ago';
  return formatDateTime(value, short: true);
}

/// `sha256:0123456789ab...` → `0123456789ab`.
String shortId(String? id, {int length = 12}) {
  if (id == null || id.isEmpty) return '';
  final raw = id.contains(':') ? id.substring(id.indexOf(':') + 1) : id;
  return raw.length <= length ? raw : raw.substring(0, length);
}

/// Docker names come with a leading slash (`/web`).
String containerName(List<String> names, {String fallback = ''}) {
  if (names.isEmpty) return fallback;
  final name = names.first;
  return name.startsWith('/') ? name.substring(1) : name;
}
