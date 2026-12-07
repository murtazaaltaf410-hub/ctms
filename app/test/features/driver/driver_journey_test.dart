import 'dart:async';

import 'package:ctms/core/models/models.dart';
import 'package:ctms/features/driver/driver_controller.dart';
import 'package:ctms/features/driver/driver_fix.dart';
import 'package:ctms/features/driver/driver_home_screen.dart';
import 'package:ctms/features/driver/driver_tracking.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers.dart';
import '../support.dart';

class MemoryBuffer implements FixBuffer {
  final cleared = <String>[];
  int pending = 3;

  @override
  Future<void> add(DriverFix fix) async {}
  @override
  Future<int> count(String tripId) async => pending;
  @override
  Future<List<DriverFix>> next(String tripId, int limit) async => const [];
  @override
  Future<void> remove(List<DriverFix> fixes) async {}
  @override
  Future<void> clearTrip(String tripId) async {
    cleared.add(tripId);
    pending = 0;
  }
}

class FakeLocations extends DriverLocationService {
  @override
  Future<LocationGate> check() async => LocationGate.ready;
}

class FakeTracker extends DriverTracker {
  FakeTracker(super.repository, super.buffer, super.locations);

  int stops = 0;

  @override
  Future<void> start(Trip trip, int batchLimit) async {}
  @override
  Future<void> recover(Trip trip, int batchLimit) async {}
  @override
  Future<void> flush(String tripId, int batchLimit) async {}
  @override
  Future<void> stop() async => stops++;
}

Map<String, dynamic> activeJson({
  String direction = 'to_campus',
  String? movedAt,
  String? closedBy,
  String? endedAt,
  String? arrivedAt,
}) => {
  'id': 't1',
  'bus_id': 'b1',
  'bus_label': 'Bus 1',
  'route_id': 'r1',
  'route_name': 'North Loop',
  'driver_id': 'u1',
  'schedule_id': null,
  'type': 'ad_hoc',
  'direction': direction,
  'scheduled_departure': null,
  'status': 'on_time',
  'note': null,
  'started_at': '2026-11-09T03:30:00Z',
  'ended_at': endedAt,
  'closed_by': closedBy,
  'moved_at': movedAt,
  'arrived_at': arrivedAt,
  'distance_m': 4200,
  'last_fix_at': null,
  'duration_s': 2100,
  'avg_speed_mps': 3.0,
};

void main() {
  late MemoryBuffer buffer;
  late FakeTracker tracker;

  Future<Harness> pump(WidgetTester tester, FakeHandler handler) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    buffer = MemoryBuffer();
    final h = Harness.create(
      role: UserRole.driver,
      overrides: [
        fixBufferProvider.overrideWithValue(buffer),
        driverLocationServiceProvider.overrideWithValue(FakeLocations()),
        driverTrackerProvider.overrideWith((ref) {
          tracker = FakeTracker(
            ref.watch(driverRepositoryProvider),
            buffer,
            FakeLocations(),
          );
          return tracker;
        }),
      ],
    );
    h.adapter.handler = handler;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: const MaterialApp(home: DriverHomeScreen()),
      ),
    );
    await tester.pumpAndSettle();
    return h;
  }

  /// Unmounts the screen and disposes the container so the 20 s refresh timer
  /// does not outlive the test.
  Future<void> close(WidgetTester tester, Harness h) async {
    await tester.pumpWidget(const SizedBox());
    h.container.dispose();
  }

  testWidgets('ready state offers Start Journey', (tester) async {
    final h = await pump(tester, (o) {
      if (o.path == 'routes') return jsonBody(200, {'items': []});
      return jsonBody(200, null);
    });
    expect(find.text('Start Journey'), findsOneWidget);
    expect(find.text('Start trip'), findsNothing);
    await close(tester, h);
  });

  testWidgets('to_campus journey shows direction, times and Reached campus', (
    tester,
  ) async {
    final h = await pump(tester, (o) {
      if (o.path == 'trips/active') {
        return jsonBody(200, activeJson(movedAt: '2026-11-09T03:36:00Z'));
      }
      if (o.path == 'routes') return jsonBody(200, {'items': []});
      return jsonBody(200, {'items': []});
    });
    expect(find.textContaining('Journey to campus'), findsOneWidget);
    expect(find.textContaining('Moving since'), findsOneWidget);
    expect(find.text('Reached campus'), findsOneWidget);
    expect(find.text('End trip'), findsNothing);

    await tester.ensureVisible(find.text('Reached campus'));
    await tester.pump();
    await tester.tap(find.text('Reached campus'));
    await tester.pumpAndSettle();
    expect(find.text('Reached campus?'), findsOneWidget);
    await tester.tap(find.text('Not yet'));
    await tester.pumpAndSettle();
    expect(h.adapter.to('trips/t1/end'), isEmpty);
    await close(tester, h);
  });

  testWidgets('from_campus journey says Reached home stop and hides moved', (
    tester,
  ) async {
    final h = await pump(tester, (o) {
      if (o.path == 'trips/active') {
        return jsonBody(200, activeJson(direction: 'from_campus'));
      }
      return jsonBody(200, {'items': []});
    });
    expect(find.textContaining('Journey from campus'), findsOneWidget);
    expect(find.textContaining('Moving since'), findsNothing);
    expect(find.text('Reached home stop'), findsOneWidget);
    await close(tester, h);
  });

  testWidgets('server arrival ends the journey, shows summary, clears buffer', (
    tester,
  ) async {
    var ended = false;
    final h = await pump(tester, (o) {
      if (o.path == 'trips/active') {
        return jsonBody(
          200,
          ended ? null : activeJson(movedAt: '2026-11-09T03:36:00Z'),
        );
      }
      if (o.path == 'trips/t1/end') {
        return jsonBody(
          200,
          activeJson(
            movedAt: '2026-11-09T03:36:00Z',
            closedBy: 'arrival',
            endedAt: '2026-11-09T04:05:00Z',
            arrivedAt: '2026-11-09T04:05:00Z',
          ),
        );
      }
      if (o.path == 'routes') return jsonBody(200, {'items': []});
      return jsonBody(200, {'items': []});
    });
    expect(find.text('Reached campus'), findsOneWidget);

    ended = true;
    unawaited(
      h.container.read(driverControllerProvider.notifier).refreshActive(),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('You have reached campus. Journey ended and saved.'),
      findsOneWidget,
    );
    expect(find.textContaining('Distance: 4200 m'), findsOneWidget);
    expect(tracker.stops, greaterThan(0));
    expect(buffer.cleared, ['t1']);

    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('Start Journey'), findsOneWidget);
    expect(h.container.read(driverControllerProvider).trip, isNull);
    expect(h.container.read(driverControllerProvider).summary, isNull);
    await close(tester, h);
  });

  testWidgets('a 404 on a fix upload ends the journey the same way', (
    tester,
  ) async {
    final h = await pump(tester, (o) {
      if (o.path == 'trips/active') return jsonBody(200, activeJson());
      if (o.path == 'trips/t1/end') {
        return jsonBody(
          200,
          activeJson(
            closedBy: 'arrival',
            endedAt: '2026-11-09T04:05:00Z',
            arrivedAt: '2026-11-09T04:05:00Z',
          ),
        );
      }
      return jsonBody(200, {'items': []});
    });
    tracker.onTripGone!('t1');
    await tester.pumpAndSettle();
    expect(
      find.text('You have reached campus. Journey ended and saved.'),
      findsOneWidget,
    );
    expect(buffer.cleared, ['t1']);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await close(tester, h);
  });

  testWidgets('journey card, controls and report sheet', (tester) async {
    final h = await pump(tester, (o) {
      if (o.path == 'trips/active') return jsonBody(200, activeJson());
      if (o.path == 'trips/t1/roster') {
        return jsonBody(200, {
          'items': [
            {'name': 'Aisha Khan', 'department': 'Physics'},
          ],
        });
      }
      return jsonBody(200, {'items': []});
    });
    expect(find.byKey(const Key('journey-card')), findsOneWidget);
    expect(find.text('ON DUTY · BUS 1'), findsOneWidget);
    expect(find.text('4.2 km'), findsOneWidget);
    expect(find.text('Assigned'), findsOneWidget);
    expect(find.text('Precise location active'), findsOneWidget);

    await tester.tap(find.byKey(const Key('roster-tile')));
    await tester.pumpAndSettle();
    expect(find.text('Aisha Khan'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('report-tile')));
    await tester.pumpAndSettle();
    expect(find.text('Update status'), findsOneWidget);
    await close(tester, h);
  });

  Map<String, dynamic> profileJson({String? routeId = 'r1', bool bus = true}) =>
      {
        'id': 'u1',
        'name': 'Manzoor Ahmad',
        'phone': null,
        'has_photo': false,
        'bus': bus
            ? {
                'id': 'b1',
                'label': 'Bus 1',
                'plate': 'JK01 A 1234',
                'default_route_id': routeId,
              }
            : null,
      };

  Map<String, dynamic> routeDetail() => {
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
  };

  testWidgets(
    "ready state shows the driver's assigned route, not the bus default",
    (tester) async {
      // The bus default is r1, but the admin assigned only r2 to this driver.
      final h = await pump(tester, (o) {
        if (o.path == 'me/driver-profile') return jsonBody(200, profileJson());
        if (o.path == 'routes/assigned') {
          return jsonBody(200, {
            'items': [
              {'id': 'r2', 'name': 'Handwara Line', 'stop_count': 2},
            ],
          });
        }
        if (o.path == 'routes/r2') {
          return jsonBody(200, {...routeDetail(), 'id': 'r2'});
        }
        if (o.path == 'trips/start') return jsonBody(201, activeJson());
        return jsonBody(200, null);
      });
      // One assigned route: shown read-only, no choice to make.
      expect(find.byKey(const Key('route-choices')), findsNothing);
      await tester.tap(find.text('To campus'));
      await tester.pumpAndSettle();
      expect(find.text('Handwara to Delina'), findsOneWidget);
      await tester.tap(find.text('From campus'));
      await tester.pumpAndSettle();
      expect(find.text('Delina to Handwara'), findsOneWidget);
      expect(h.adapter.to('routes/r1'), isEmpty);
      await close(tester, h);
    },
  );

  testWidgets('several assigned routes: the driver picks one before start', (
    tester,
  ) async {
    final h = await pump(tester, (o) {
      if (o.path == 'me/driver-profile') return jsonBody(200, profileJson());
      if (o.path == 'routes/assigned') {
        return jsonBody(200, {
          'items': [
            {'id': 'r1', 'name': 'Handwara Line', 'stop_count': 2},
            {'id': 'r2', 'name': 'Other Line', 'stop_count': 2},
          ],
        });
      }
      if (o.path == 'routes/r1') return jsonBody(200, routeDetail());
      if (o.path == 'routes/r2') {
        return jsonBody(200, {...routeDetail(), 'id': 'r2'});
      }
      return jsonBody(200, null);
    });
    FilledButton startButton() => tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Start Journey'),
        matching: find.byWidgetPredicate((w) => w is FilledButton),
      ),
    );
    // Nothing is preselected, not even the bus default (r1).
    expect(find.byKey(const Key('route-choices')), findsOneWidget);
    expect(find.text('Choose your route'), findsOneWidget);
    expect(startButton().onPressed, isNull);
    await tester.tap(find.byKey(const Key('route-choice-r2')));
    await tester.pumpAndSettle();
    expect(startButton().onPressed, isNotNull);
    await close(tester, h);
  });

  testWidgets('start sends the chosen route and the direction', (tester) async {
    final h = await pump(tester, (o) {
      if (o.path == 'trips/start') return jsonBody(201, activeJson());
      return jsonBody(200, o.path == 'routes/assigned' ? {'items': []} : null);
    });
    await tester.runAsync(
      () => h.container
          .read(driverRepositoryProvider)
          .startTrip(TripDirection.fromCampus, routeId: 'r2'),
    );
    final post = h.adapter.to('trips/start').single;
    expect(post.data, {'direction': 'from_campus', 'route_id': 'r2'});
    await close(tester, h);
  });

  testWidgets('no assigned route: contact the admin, start disabled', (
    tester,
  ) async {
    final h = await pump(tester, (o) {
      if (o.path == 'me/driver-profile') return jsonBody(200, profileJson());
      return jsonBody(200, o.path == 'routes/assigned' ? {'items': []} : null);
    });
    expect(
      find.text('No route is assigned to you. Contact the transport admin.'),
      findsOneWidget,
    );
    final button = tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Start Journey'),
        matching: find.byWidgetPredicate((w) => w is FilledButton),
      ),
    );
    expect(button.onPressed, isNull);
    await close(tester, h);
  });

  testWidgets('no bus linked: contact the admin', (tester) async {
    final h = await pump(tester, (o) {
      if (o.path == 'me/driver-profile') {
        return jsonBody(200, profileJson(bus: false));
      }
      return jsonBody(200, o.path == 'routes/assigned' ? {'items': []} : null);
    });
    expect(
      find.text(
        'No bus is linked to your account. Contact the transport admin.',
      ),
      findsOneWidget,
    );
    await close(tester, h);
  });

  testWidgets(
    'a delayed trip shows how many minutes, and the route as driven',
    (tester) async {
      final since = DateTime.now().toUtc().subtract(const Duration(minutes: 7));
      final h = await pump(tester, (o) {
        if (o.path == 'trips/active') {
          return jsonBody(200, {
            ...activeJson(direction: 'from_campus'),
            'status': 'delayed',
            'delay_seconds': 420,
            'delayed_since': since.toIso8601String(),
          });
        }
        if (o.path == 'routes/r1') return jsonBody(200, routeDetail());
        return jsonBody(200, {'items': []});
      });
      expect(find.text('DELAYED · 7 MIN'), findsOneWidget);
      expect(find.text('Delina to Handwara'), findsWidgets);
      await close(tester, h);
    },
  );
}
