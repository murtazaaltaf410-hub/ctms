/// Status text shared by every role: "On time", "Delayed · 7 min",
/// "Breakdown · 12 min".
library;

/// `on_time` | `delayed` | `breakdown` as people read it.
String tripStatusLabel(String status) => switch (status) {
  'on_time' => 'On time',
  'delayed' => 'Delayed',
  'breakdown' => 'Breakdown',
  _ => status,
};

/// How long the trip has been off time. Prefers [delayedSince] so the minutes
/// keep counting between server messages; falls back to [delaySeconds]. Null
/// while on time or when the server sent neither.
Duration? currentDelay({
  required String status,
  int? delaySeconds,
  DateTime? delayedSince,
  DateTime? now,
}) {
  if (status == 'on_time') return null;
  if (delayedSince != null) {
    final elapsed = (now ?? DateTime.now()).toUtc().difference(
      delayedSince.toUtc(),
    );
    return elapsed.isNegative ? Duration.zero : elapsed;
  }
  return delaySeconds == null ? null : Duration(seconds: delaySeconds);
}

/// "7 min", "1 h 5 min", or "<1 min".
String delayText(Duration delay) {
  final minutes = delay.inMinutes;
  if (minutes < 1) return '<1 min';
  if (minutes < 60) return '$minutes min';
  final rest = minutes % 60;
  return rest == 0
      ? '${minutes ~/ 60} h'
      : '${minutes ~/ 60} h $rest min';
}

/// "Delayed · 7 min"; just the label when on time or the delay is unknown.
String statusWithDelay(String status, Duration? delay) {
  final label = tripStatusLabel(status);
  return delay == null || status == 'on_time'
      ? label
      : '$label · ${delayText(delay)}';
}
