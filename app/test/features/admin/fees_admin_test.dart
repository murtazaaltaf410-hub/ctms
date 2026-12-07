import 'package:ctms/core/models/user.dart';
import 'package:ctms/core/ui/theme.dart';
import 'package:ctms/core/util/money.dart';
import 'package:ctms/features/admin/admin_models.dart';
import 'package:ctms/features/admin/fee_admin_widgets.dart';
import 'package:ctms/features/admin/fee_settings_screen.dart';
import 'package:ctms/features/admin/fees_screen.dart';
import 'package:ctms/features/admin/student_detail_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers.dart';
import '../support.dart';

Map<String, dynamic> dueJson(
  String id, {
  String status = 'due',
  String? paidVia,
  bool overdue = false,
  String period = '2026-12-01',
  String student = 'Aisha Khan',
}) => {
  'id': id,
  'student_id': 's1',
  'student_name': student,
  'enrollment_no': 'NC-1',
  'route_id': 'r1',
  'route_name': 'North Loop',
  'bus_label': 'Bus 1',
  'period': period,
  'amount_paise': 120000,
  'status': status,
  'paid_via': paidVia,
  'overdue': overdue,
  'cash_receipt_no': paidVia == 'cash' ? 'R-7' : null,
  'note': null,
  'recorded_by': null,
  'order_id': null,
  'settled_at': status == 'due' ? null : '2026-12-02T08:00:00Z',
  'created_at': '2026-12-01T00:00:00Z',
};

Map<String, dynamic> totalsJson(String? routeId, String? name) => {
  'route_id': routeId,
  'route_name': name,
  'expected_paise': 360000,
  'collected_online_paise': 120000,
  'collected_cash_paise': 100000,
  'waived_paise': 20000,
  'outstanding_paise': 120000,
  'overdue_count': 2,
};

Map<String, dynamic> settingsJson({bool enabled = false, String? start}) => {
  'alert_radius_m': 500,
  'campus_radius_m': 150,
  'last_stop_radius_m': 100,
  'payments_enabled': enabled,
  'fee_due_day': 1,
  'fee_grace_days': 10,
  'fee_max_months_ahead': 1,
  'fee_reminder_lead_days': 3,
  'fee_start_period': start,
};

Map<String, dynamic> paymentJson() => {
  'id': 'o1',
  'student_id': 's1',
  'student_name': 'Aisha Khan',
  'enrollment_no': 'NC-1',
  'amount_paise': 120000,
  'currency': 'INR',
  'status': 'paid',
  'provider_order_id': 'order_1',
  'provider_payment_id': 'pay_1',
  'needs_refund': true,
  'periods': ['2026-12-01'],
  'created_at': '2026-12-02T08:00:00Z',
  'paid_at': '2026-12-02T08:01:00Z',
};

void main() {
  group('rupees ↔ paise', () {
    test('integer conversion without doubles', () {
      expect(rupeesToPaise('1200'), 120000);
      expect(rupeesToPaise(' 99.5 '), 9950);
      expect(rupeesToPaise('0.29'), 29);
      expect(rupeesToPaise(''), isNull);
      expect(rupeesToPaise('12.345'), isNull);
      expect(rupeesToPaise('abc'), isNull);
      expect(paiseToRupeesText(120000), '1200');
      expect(paiseToRupeesText(9950), '99.50');
      expect(paiseToRupeesText(null), '');
    });

    test('empty is no fee; below ₹1 is refused', () {
      expect(validateRouteFee(''), isNull);
      expect(validateRouteFee('1'), isNull);
      expect(validateRouteFee('0.5'), isNotNull);
      expect(validateRouteFee('ten'), isNotNull);
    });

    test('settings changes send a cleared start month as null', () {
      final before = FeeSettings(startPeriod: DateTime(2026, 12));
      expect(feeSettingsChanges(before, const FeeSettings()), {
        'fee_start_period': null,
      });
      expect(
        feeSettingsChanges(
          const FeeSettings(),
          FeeSettings(paymentsEnabled: true, startPeriod: DateTime(2027, 1)),
        ),
        {'payments_enabled': true, 'fee_start_period': '2027-01-01'},
      );
    });
  });

  Future<T?> openDialog<T>(WidgetTester tester, Widget dialog) async {
    T? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showDialog<T>(
              context: context,
              builder: (_) => dialog,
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

  testWidgets('route fee dialog converts rupees to paise; empty is no fee', (
    tester,
  ) async {
    ({int? fee})? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => picked = await showDialog<({int? fee})>(
              context: context,
              builder: (_) => const RouteFeeDialog(currentPaise: 50000),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('500'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('route-fee')), '0.5');
    await tester.tap(find.byKey(const Key('route-fee-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('At least ₹1'), findsOneWidget);
    expect(picked, isNull);

    await tester.enterText(find.byKey(const Key('route-fee')), '1250.50');
    await tester.tap(find.byKey(const Key('route-fee-save')));
    await tester.pumpAndSettle();
    expect(picked, (fee: 125050));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('route-fee')), '');
    await tester.tap(find.byKey(const Key('route-fee-save')));
    await tester.pumpAndSettle();
    expect(picked, (fee: null));
  });

  testWidgets('cash dialog needs a receipt number', (tester) async {
    await openDialog<CashEntry>(tester, const CashDialog(title: 'Cash'));
    await tester.tap(find.byKey(const Key('cash-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('Enter the receipt number'), findsOneWidget);
    expect(find.byType(CashDialog), findsOneWidget);

    await tester.enterText(find.byKey(const Key('cash-receipt')), ' R-9 ');
    await tester.tap(find.byKey(const Key('cash-confirm')));
    await tester.pumpAndSettle();
    expect(find.byType(CashDialog), findsNothing);
  });

  group('student detail', () {
    late Harness h;
    var feesOff = false;

    setUp(() {
      feesOff = false;
      h = Harness.create(role: UserRole.admin);
      h.adapter.handler = (o) {
        if (o.method == 'GET' && o.path == 'admin/students/s1') {
          return jsonBody(200, {
            ...adminStudentJson('s1', 'Aisha Khan', status: 'approved'),
            'has_photo': false,
          });
        }
        if (o.method == 'GET' && o.path == 'admin/students/s1/fees') {
          if (feesOff) return errorBody(404, 'NOT_FOUND');
          return jsonBody(200, {
            'student_id': 's1',
            'fee_status': 'overdue',
            'currency': 'INR',
            'monthly_fee_paise': 120000,
            'unpaid_since': '2026-12-01',
            'overdue_since': '2026-12-11',
            'months_unpaid': 1,
            'outstanding_paise': 120000,
            'dues': [
              dueJson('d1', overdue: true),
              dueJson(
                'd2',
                status: 'paid',
                paidVia: 'razorpay',
                period: '2026-11-01',
              ),
              dueJson(
                'd3',
                status: 'paid',
                paidVia: 'cash',
                period: '2026-10-01',
              ),
            ],
          });
        }
        if (o.method == 'GET' && o.path == 'admin/card-scans') {
          return jsonBody(200, {
            'items': [
              {
                'id': 'c1',
                'scanned_at': '2026-12-05T03:00:00Z',
                'result': 'valid',
                'fee_status': 'overdue',
                'student_id': 's1',
                'student_name': 'Aisha Khan',
                'enrollment_no': 'NC-1',
                'bus_id': 'b1',
                'bus_label': 'Bus 1',
                'scanned_by': 'u9',
                'scanner_name': 'Imran',
              },
            ],
            'next_cursor': null,
          });
        }
        if (o.method == 'POST' && o.path.startsWith('admin/fees/')) {
          return jsonBody(200, dueJson('d1', status: 'paid', paidVia: 'cash'));
        }
        return errorBody(404, 'NOT_FOUND');
      };
      addTearDown(h.container.dispose);
    });

    Future<void> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: StudentDetailScreen(
              student: AdminStudent.fromJson({
                ...adminStudentJson('s1', 'Aisha Khan', status: 'approved'),
                'has_photo': false,
              }),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    List<RequestOptions> posts(String path) => h.adapter.requests
        .where((r) => r.method == 'POST' && r.path == path)
        .toList();

    testWidgets('lists dues; reopen is hidden for an online payment', (
      tester,
    ) async {
      await pump(tester);
      expect(find.byKey(const Key('student-fees')), findsOneWidget);
      expect(find.byKey(const Key('fee-chip-overdue')), findsOneWidget);
      expect(find.text('Overdue'), findsOneWidget);
      expect(find.text('Paid online'), findsOneWidget);
      expect(find.byKey(const Key('due-actions-d2')), findsNothing);

      await tester.tap(find.byKey(const Key('due-actions-d1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('due-cash')), findsOneWidget);
      expect(find.byKey(const Key('due-waive')), findsOneWidget);
      expect(find.byKey(const Key('due-reopen')), findsNothing);
      await tester.tapAt(Offset.zero);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('due-actions-d3')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('due-reopen')), findsOneWidget);
      expect(find.byKey(const Key('due-cash')), findsNothing);
    });

    testWidgets('record cash posts the receipt number', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('due-actions-d1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('due-cash')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('cash-receipt')), 'R-7');
      await tester.enterText(
        find.byKey(const Key('cash-note')),
        'Paid at desk',
      );
      await tester.tap(find.byKey(const Key('cash-confirm')));
      await tester.pumpAndSettle();
      expect(posts('admin/fees/d1/cash').single.data, {
        'receipt_no': 'R-7',
        'note': 'Paid at desk',
      });
    });

    testWidgets('waive needs a note', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('due-actions-d1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('due-waive')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reject-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('A note is required'), findsOneWidget);
      expect(posts('admin/fees/d1/waive'), isEmpty);

      await tester.enterText(find.byKey(const Key('reject-note')), 'Hardship');
      await tester.tap(find.byKey(const Key('reject-confirm')));
      await tester.pumpAndSettle();
      expect(posts('admin/fees/d1/waive').single.data, {'note': 'Hardship'});
    });

    testWidgets('card scans show for the student', (tester) async {
      await pump(tester);
      expect(find.byKey(const Key('student-scans')), findsOneWidget);
      expect(find.byKey(const Key('scan-c1')), findsOneWidget);
      final scans = h.adapter.to('admin/card-scans').single;
      expect(scans.queryParameters['student_id'], 's1');
    });

    testWidgets('payments off (404) hides the fees section', (tester) async {
      feesOff = true;
      await pump(tester);
      expect(find.byKey(const Key('student-fees')), findsNothing);
      expect(find.text('Fees could not be loaded.'), findsNothing);
      expect(find.byKey(const Key('student-scans')), findsOneWidget);
    });
  });

  group('fees screen', () {
    late Harness h;
    var off = false;
    var missingFee = false;
    String? startPeriod = '2026-10-01';

    setUp(() {
      off = false;
      missingFee = false;
      startPeriod = '2026-10-01';
      h = Harness.create(role: UserRole.admin);
      h.adapter.handler = (o) {
        if (o.path == 'admin/fees/summary') {
          if (off) return errorBody(404, 'NOT_FOUND');
          return jsonBody(200, {
            'period': o.queryParameters['period'],
            'currency': 'INR',
            'routes': [totalsJson('r1', 'North Loop')],
            'totals': totalsJson(null, null),
            'needs_refund_count': 1,
            'start_period': startPeriod,
            'routes_without_fee': [
              if (missingFee)
                {
                  'route_id': 'r9',
                  'route_name': 'Sopore Line',
                  'student_count': 4,
                },
            ],
          });
        }
        if (o.path == 'admin/fees') {
          return jsonBody(200, {
            'items': [
              dueJson('d1', overdue: true),
              dueJson('d4', student: 'Bilal Ahmad'),
            ],
            'next_cursor': o.queryParameters['cursor'] == null ? 'c2' : null,
          });
        }
        if (o.path == 'admin/payments') {
          return jsonBody(200, {
            'items': [paymentJson()],
            'next_cursor': null,
          });
        }
        if (o.path == 'admin/routes') {
          return jsonBody(200, {'items': [], 'next_cursor': null});
        }
        if (o.method == 'POST' && o.path == 'admin/payments/o1/refund-done') {
          return jsonBody(200, {...paymentJson(), 'needs_refund': false});
        }
        return errorBody(404, 'NOT_FOUND');
      };
      addTearDown(h.container.dispose);
    });

    Future<void> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(900, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const AdminFeesScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('renders per-route totals, refunds and the dues list', (
      tester,
    ) async {
      await pump(tester);
      expect(find.byKey(const Key('fee-summary-totals')), findsOneWidget);
      expect(find.byKey(const Key('fee-route-r1')), findsOneWidget);
      expect(find.text(formatPaise(360000)), findsNWidgets(2));
      expect(find.text('2 overdue'), findsNWidgets(2));
      expect(find.byKey(const Key('fee-refunds')), findsOneWidget);
      expect(find.text('Bilal Ahmad (NC-1)'), findsOneWidget);
      final summary = h.adapter.to('admin/fees/summary').first;
      expect(summary.queryParameters['period'], endsWith('-01'));
      // The list opens on who still has to pay.
      expect(h.adapter.to('admin/fees').first.queryParameters['status'], 'due');
      expect(find.byKey(const Key('fees-setup-warning')), findsNothing);

      await tester.tap(find.byKey(const Key('dues-status-all')));
      await tester.pumpAndSettle();
      expect(
        h.adapter.to('admin/fees').last.queryParameters.containsKey('status'),
        isFalse,
      );
      await tester.tap(find.byKey(const Key('dues-status-due')));
      await tester.pumpAndSettle();
      expect(h.adapter.to('admin/fees').last.queryParameters['status'], 'due');

      await tester.tap(find.byKey(const Key('dues-more')));
      await tester.pumpAndSettle();
      expect(h.adapter.to('admin/fees').last.queryParameters['cursor'], 'c2');

      await tester.tap(find.byKey(const Key('refund-done-o1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('refund-confirm')));
      await tester.pumpAndSettle();
      expect(
        h.adapter.requests.where(
          (r) => r.path == 'admin/payments/o1/refund-done',
        ),
        hasLength(1),
      );
    });

    testWidgets('routes without a fee and an unset start month are flagged', (
      tester,
    ) async {
      missingFee = true;
      startPeriod = null;
      await pump(tester);
      expect(find.byKey(const Key('fees-setup-warning')), findsOneWidget);
      expect(find.textContaining('Sopore Line (4 students)'), findsOneWidget);
      expect(find.textContaining('No billing start month'), findsOneWidget);
    });

    testWidgets('payments off shows a notice, not an error', (tester) async {
      off = true;
      await pump(tester);
      expect(find.byKey(const Key('fees-off')), findsOneWidget);
      expect(find.byKey(const Key('fee-summary-totals')), findsNothing);
    });
  });

  group('fee settings', () {
    late Harness h;

    setUp(() {
      h = Harness.create(role: UserRole.admin);
      h.adapter.handler = (o) {
        if (o.path == 'admin/settings') {
          return jsonBody(200, settingsJson());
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
            home: const FeeSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('first fee month is sent as the 1st; switching on confirms', (
      tester,
    ) async {
      await pump(tester);
      final month = monthOf(DateTime.now());
      await tester.tap(find.byKey(const Key('fee-start-period')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(monthLabel(month)).last);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('fee-payments-enabled')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Dues start from ${monthLabel(month)}'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('payments-confirm')));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('fee-grace-days')), '99');
      await tester.pump();
      expect(find.text('Between 0 and 60'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('fee-grace-days')), '7');

      await tester.tap(find.byKey(const Key('fee-settings-save')));
      await tester.pumpAndSettle();
      final put = h.adapter.requests.singleWhere((r) => r.method == 'PUT');
      expect(put.data, {
        'payments_enabled': true,
        'fee_grace_days': 7,
        'fee_start_period': dateWireOf(month),
      });
    });

    testWidgets('cancelling the confirm leaves payments off', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('fee-payments-enabled')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      final tile = tester.widget<SwitchListTile>(
        find.byKey(const Key('fee-payments-enabled')),
      );
      expect(tile.value, isFalse);
    });
  });
}

String dateWireOf(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-01';
