import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/models/live_bus.dart';
import '../../core/util/clock_format.dart';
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

/// "just now", "4 min ago", "1 h 5 min ago".
String formatAgo(Duration age) {
  final minutes = age.inMinutes;
  if (minutes < 1) return 'just now';
  if (minutes < 60) return '$minutes min ago';
  final rest = minutes % 60;
  return '${minutes ~/ 60} h${rest == 0 ? '' : ' $rest min'} ago';
}

String _statusText(LiveBus bus) {
  if (bus.status == 'breakdown') return 'Broken down';
  if (bus.state == BusState.offline) return 'Offline (no recent fixes)';
  if (bus.status == 'delayed') return 'Delayed';
  if (bus.state == BusState.stale) return 'Signal stale';
  return 'On time';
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
  builder: (sheetContext) => BusAttentionDetails(
    bus: bus,
    nearest: nearestStop(bus, routes),
    now: now ?? DateTime.now(),
    onOpenBuses: onOpenBuses == null
        ? null
        : () {
            Navigator.pop(sheetContext);
            onOpenBuses();
          },
  ),
);

class BusAttentionDetails extends StatelessWidget {
  const BusAttentionDetails({
    super.key,
    required this.bus,
    required this.now,
    this.nearest,
    this.onOpenBuses,
  });

  final LiveBus bus;
  final DateTime now;
  final NearestStop? nearest;
  final VoidCallback? onOpenBuses;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final note = bus.note?.trim();
    final near = nearest;
    final place = near == null
        ? null
        : near.distanceM < 50
        ? 'At ${near.stop.name}'
        : '${near.distanceM.round()} m from ${near.stop.name}';
    final rows = <(String, String)>[
      ('Status', _statusText(bus)),
      ('Route', bus.routeName),
      ('Direction', bus.direction.label),
      // The driver's reason (or the server's automatic "Stopped").
      ('Reason', note == null || note.isEmpty ? 'No reason given yet' : note),
      (
        'Last fix',
        '${formatClock(bus.lastFixAt)} (${formatAgo(now.difference(bus.lastFixAt))})',
      ),
      ('Location', place ?? 'Nearest stop unknown'),
      (
        'Coordinates',
        '${bus.lat.toStringAsFixed(5)}, ${bus.lng.toStringAsFixed(5)}',
      ),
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
