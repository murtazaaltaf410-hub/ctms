import 'package:ctms/core/models/models.dart';
import 'package:ctms/core/ui/theme.dart';
import 'package:ctms/features/student/journey/journey_widgets.dart';
import 'package:ctms/features/student/student_home_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Pickup pickup({
  String? seenAt,
  String decision = 'auto',
  String status = 'waiting',
}) => Pickup.fromJson({
  'id': 'p1',
  'route_id': 'r1',
  'route_name': 'Handwara Line',
  'direction': 'to_campus',
  'lat': 34.3,
  'lng': 74.35,
  'label': 'Near the mosque',
  'status': status,
  'created_at': '2026-11-09T03:20:00Z',
  'expires_at': '2026-11-09T04:20:00Z',
  'decision': decision,
  'seen_at': seenAt,
});

LiveBus liveBus({String direction = 'from_campus', String? delayedSince}) =>
    LiveBus.fromJson({
      'bus_id': 'b1',
      'label': 'Bus 1',
      'trip_id': 't1',
      'route_id': 'r1',
      'route_name': 'Handwara Line',
      'direction': direction,
      'lat': 34.3,
      'lng': 74.35,
      'status': delayedSince == null ? 'on_time' : 'delayed',
      'last_fix_at': '2026-11-09T03:30:00Z',
      'recorded_at': '2026-11-09T03:30:00Z',
      'state': 'live',
      'delayed_since': delayedSince,
    });

final route = RouteDetail.fromJson({
  'id': 'r1',
  'name': 'Handwara Line',
  'status': 'active',
  'polyline': null,
  'length_m': null,
  'stops': [
    {
      'id': 's1',
      'name': 'Handwara',
      'lat': 34.4,
      'lng': 74.3,
      'sequence': 1,
      'dist_along_m': null,
    },
    {
      'id': 's2',
      'name': 'Delina',
      'lat': 34.2,
      'lng': 74.4,
      'sequence': 2,
      'dist_along_m': null,
    },
  ],
});

void main() {
  Future<void> show(WidgetTester tester, Pickup value) => tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: PickupStatusCard(pickup: value)),
    ),
  );

  String title(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('pickup-title'))).data!;

  testWidgets('sent until the driver has seen it, then received', (
    tester,
  ) async {
    await show(tester, pickup());
    expect(title(tester), 'Sent to driver');
    await show(tester, pickup(seenAt: '2026-11-09T03:25:00Z'));
    expect(title(tester), 'Driver received your request');
  });

  testWidgets('another bus: waiting for a decision, then accepted', (
    tester,
  ) async {
    await show(tester, pickup(decision: 'needs_decision'));
    expect(title(tester), 'Sent to driver');
    expect(find.textContaining('has to accept'), findsOneWidget);
    await show(
      tester,
      pickup(decision: 'needs_decision', seenAt: '2026-11-09T03:25:00Z'),
    );
    expect(title(tester), 'Driver received your request');
    await show(tester, pickup(decision: 'accepted'));
    expect(title(tester), 'Driver accepted your pickup');
  });

  group('studentMapData', () {
    test('shows the student\'s own waiting pin at its location', () {
      final data = studentMapData(
        colors: CtmsColors.light,
        buses: const [],
        route: route,
        pickup: pickup(),
      );
      final pin = data.pickups.single;
      expect(pin.position.latitude, 34.3);
      expect(pin.position.longitude, 74.35);
      expect(pin.label, 'Near the mosque');
    });

    test('no pin once rejected or no longer waiting', () {
      for (final gone in [
        pickup(decision: 'rejected'),
        pickup(status: 'picked_up'),
      ]) {
        expect(
          studentMapData(
            colors: CtmsColors.light,
            buses: const [],
            route: route,
            pickup: gone,
          ).pickups,
          isEmpty,
        );
      }
    });

    test('bus detail names the route as driven and counts the delay', () {
      final now = DateTime.utc(2026, 11, 9, 3, 40);
      final data = studentMapData(
        colors: CtmsColors.light,
        buses: [liveBus(delayedSince: '2026-11-09T03:33:00Z')],
        route: route,
        now: now,
      );
      expect(data.buses.single.detail, 'Delina to Handwara · Delayed · 7 min');
    });
  });
}
