import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/models/models.dart';
import '../../core/ui/widgets/minute_ticker.dart';
import '../../core/util/clock_format.dart';
import '../../core/util/route_label.dart';
import '../../core/util/trip_status_text.dart';
import 'admin_models.dart';

/// The route stop closest to a bus, with its straight-line distance.
typedef NearestStop = ({AdminStop stop, double distanceM});

/// Straight-line distance in metres (haversine).
double distanceMetres(double lat1, double lng1, double lat2, double lng2) {
  const earthRadiusM = 6371000.0;
  double rad(double deg) => deg * math.pi / 180;
  final dLat = rad(lat2 - lat1);
  final dLng = rad(lng2 - lng1);
  final a =
      math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(lat1)) *
          math.cos(rad(lat2)) *
          math.pow(math.sin(dLng / 2), 2);
  return 2 * earthRadiusM * math.asin(math.min(1, math.sqrt(a)));
}

/// Nearest stop of the bus's own route, or null when its stops are unknown.
NearestStop? nearestStop(LiveBus bus, Iterable<AdminRoute> routes) {
  NearestStop? best;
  for (final route in routes) {
    if (route.id != bus.routeId) continue;
    for (final stop in route.stops) {
      final d = distanceMetres(bus.lat, bus.lng, stop.lat, stop.lng);
      if (best == null || d < best.distanceM) best = (stop: stop, distanceM: d);
    }
  }
  return best;
}

/// The bus's route named the way it is driving ("Delina to Handwara" on the
/// way back), from the end stops of its route in [routes]; the stored name
/// when those stops are unknown.
String busRouteLabel(LiveBus bus, Iterable<AdminRoute> routes) {
  for (final route in routes) {
    if (route.id != bus.routeId || route.stops.length < 2) continue;
    return directionalRouteName(
      name: bus.routeName,
      direction: bus.direction,
      stops: [
        for (final stop in route.stops)
          Stop(
            id: stop.id,
            name: stop.name,
            lat: stop.lat,
            lng: stop.lng,
            sequence: stop.sequence,
            distAlongM: null,
          ),
      ],
    );
  }
  return bus.routeName;
}

/// "just now", "4 min ago", "1 h 5 min ago".
String formatAgo(Duration age) {
  final minutes = age.inMinutes;
  if (minutes < 1) return 'just now';
  if (minutes < 60) return '$minutes min ago';
  final rest = minutes % 60;
  return '${minutes ~/ 60} h${rest == 0 ? '' : ' $rest min'} ago';
}

/// "Delayed for 7 min", "Broken down for 12 min"; the minutes count from
/// `delayed_since` so they keep moving while the sheet is open.
String attentionStatusText(LiveBus bus, DateTime now) {
  final delay = bus.delayAt(now);
  final since = delay == null ? '' : ' for ${delayText(delay)}';
  if (bus.status == 'breakdown') return 'Broken down$since';
  if (bus.state == BusState.offline) return 'Offline (no recent fixes)';
  if (bus.status == 'delayed') return 'Delayed$since';
  if (bus.state == BusState.stale) return 'Signal stale';
  return 'On time';
}

/// The driver's reason from the stop report ("Stuck in traffic: Jam at the
/// gate"), else the trip note students see (or the automatic "Stopped").
String? attentionReasonText(LiveBus bus) {
  final report = bus.stopReport;
  final note = report?.note?.trim();
  final code = report?.reason;
  if (code != null) {
    final label = StopReason.parse(code)?.label ?? code;
    return note == null || note.isEmpty ? label : '$label: $note';
  }
  final tripNote = bus.note?.trim();
  return tripNote == null || tripNote.isEmpty ? null : tripNote;
}

/// Details behind a bus "Attention" row: what is wrong, where the bus is and
/// the reason the driver gave. [onOpenBuses] leads to the Buses list.
Future<void> showBusAttentionSheet(
  BuildContext context, {
  required LiveBus bus,
  Iterable<AdminRoute> routes = const [],
  VoidCallback? onOpenBuses,
  DateTime? now,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheetContext) => MinuteTicker(
    now: now == null ? null : () => now,
    builder: (context, clock) => BusAttentionDetails(
      bus: bus,
      routeName: busRouteLabel(bus, routes),
      nearest: nearestStop(bus, routes),
      now: clock,
      onOpenBuses: onOpenBuses == null
          ? null
          : () {
              Navigator.pop(sheetContext);
              onOpenBuses();
            },
    ),
  ),
);

class BusAttentionDetails extends StatelessWidget {
  const BusAttentionDetails({
    super.key,
    required this.bus,
    required this.now,
    this.routeName,
    this.nearest,
    this.onOpenBuses,
  });

  final LiveBus bus;
  final DateTime now;

  /// The route as driven; the stored name when null.
  final String? routeName;
  final NearestStop? nearest;
  final VoidCallback? onOpenBuses;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final report = bus.stopReport;
    final reason = attentionReasonText(bus);
    final near = nearest;
    // Where the bus stopped, as the server saw it; else the nearest stop to
    // its last fix, worked out here.
    final place = report?.nearestStopName != null
        ? 'Near ${report!.nearestStopName}'
        : near == null
        ? null
        : near.distanceM < 50
        ? 'At ${near.stop.name}'
        : '${near.distanceM.round()} m from ${near.stop.name}';
    final lat = report?.lat ?? bus.lat;
    final lng = report?.lng ?? bus.lng;
    final rows = <(String, String)>[
      ('Status', attentionStatusText(bus, now)),
      ('Route', routeName ?? bus.routeName),
      ('Direction', bus.direction.label),
      if (report != null)
        (
          'Stopped',
          'Since ${formatClock(report.startedAt)} '
              '(${formatAgo(now.difference(report.startedAt))})',
        ),
      ('Reason', reason ?? 'No reason given yet'),
      (
        'Last fix',
        '${formatClock(bus.lastFixAt)} (${formatAgo(now.difference(bus.lastFixAt))})',
      ),
      ('Location', place ?? 'Nearest stop unknown'),
      ('Coordinates', '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}'),
    ];
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          key: const Key('bus-attention-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Bus ${bus.label}', style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            for (final (label, value) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 110,
                      child: Text(
                        label,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        value,
                        key: Key('bus-attention-${label.toLowerCase()}'),
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  ],
                ),
              ),
            if (onOpenBuses != null) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                key: const Key('bus-attention-open-buses'),
                onPressed: onOpenBuses,
                child: const Text('Open buses'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
