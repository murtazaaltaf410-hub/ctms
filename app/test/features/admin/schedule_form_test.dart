import 'dart:convert';

import 'package:ctms/core/models/user.dart';
import 'package:ctms/core/ui/theme.dart';
import 'package:ctms/features/admin/admin_home_screen.dart';
import 'package:ctms/features/admin/admin_models.dart';
import 'package:ctms/features/admin/schedule_form_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers.dart';
import '../support.dart';

const _route = AdminRoute(
  id: 'r1',
  name: 'North Loop',
  status: 'active',
  active: true,
  stopCount: 3,
);

Map<String, dynamic> _routeJson({
  required String id,
  required String name,
  required bool active,
  String status = 'active',
}) => {
  'id': id,
  'name': name,
  'status': status,
  'active': active,
  'stop_count': 2,
  'polyline_error': null,
  'warning': null,
};

void main() {
  test('departure time is zero padded HH:MM', () {
    expect(scheduleTime(const TimeOfDay(hour: 8, minute: 5)), '08:05');
    expect(scheduleTime(const TimeOfDay(hour: 17, minute: 30)), '17:30');
  });

  group('ScheduleFormDialog', () {
    Future<(Harness, List<bool?>)> open(WidgetTester tester) async {
      final h = Harness.create(role: UserRole.admin);
      addTearDown(h.container.dispose);
      final results = <bool?>[];
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async => results.add(
                  await showDialog<bool>(
                    context: context,
                    builder: (_) => const ScheduleFormDialog(routes: [_route]),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return (h, results);
    }

    testWidgets('posts the slot and closes on success', (tester) async {
      final (h, results) = await open(tester);
      h.adapter.handler = (_) => jsonBody(201, {'id': 's1'});
      await tester.tap(find.byKey(const Key('schedule-add')));
      await tester.pumpAndSettle();
      final sent = h.adapter.requests.single;
      expect(sent.path, endsWith('admin/schedules'));
      final body = sent.data is String
          ? jsonDecode(sent.data as String) as Map
          : sent.data as Map;
      expect(body['route_id'], 'r1');
      expect(body['departure_time'], '08:30');
      expect(body['days_of_week'], [1, 2, 3, 4, 5, 6]);
      expect(body['direction'], 'to_campus');
      expect(results, [true]);
      expect(find.byType(ScheduleFormDialog), findsNothing);
    });

    testWidgets('server error stays open and is shown inline', (tester) async {
      final (h, results) = await open(tester);
      h.adapter.handler = (_) => errorBody(400, 'VALIDATION_ERROR');
      await tester.tap(find.byKey(const Key('schedule-add')));
      await tester.pumpAndSettle();
      expect(find.byType(ScheduleFormDialog), findsOneWidget);
      expect(find.byKey(const Key('schedule-error')), findsOneWidget);
      expect(results, isEmpty);
    });

    testWidgets('no days selected shows an error without a request', (
      tester,
    ) async {
      final (h, _) = await open(tester);
      for (var day = 1; day <= 6; day++) {
        await tester.tap(find.byKey(Key('schedule-day-$day')));
      }
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('schedule-add')));
      await tester.pumpAndSettle();
      expect(find.text('Pick at least one day.'), findsOneWidget);
      expect(h.adapter.requests, isEmpty);
    });
  });

  group('admin console', () {
    Future<void> pumpSection(
      WidgetTester tester,
      List<Map<String, dynamic>> routes,
      String section,
    ) async {
      tester.view.physicalSize = const Size(900, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final h = Harness.create(role: UserRole.admin);
      addTearDown(h.container.dispose);
      h.adapter.handler = (o) => o.path.endsWith('admin/routes')
          ? jsonBody(200, {'items': routes, 'next_cursor': null})
          : jsonBody(200, {'items': [], 'next_cursor': null});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const AdminHomeScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(section).first);
      await tester.pumpAndSettle();
    }

    testWidgets('routes show the admin on/off state, not line readiness', (
      tester,
    ) async {
      await pumpSection(tester, [
        _routeJson(id: 'r1', name: 'Off route', active: false),
        _routeJson(id: 'r2', name: 'On route', active: true),
      ], 'Routes');
      expect(find.textContaining('inactive'), findsOneWidget);
      expect(find.text('2 stops  •  active'), findsOneWidget);
    });

    testWidgets('slot button explains when no route is switched on', (
      tester,
    ) async {
      await pumpSection(tester, [
        _routeJson(id: 'r1', name: 'Off route', active: false),
      ], 'Schedule');
      await tester.tap(find.byKey(const Key('schedule-fab')));
      await tester.pumpAndSettle();
      expect(find.textContaining('switch it on'), findsOneWidget);
      expect(find.byType(ScheduleFormDialog), findsNothing);
    });
  });
}
