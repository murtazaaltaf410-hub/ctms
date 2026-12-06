import 'dart:convert';

import 'package:ctms/core/models/models.dart';
import 'package:ctms/core/ui/theme.dart';
import 'package:ctms/features/driver/card_scan_screen.dart';
import 'package:ctms/features/driver/card_scanner.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers.dart';
import '../support.dart';

Map<String, dynamic> scanJson({
  String result = 'valid',
  String? fee = 'paid',
  bool? busMatch = true,
  String? registration,
  int? months,
  int? outstanding,
  String? overdueSince,
}) => {
  'result': result,
  'student_id': 's1',
  'name': 'Zoya Mir',
  'enrollment_no': 'UOK-123',
  'department': 'Botany',
  'route_name': 'North Loop',
  'bus_label': 'Bus 2',
  'has_photo': true,
  'registration_status': registration,
  'valid_until': '2027-06-30',
  'bus_match': busMatch,
  'fee_status': fee,
  'unpaid_since': months == null ? null : '2026-11-01',
  'overdue_since': overdueSince,
  'months_unpaid': months,
  'outstanding_paise': outstanding,
};

/// Stands in for the camera: a button that "reads" a QR code.
Widget fakeSource(ValueChanged<String> onCode) => Center(
  child: TextButton(
    key: const Key('fake-scan'),
    onPressed: () => onCode('signed.token'),
    child: const Text('Read code'),
  ),
);

void main() {
  test('CardScan parses a fake card with no details', () {
    final scan = CardScan.fromJson({'result': 'fake', 'has_photo': false});
    expect(scan.result, ScanResult.fake);
    expect(scan.name, isNull);
    expect(scan.feeStatus, isNull);
    expect(ScanResult.parse('not_registered'), ScanResult.notRegistered);
  });

  Future<Harness> pump(WidgetTester tester, FakeHandler handler) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final h = Harness.create(
      role: UserRole.driver,
      overrides: [scanCodeSourceProvider.overrideWithValue(fakeSource)],
    );
    addTearDown(h.container.dispose);
    h.adapter.handler = (o) {
      if (o.path.endsWith('/photo')) return errorBody(404, 'NOT_FOUND');
      return handler(o);
    };
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const CardScanScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return h;
  }

  Future<void> scan(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('fake-scan')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('VALID shows the student and posts the token', (tester) async {
    final h = await pump(tester, (o) => jsonBody(200, scanJson()));
    await scan(tester);

    final request = h.adapter.to('staff/bus-card/scan').single;
    expect(request.method, 'POST');
    final body = request.data is String
        ? jsonDecode(request.data as String)
        : request.data;
    expect(body, {'token': 'signed.token'});
    expect(find.byKey(const Key('scan-verdict-valid')), findsOneWidget);
    expect(find.text('VALID'), findsOneWidget);
    expect(find.text('Zoya Mir'), findsOneWidget);
    expect(find.text('UOK-123'), findsOneWidget);
    expect(find.text('North Loop'), findsOneWidget);
    expect(find.byKey(const Key('scan-photo')), findsOneWidget);
    expect(find.byKey(const Key('scan-wrong-bus')), findsNothing);
    expect(find.byKey(const Key('fee-chip-paid')), findsOneWidget);
  });

  testWidgets('FEE DUE shows months and amount', (tester) async {
    await pump(
      tester,
      (o) => jsonBody(200, scanJson(fee: 'due', months: 1, outstanding: 50000)),
    );
    await scan(tester);
    expect(find.byKey(const Key('scan-verdict-due')), findsOneWidget);
    expect(find.text('FEE DUE'), findsOneWidget);
    expect(find.text('1 month · ₹500'), findsOneWidget);
  });

  testWidgets('FEE OVERDUE shows since, months and amount', (tester) async {
    await pump(
      tester,
      (o) => jsonBody(
        200,
        scanJson(
          fee: 'overdue',
          months: 2,
          outstanding: 100000,
          overdueSince: '2026-11-11',
        ),
      ),
    );
    await scan(tester);
    expect(find.byKey(const Key('scan-verdict-overdue')), findsOneWidget);
    expect(find.text('FEE OVERDUE'), findsOneWidget);
    expect(find.text('Since 11 Nov 2026 · 2 months · ₹1,000'), findsOneWidget);
  });

  testWidgets('FAKE CARD shows no student details', (tester) async {
    await pump(
      tester,
      (o) => jsonBody(200, {'result': 'fake', 'has_photo': false}),
    );
    await scan(tester);
    expect(find.byKey(const Key('scan-verdict-fake')), findsOneWidget);
    expect(find.text('FAKE CARD'), findsOneWidget);
    expect(find.byKey(const Key('scan-name')), findsNothing);
    expect(find.byKey(const Key('scan-photo')), findsNothing);
  });

  testWidgets('NOT REGISTERED shows the registration status', (tester) async {
    await pump(
      tester,
      (o) => jsonBody(
        200,
        scanJson(
          result: 'not_registered',
          registration: 'deregistered',
          fee: null,
          busMatch: false,
        ),
      ),
    );
    await scan(tester);
    expect(find.byKey(const Key('scan-verdict-not_registered')), findsOneWidget);
    expect(find.text('NOT REGISTERED'), findsOneWidget);
    expect(find.text('Registration Deregistered'), findsOneWidget);
  });

  testWidgets('EXPIRED keeps the fee chip', (tester) async {
    await pump(
      tester,
      (o) => jsonBody(200, scanJson(result: 'expired', fee: 'overdue')),
    );
    await scan(tester);
    expect(find.byKey(const Key('scan-verdict-expired')), findsOneWidget);
    expect(find.text('Card was valid until 30 Jun 2027'), findsOneWidget);
    expect(find.byKey(const Key('fee-chip-overdue')), findsOneWidget);
  });

  testWidgets('wrong bus warns, and Scan next goes back to the camera', (
    tester,
  ) async {
    final h = await pump(
      tester,
      (o) => jsonBody(200, scanJson(busMatch: false)),
    );
    await scan(tester);
    expect(find.byKey(const Key('scan-wrong-bus')), findsOneWidget);
    expect(find.text('Wrong bus: this student rides Bus 2.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('scan-next')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fake-scan')), findsOneWidget);
    await scan(tester);
    expect(h.adapter.to('staff/bus-card/scan'), hasLength(2));
  });

  testWidgets('no bus assigned to the scanner: no wrong-bus warning', (
    tester,
  ) async {
    await pump(tester, (o) => jsonBody(200, scanJson(busMatch: null)));
    await scan(tester);
    expect(find.byKey(const Key('scan-wrong-bus')), findsNothing);
  });

  testWidgets('offline says it cannot verify', (tester) async {
    await pump(
      tester,
      (o) => throw DioException.connectionError(
        requestOptions: o,
        reason: 'offline',
      ),
    );
    await scan(tester);
    expect(find.byKey(const Key('scan-offline')), findsOneWidget);
    expect(find.text('No connection, cannot verify'), findsOneWidget);

    await tester.tap(find.byKey(const Key('scan-next')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fake-scan')), findsOneWidget);
  });

  testWidgets('camera permission denied offers Settings', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: ScannerErrorView(
            permissionDenied: true,
            openSettings: () async {
              opened++;
              return true;
            },
          ),
        ),
      ),
    );
    expect(find.textContaining('Camera permission is needed'), findsOneWidget);
    await tester.tap(find.byKey(const Key('scanner-open-settings')));
    expect(opened, 1);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: const Scaffold(body: ScannerErrorView(permissionDenied: false)),
      ),
    );
    expect(find.byKey(const Key('scanner-open-settings')), findsNothing);
  });
}
