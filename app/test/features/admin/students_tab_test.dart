import 'package:ctms/core/models/user.dart';
import 'package:ctms/core/ui/theme.dart';
import 'package:ctms/features/admin/bus_form_dialog.dart';
import 'package:ctms/features/admin/admin_models.dart';
import 'package:ctms/features/admin/students_tab.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers.dart';
import '../support.dart';

/// Extra buses a test wants in the summary; cleared after every test.
final extraBuses = <Map<String, dynamic>>[];

Map<String, dynamic> summaryJson() => {
  'totals': {
    'unregistered': 0,
    'pending': 2,
    'approved': 1,
    'rejected': 0,
    'total': 3,
  },
  'buses': [
    {
      'bus_id': 'b1',
      'label': 'Bus 1',
      'route_id': 'r1',
      'capacity': 40,
      'assigned': 18,
      'seats_left': 22,
    },
    {
      'bus_id': 'b2',
      'label': 'Bus 2',
      'route_id': 'r1',
      'capacity': 10,
      'assigned': 10,
      'seats_left': 0,
    },
    {
      'bus_id': 'b9',
      'label': 'Bus 9',
      'route_id': 'r2',
      'capacity': 30,
      'assigned': 0,
      'seats_left': 30,
    },
    ...extraBuses,
  ],
  'routes': [
    {
      'route_id': 'r1',
      'route_name': 'North Loop',
      'pending': 2,
      'approved': 1,
      'rejected': 0,
    },
  ],
};

void main() {
  tearDown(extraBuses.clear);
  late Harness h;
  late List<Map<String, dynamic>> all;
  ResponseBody? Function(RequestOptions)? approveOverride;

  setUp(() {
    approveOverride = null;
    all = [
      adminStudentJson('s1', 'Aisha Khan'),
      adminStudentJson('s2', 'Bilal Ahmad'),
      adminStudentJson(
        's3',
        'Chand Lone',
        status: 'approved',
        busId: 'b1',
        busLabel: 'Bus 1',
      ),
    ];
    h = Harness.create(role: UserRole.admin);
    h.adapter.handler = (o) {
      final override = approveOverride?.call(o);
      if (override != null) return override;
      if (o.method == 'GET' && o.path == 'admin/students/summary') {
        return jsonBody(200, summaryJson());
      }
      if (o.method == 'GET' && o.path == 'admin/students') {
        final status = o.queryParameters['status'];
        final q = (o.queryParameters['q'] as String?)?.toLowerCase();
        final items = [
          for (final s in all)
            if ((status == null || s['status'] == status) &&
                (q == null ||
                    (s['full_name'] as String).toLowerCase().contains(q)))
              s,
        ];
        final cursor = o.queryParameters['cursor'];
        if (status == null && q == null && cursor == null) {
          return jsonBody(200, {
            'items': items.take(2).toList(),
            'next_cursor': 'c2',
          });
        }
        if (cursor == 'c2') {
          return jsonBody(200, {
            'items': items.skip(2).toList(),
            'next_cursor': null,
          });
        }
        return jsonBody(200, {'items': items, 'next_cursor': null});
      }
      final detail = RegExp(r'^admin/students/(\w+)$').firstMatch(o.path);
      if (o.method == 'GET' && detail != null) {
        final row = all.where((s) => s['id'] == detail.group(1)).toList();
        return row.isEmpty
            ? errorBody(404, 'NOT_FOUND')
            : jsonBody(200, {
                'enrollment_no': 'NC-2026-001',
                'has_photo': true,
                'home_address': 'Sopore, Baramulla',
                'deregistration': null,
                ...row.first,
              });
      }
      if (o.method == 'POST' && o.path.endsWith('/approve')) {
        return jsonBody(
          200,
          adminStudentJson(
            's1',
            'Aisha Khan',
            status: 'approved',
            busId: (o.data as Map)['bus_id'] as String? ?? 'b1',
            busLabel: 'Bus 1',
          ),
        );
      }
      if (o.method == 'POST' && o.path.endsWith('/reject')) {
        return jsonBody(
          200,
          adminStudentJson('s1', 'Aisha Khan', status: 'rejected'),
        );
      }
      if (o.method == 'POST' && o.path.endsWith('/reassign')) {
        return jsonBody(
          200,
          adminStudentJson(
            's3',
            'Chand Lone',
            status: 'approved',
            busId: (o.data as Map)['bus_id'] as String,
            busLabel: 'Bus 9',
          ),
        );
      }
      return errorBody(404, 'NOT_FOUND');
    };
    addTearDown(h.container.dispose);
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: StudentsTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  List<RequestOptions> posts(String suffix) => h.adapter.requests
      .where((r) => r.method == 'POST' && r.path.endsWith(suffix))
      .toList();

  testWidgets('summary header: status counts and seats per bus', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('All (3)'), findsOneWidget);
    expect(find.text('Pending (2)'), findsOneWidget);
    expect(find.text('Approved (1)'), findsOneWidget);
    expect(find.text('Rejected (0)'), findsOneWidget);
    expect(
      find.text('Bus 1: 18/40 seats used, route North Loop'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('student-s1')), findsOneWidget);
  });

  testWidgets('status chip filters the list through the query', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('filter-approved')));
    await tester.pumpAndSettle();
    expect(
      h.adapter.to('admin/students').last.queryParameters['status'],
      'approved',
    );
    expect(find.byKey(const Key('student-s3')), findsOneWidget);
    expect(find.byKey(const Key('student-s1')), findsNothing);
  });

  testWidgets('search is debounced and sent as q', (tester) async {
    await pump(tester);
    await tester.enterText(find.byKey(const Key('student-search')), 'bil');
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      h.adapter
          .to('admin/students')
          .any((r) => r.queryParameters['q'] == 'bil'),
      isFalse,
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(h.adapter.to('admin/students').last.queryParameters['q'], 'bil');
    expect(find.byKey(const Key('student-s2')), findsOneWidget);
    expect(find.byKey(const Key('student-s1')), findsNothing);
  });

  testWidgets('Load more appends the next page', (tester) async {
    await pump(tester);
    expect(find.byKey(const Key('student-s3')), findsNothing);
    await tester.tap(find.byKey(const Key('students-load-more')));
    await tester.pumpAndSettle();
    expect(h.adapter.to('admin/students').last.queryParameters['cursor'], 'c2');
    expect(find.byKey(const Key('student-s3')), findsOneWidget);
    expect(find.byKey(const Key('students-load-more')), findsNothing);
  });

  testWidgets('table shows name, email, enrollment, department, route, bus', (
    tester,
  ) async {
    all = [
      {
        ...adminStudentJson(
          's3',
          'Chand Lone',
          status: 'approved',
          busId: 'b1',
          busLabel: 'Bus 1',
        ),
        'enrollment_no': 'NC-77',
        'has_photo': false,
      },
    ];
    await pump(tester);
    for (final text in [
      'Name',
      'Enrollment no.',
      'Chand Lone',
      's3@uok.edu.in',
      'NC-77',
      'Physics',
      'North Loop',
      'Bus 1',
      'Approved',
    ]) {
      expect(find.text(text), findsWidgets, reason: text);
    }
  });

  testWidgets('search also matches the enrollment number (sent as q)', (
    tester,
  ) async {
    await pump(tester);
    await tester.enterText(find.byKey(const Key('student-search')), 'NC-9');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(h.adapter.to('admin/students').last.queryParameters['q'], 'NC-9');
  });

  testWidgets('detail page shows the registration', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('student-s1')));
    await tester.pumpAndSettle();
    expect(find.text('s1@uok.edu.in'), findsOneWidget);
    expect(find.text('NC-2026-001'), findsOneWidget);
    expect(find.text('Sopore, Baramulla'), findsOneWidget);
    expect(find.text('No (seat request)'), findsOneWidget);
    expect(find.byKey(const Key('student-photo')), findsOneWidget);
    expect(find.byKey(const Key('student-approve')), findsOneWidget);
    expect(find.byKey(const Key('student-approve-manual')), findsOneWidget);
    expect(find.byKey(const Key('student-reject')), findsOneWidget);
    expect(find.byKey(const Key('student-reassign')), findsNothing);
  });

  testWidgets('unregistered student is visible with no review actions', (
    tester,
  ) async {
    all = [
      {
        ...adminStudentJson('s1', 'Aisha Khan'),
        'phone': null,
        'department': null,
        'route_id': null,
        'route_name': null,
        'status': null,
        'registration_state': 'unregistered',
        'approval_diagnostic': 'Student has not submitted a registration.',
      },
    ];
    await pump(tester);
    expect(find.text('Unregistered'), findsOneWidget);
    await tester.tap(find.byKey(const Key('student-s1')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('student-registration-diagnostic')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('student-approve')), findsNothing);
    expect(find.byKey(const Key('student-reject')), findsNothing);
  });

  testWidgets('approve offers only buses on the route with free seats', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('student-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('student-approve-manual')));
    await tester.pumpAndSettle();
    // Bus 1 has seats; Bus 2 is full; Bus 9 is on another route.
    expect(find.byKey(const Key('pick-bus-b1')), findsOneWidget);
    expect(find.byKey(const Key('pick-bus-b2')), findsNothing);
    expect(find.byKey(const Key('pick-bus-b9')), findsNothing);
    await tester.tap(find.byKey(const Key('pick-bus-b1')));
    await tester.pumpAndSettle();
    expect(posts('/approve').single.data, {'bus_id': 'b1'});
    expect(posts('/approve').single.path, 'admin/students/s1/approve');
    // Sheet closes on success.
    expect(find.byKey(const Key('student-approve')), findsNothing);
  });

  testWidgets('NO_SEAT message from the server is shown in the sheet', (
    tester,
  ) async {
    approveOverride = (o) => o.path.endsWith('/approve')
        ? jsonBody(409, {
            'error': {
              'code': 'NO_SEAT',
              'message': 'Bus 1 is full (40 of 40 seats)',
            },
          })
        : null;
    await pump(tester);
    await tester.tap(find.byKey(const Key('student-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('student-approve-manual')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-bus-b1')));
    await tester.pumpAndSettle();
    expect(find.text('Bus 1 is full (40 of 40 seats)'), findsOneWidget);
    // The sheet stays open so the admin can pick another bus.
    expect(find.byKey(const Key('student-approve')), findsOneWidget);
  });

  testWidgets('a bus is offered for every route its driver runs', (
    tester,
  ) async {
    // Bus 7's own route is r2, but its driver is also assigned to r1.
    extraBuses.add({
      'bus_id': 'b7',
      'label': 'Bus 7',
      'route_id': 'r2',
      'route_ids': ['r2', 'r1'],
      'capacity': 5,
      'assigned': 0,
      'seats_left': 5,
    });
    await pump(tester);
    await tester.tap(find.byKey(const Key('student-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('student-approve-manual')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pick-bus-b7')), findsOneWidget);
    expect(find.byKey(const Key('pick-bus-b9')), findsNothing);
  });

  testWidgets('approve with no free bus explains instead of calling', (
    tester,
  ) async {
    all = [adminStudentJson('s1', 'Aisha Khan')]
      ..[0]['route_id'] = 'r3'
      ..[0]['route_name'] = 'Far Loop';
    await pump(tester);
    await tester.tap(find.byKey(const Key('student-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('student-approve-manual')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('student-action-error')), findsOneWidget);
    expect(
      find.textContaining('No active bus serves Far Loop'),
      findsOneWidget,
    );
    expect(posts('/approve'), isEmpty);
  });

  testWidgets('approval explains when capacity must be set', (tester) async {
    final summary = <String, dynamic>{...summaryJson()};
    final buses = (summary['buses'] as List)
        .map((bus) => Map<String, dynamic>.from(bus as Map))
        .toList();
    buses[0]['capacity'] = null;
    buses[0]['seats_left'] = null;
    summary['buses'] = buses;
    h.adapter.handler = (o) {
      if (o.method == 'GET' && o.path == 'admin/students/summary') {
        return jsonBody(200, summary);
      }
      if (o.method == 'GET' && o.path == 'admin/students') {
        return jsonBody(200, {
          'items': [all.first],
          'next_cursor': null,
        });
      }
      if (o.method == 'GET' && o.path == 'admin/students/s1') {
        return jsonBody(200, {
          ...all.first,
          'enrollment_no': 'NC-1',
          'has_photo': true,
          'home_address': 'Sopore',
        });
      }
      return errorBody(404, 'NOT_FOUND');
    };
    await pump(tester);
    await tester.tap(find.byKey(const Key('student-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('student-approve-manual')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Set capacity for Bus 1'), findsOneWidget);
    expect(posts('/approve'), isEmpty);
  });

  testWidgets('Approve auto-assigns: no bus in the request', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('student-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('student-approve')));
    await tester.pumpAndSettle();
    expect(posts('/approve').single.path, 'admin/students/s1/approve');
    expect(posts('/approve').single.data, <String, dynamic>{});
    expect(find.byKey(const Key('student-approve')), findsNothing);
  });

  testWidgets('missing photo and fields warn and block approval', (
    tester,
  ) async {
    final base = h.adapter.handler;
    h.adapter.handler = (o) =>
        o.method == 'GET' && o.path == 'admin/students/s1'
        ? jsonBody(200, {
            ...all.first,
            'enrollment_no': null,
            'has_photo': false,
            'home_address': null,
            'deregistration': null,
          })
        : base(o);
    await pump(tester);
    await tester.tap(find.byKey(const Key('student-s1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('student-no-photo')), findsOneWidget);
    expect(
      find.textContaining('Missing: enrollment number, home address, photo'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('student-approve')))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(
            find.byKey(const Key('student-approve-manual')),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('detail shows the deregistration state', (tester) async {
    final base = h.adapter.handler;
    h.adapter.handler = (o) =>
        o.method == 'GET' && o.path == 'admin/students/s1'
        ? jsonBody(200, {
            ...all.first,
            'enrollment_no': 'NC-1',
            'has_photo': true,
            'home_address': 'Sopore',
            'deregistration': {
              'id': 'd1',
              'status': 'pending',
              'reason': 'Moving away',
              'admin_note': null,
              'created_at': '2026-11-05T08:00:00Z',
              'reviewed_at': null,
            },
          })
        : base(o);
    await pump(tester);
    await tester.tap(find.byKey(const Key('student-s1')));
    await tester.pumpAndSettle();
    expect(find.text('Deregistration requested'), findsOneWidget);
    expect(find.text('Moving away'), findsOneWidget);
  });

  testWidgets('no overflow at 360 px wide with 1.5x text', (tester) async {
    tester.view.physicalSize = const Size(360, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(
          theme: AppTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: const Scaffold(body: StudentsTab()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Aisha Khan'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('student-approve')), findsOneWidget);
  });

  testWidgets('reject needs a note', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('student-s1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('student-reject')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('reject-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('Write a short reason for the student'), findsOneWidget);
    expect(posts('/reject'), isEmpty);

    await tester.enterText(find.byKey(const Key('reject-note')), 'Wrong route');
    await tester.tap(find.byKey(const Key('reject-confirm')));
    await tester.pumpAndSettle();
    expect(posts('/reject').single.data, {'note': 'Wrong route'});
  });

  testWidgets('reassign lists other buses on the route only', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('filter-approved')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('student-s3')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('student-approve')), findsNothing);
    await tester.tap(find.byKey(const Key('student-reassign')));
    await tester.pumpAndSettle();
    // Currently on b1: no other bus on r1 has a free seat.
    expect(find.byKey(const Key('pick-bus-b1')), findsNothing);
    expect(find.byKey(const Key('student-action-error')), findsOneWidget);
    expect(posts('/reassign'), isEmpty);
  });

  testWidgets('reassign moves the student to the chosen bus', (tester) async {
    all[2]['route_id'] = 'r2';
    all[2]['route_name'] = 'South Loop';
    await pump(tester);
    await tester.tap(find.byKey(const Key('filter-approved')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('student-s3')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('student-reassign')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-bus-b9')));
    await tester.pumpAndSettle();
    expect(posts('/reassign').single.data, {'bus_id': 'b9'});
  });

  testWidgets('empty list shows a message', (tester) async {
    all = [];
    await pump(tester);
    expect(find.text('No student accounts yet'), findsOneWidget);
  });

  group('bus form', () {
    Future<BusFormResult?> open(WidgetTester tester) async {
      BusFormResult? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => result = await showDialog<BusFormResult>(
                context: context,
                builder: (_) => const BusFormDialog(),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('capacity is optional and validated', (tester) async {
      await open(tester);
      await tester.enterText(find.byKey(const Key('bus-label')), 'Bus 7');
      await tester.enterText(find.byKey(const Key('bus-plate')), 'JK01 1234');
      await tester.enterText(find.byKey(const Key('bus-capacity')), '900');
      await tester.tap(find.byKey(const Key('bus-save')));
      await tester.pumpAndSettle();
      expect(find.text('Enter a number from 0 to 500'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('bus-capacity')), '45');
      await tester.tap(find.byKey(const Key('bus-save')));
      await tester.pumpAndSettle();
      expect(find.byType(BusFormDialog), findsNothing);
    });

    testWidgets('returns the selected student route', (tester) async {
      tester.view.physicalSize = const Size(800, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      BusFormResult? result;
      final route = AdminRoute(
        id: 'r1',
        name: 'North Campus Loop',
        status: 'active',
        active: true,
        stopCount: 3,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => result = await showDialog<BusFormResult>(
                context: context,
                builder: (_) => BusFormDialog(routes: [route]),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('bus-label')), 'Bus 7');
      await tester.enterText(find.byKey(const Key('bus-plate')), 'JK01 1234');
      await tester.tap(find.byKey(const Key('bus-route')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('North Campus Loop'));
      await tester.pumpAndSettle();
      tester
          .widget<FilledButton>(find.byKey(const Key('bus-save')))
          .onPressed!();
      await tester.pumpAndSettle();
      expect(result?.routeId, 'r1');
      expect(result?.toPatch()['default_route_id'], 'r1');
    });

    testWidgets('picks a driver; the patch body leaves it out', (tester) async {
      tester.view.physicalSize = const Size(800, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      BusFormResult? result;
      const bus = AdminBus(
        id: 'b1',
        label: 'Bus 7',
        plate: 'JK01 1234',
        active: true,
        hasActiveTrip: false,
      );
      const drivers = [
        AdminDriver(id: 'd1', name: 'Ravi', active: true),
        AdminDriver(
          id: 'd2',
          name: 'Imran',
          active: true,
          busId: 'b9',
          busLabel: 'Bus 9',
        ),
        AdminDriver(id: 'd3', name: 'Off duty', active: false),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => result = await showDialog<BusFormResult>(
                context: context,
                builder: (_) => const BusFormDialog(bus: bus, drivers: drivers),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('bus-driver')));
      await tester.pumpAndSettle();
      expect(find.text('Off duty'), findsNothing);
      await tester.tap(find.text('Imran (moves from Bus 9)').last);
      await tester.pumpAndSettle();
      tester
          .widget<FilledButton>(find.byKey(const Key('bus-save')))
          .onPressed!();
      await tester.pumpAndSettle();
      expect(result?.driverId, 'd2');
      expect(result?.toPatch().containsKey('driver_id'), isFalse);
    });
  });
}
