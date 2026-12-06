import 'dart:convert';

import 'package:ctms/core/models/models.dart';
import 'package:ctms/core/ui/theme.dart';
import 'package:ctms/core/util/money.dart';
import 'package:ctms/features/student/fees/fee_widgets.dart';
import 'package:ctms/features/student/fees/fees_screen.dart';
import 'package:ctms/features/student/fees/payment_launcher.dart';
import 'package:ctms/features/student/profile/bus_card_view.dart';
import 'package:ctms/features/student/profile/profile_tab.dart';
import 'package:ctms/features/student/registration_providers.dart';
import 'package:ctms/features/student/student_providers.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers.dart';
import '../support.dart';

Map<String, dynamic> dueJson(
  String id,
  String period, {
  String status = 'due',
  String? via,
  bool overdue = false,
}) => {
  'id': id,
  'period': period,
  'amount_paise': 50000,
  'status': status,
  'paid_via': via,
  'settled_at': status == 'paid' ? '2026-10-03T05:00:00Z' : null,
  'overdue': overdue,
};

/// Nov overdue, Dec unpaid (current), Oct paid online; Jan can be paid ahead.
Map<String, dynamic> overdueFees() => {
  'fee_status': 'overdue',
  'currency': 'INR',
  'monthly_fee_paise': 50000,
  'due_day': 1,
  'grace_days': 10,
  'dues': [
    dueJson('d3', '2026-12-01'),
    dueJson('d2', '2026-11-01', overdue: true),
    dueJson('d1', '2026-10-01', status: 'paid', via: 'razorpay'),
  ],
  'payable_periods': [
    {'period': '2026-11-01', 'amount_paise': 50000, 'required': true},
    {'period': '2026-12-01', 'amount_paise': 50000, 'required': false},
    {'period': '2027-01-01', 'amount_paise': 50000, 'required': false},
  ],
};

Map<String, dynamic> paidFees() => {
  ...overdueFees(),
  'fee_status': 'paid',
  'dues': [
    dueJson('d3', '2026-12-01', status: 'paid', via: 'razorpay'),
    dueJson('d2', '2026-11-01', status: 'paid', via: 'razorpay'),
    dueJson('d1', '2026-10-01', status: 'paid', via: 'cash'),
  ],
  'payable_periods': [
    {'period': '2027-01-01', 'amount_paise': 50000, 'required': false},
  ],
};

Map<String, dynamic> orderJson() => {
  'order_id': 'o1',
  'provider': 'razorpay',
  'key_id': 'rzp_test_key',
  'provider_order_id': 'order_ABC',
  'amount_paise': 100000,
  'currency': 'INR',
  'name': 'University of Kashmir Transport',
  'description': 'Transport fee: Nov 2026, Dec 2026',
  'prefill': {'email': 'a@uok.edu.in', 'contact': null},
};

Map<String, dynamic> busCardJson({String fee = 'no_fee', String? since}) => {
  'card_no': 'UOK-0001',
  'name': 'Aisha Khan',
  'enrollment_no': 'NC-2026-001',
  'department': 'Physics',
  'route_name': 'North Loop',
  'bus_label': 'Bus 2',
  'plate': 'JK01 1234',
  'has_photo': false,
  'issued_at': '2026-11-01T08:00:00Z',
  'valid_until': '2027-06-30',
  'signature': 'abcdefghijklmnopqrstuvwxyz',
  'qr_payload': 'payload',
  'fee_status': fee,
  'fee_overdue_since': since,
};

class FakeLauncher implements PaymentLauncher {
  FakeLauncher(this.result);

  PaymentResult result;
  final orders = <FeeOrder>[];

  @override
  Future<PaymentResult> pay(FeeOrder order) async {
    orders.add(order);
    return result;
  }
}

final approved = StudentRegistration.fromJson(
  registrationJson(status: 'approved', busLabel: 'Bus 2'),
);

Map<String, dynamic> bodyOf(RequestOptions o) => switch (o.data) {
  final String s => jsonDecode(s) as Map<String, dynamic>,
  final Map<String, dynamic> m => m,
  _ => const {},
};

/// Pumps until the fake API round trips are done (nothing may be animating
/// to keep `pumpAndSettle` going).
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
  await tester.pumpAndSettle();
}

void main() {
  group('money and models', () {
    test('formatPaise formats integer paise as rupees', () {
      expect(formatPaise(123400), '₹1,234');
      expect(formatPaise(123450), '₹1,234.50');
      expect(formatPaise(50000), '₹500');
      expect(formatPaise(0), '₹0');
      expect(formatPaise(12345600), '₹1,23,456');
    });

    test('FeesOverview parses and derives what is owed', () {
      final fees = FeesOverview.fromJson(overdueFees());
      expect(fees.feeStatus, FeeStatus.overdue);
      expect(fees.unpaid, hasLength(2));
      expect(fees.outstandingPaise, 100000);
      expect(fees.unpaidSince, DateTime(2026, 11));
      expect(fees.payablePeriods.first.required, isTrue);
      expect(fees.anyUnpaid([DateTime(2026, 11)]), isTrue);
      expect(fees.anyUnpaid([DateTime(2027, 1)]), isFalse);
      expect(dateWire(fees.payablePeriods.last.period), '2027-01-01');
      expect(monthLabel(DateTime(2026, 12)), 'Dec 2026');
    });

    test('BusCard and FeeOrder read the fee fields', () {
      final card = BusCard.fromJson(
        busCardJson(fee: 'overdue', since: '2026-11-11'),
      );
      expect(card.feeStatus, FeeStatus.overdue);
      expect(card.feeOverdueSince, DateTime(2026, 11, 11));
      final legacy = BusCard.fromJson(busCardJson()..remove('fee_status'));
      expect(legacy.feeStatus, FeeStatus.noFee);
      final order = FeeOrder.fromJson(orderJson());
      expect(order.keyId, 'rzp_test_key');
      expect(order.providerOrderId, 'order_ABC');
      expect(order.prefillContact, isNull);
    });
  });

  group('fees screen', () {
    late FakeLauncher launcher;

    Future<Harness> pump(WidgetTester tester, FakeHandler handler) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final h = Harness.create(
        overrides: [paymentLauncherProvider.overrideWithValue(launcher)],
      );
      addTearDown(h.container.dispose);
      h.adapter.handler = handler;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const FeesScreen(pollInterval: Duration(milliseconds: 10)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return h;
    }

    CheckboxListTile month(WidgetTester tester, String period) =>
        tester.widget<CheckboxListTile>(find.byKey(Key('fee-month-$period')));

    setUp(() => launcher = FakeLauncher(const PaymentCancelled()));

    testWidgets('oldest month is locked; the choice is an oldest-first prefix', (
      tester,
    ) async {
      await pump(tester, (o) => jsonBody(200, overdueFees()));

      expect(find.byKey(const Key('fee-status-overdue')), findsOneWidget);
      expect(find.text('Overdue since Nov 2026'), findsOneWidget);
      expect(month(tester, '2026-11-01').value, isTrue);
      expect(month(tester, '2026-11-01').onChanged, isNull);
      expect(month(tester, '2026-12-01').value, isTrue);
      expect(month(tester, '2027-01-01').value, isFalse);
      expect(find.text('Pay ₹1,000'), findsOneWidget);

      await tester.tap(find.byKey(const Key('fee-month-2027-01-01')));
      await tester.pump();
      expect(month(tester, '2026-12-01').value, isTrue);
      expect(month(tester, '2027-01-01').value, isTrue);
      expect(find.text('Pay ₹1,500'), findsOneWidget);

      // Unchecking December drops January too.
      await tester.tap(find.byKey(const Key('fee-month-2026-12-01')));
      await tester.pump();
      expect(month(tester, '2026-11-01').value, isTrue);
      expect(month(tester, '2026-12-01').value, isFalse);
      expect(month(tester, '2027-01-01').value, isFalse);
      expect(find.text('Pay ₹500'), findsOneWidget);

      // The paid month is in the history with a receipt.
      expect(find.byKey(const Key('fee-history-2026-10-01')), findsOneWidget);
      expect(find.text('Paid online'), findsOneWidget);
    });

    testWidgets('success sends the chosen months, verifies and refreshes', (
      tester,
    ) async {
      launcher.result = const PaymentSucceeded(
        paymentId: 'pay_1',
        signature: 'sig_1',
      );
      final h = await pump(tester, (o) {
        if (o.path == 'me/fees/orders') return jsonBody(200, orderJson());
        if (o.path == 'me/fees/orders/o1/verify') {
          return jsonBody(200, paidFees());
        }
        return jsonBody(200, overdueFees());
      });

      await tester.tap(find.byKey(const Key('fee-pay')));
      await tester.pumpAndSettle();

      final order = h.adapter.to('me/fees/orders').single;
      expect(order.method, 'POST');
      expect(bodyOf(order)['periods'], ['2026-11-01', '2026-12-01']);
      expect(launcher.orders.single.providerOrderId, 'order_ABC');
      final verify = h.adapter.to('me/fees/orders/o1/verify').single;
      expect(bodyOf(verify), {
        'provider_payment_id': 'pay_1',
        'signature': 'sig_1',
      });
      expect(find.byKey(const Key('fee-status-paid')), findsOneWidget);
      expect(find.text('Payment successful. Thank you!'), findsOneWidget);
    });

    testWidgets('cancel keeps the pay button enabled and verifies nothing', (
      tester,
    ) async {
      final h = await pump(tester, (o) {
        if (o.path == 'me/fees/orders') return jsonBody(200, orderJson());
        return jsonBody(200, overdueFees());
      });

      await tester.tap(find.byKey(const Key('fee-pay')));
      await tester.pumpAndSettle();

      expect(find.text('Payment cancelled. You can try again.'), findsOneWidget);
      expect(h.adapter.to('me/fees/orders/o1/verify'), isEmpty);
      final button = tester.widget<ButtonStyleButton>(
        find.byKey(const Key('fee-pay')),
      );
      expect(button.onPressed, isNotNull);
    });

    testWidgets('an unconfirmed payment shows confirming and polls the fees', (
      tester,
    ) async {
      launcher.result = const PaymentSucceeded(
        paymentId: 'pay_1',
        signature: 'sig_1',
      );
      var verified = false;
      var polls = 0;
      final h = await pump(tester, (o) {
        if (o.path == 'me/fees/orders') return jsonBody(200, orderJson());
        if (o.path == 'me/fees/orders/o1/verify') {
          verified = true;
          return jsonBody(200, overdueFees()); // not captured yet
        }
        if (verified && ++polls >= 2) return jsonBody(200, paidFees());
        return jsonBody(200, overdueFees());
      });

      await tester.tap(find.byKey(const Key('fee-pay')));
      final confirming = find.byKey(const Key('fee-confirming'));
      for (var i = 0; i < 50 && confirming.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 1));
      }
      expect(confirming, findsOneWidget);
      expect(find.text('Payment received, confirming…'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.byKey(const Key('fee-confirming')), findsNothing);
      expect(find.byKey(const Key('fee-status-paid')), findsOneWidget);
      expect(h.adapter.to('me/fees').length, greaterThanOrEqualTo(3));
    });

    testWidgets('verify without a connection still confirms by polling', (
      tester,
    ) async {
      launcher.result = const PaymentSucceeded(
        paymentId: 'pay_1',
        signature: 'sig_1',
      );
      var verified = false;
      await pump(tester, (o) {
        if (o.path == 'me/fees/orders') return jsonBody(200, orderJson());
        if (o.path == 'me/fees/orders/o1/verify') {
          verified = true;
          throw DioException.connectionError(
            requestOptions: o,
            reason: 'offline',
          );
        }
        return jsonBody(200, verified ? paidFees() : overdueFees());
      });

      await tester.tap(find.byKey(const Key('fee-pay')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('fee-status-paid')), findsOneWidget);
    });

    testWidgets('a rejected order shows the server reason', (tester) async {
      await pump(tester, (o) {
        if (o.path == 'me/fees/orders') {
          return jsonBody(400, {
            'error': {
              'code': 'VALIDATION_ERROR',
              'message':
                  'periods: the oldest unpaid month (Nov 2026) must be paid first',
            },
          });
        }
        return jsonBody(200, overdueFees());
      });

      await tester.tap(find.byKey(const Key('fee-pay')));
      await tester.pumpAndSettle();
      expect(
        find.text('the oldest unpaid month (Nov 2026) must be paid first'),
        findsOneWidget,
      );
      expect(launcher.orders, isEmpty);
    });

    testWidgets('a paid month opens its receipt', (tester) async {
      await pump(tester, (o) {
        if (o.path == 'me/fees/receipts/d1') {
          return jsonBody(200, {
            'due_id': 'd1',
            'student_name': 'Aisha Khan',
            'enrollment_no': 'NC-2026-001',
            'route_name': 'North Loop',
            'period': '2026-10-01',
            'amount_paise': 50000,
            'currency': 'INR',
            'paid_via': 'razorpay',
            'provider_payment_id': 'pay_OCT',
            'cash_receipt_no': null,
            'settled_at': '2026-10-03T05:00:00Z',
          });
        }
        return jsonBody(200, overdueFees());
      });

      await tester.tap(find.byKey(const Key('fee-history-2026-10-01')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('fee-receipt')), findsOneWidget);
      expect(find.text('pay_OCT'), findsOneWidget);
      expect(find.text('Online (Razorpay)'), findsOneWidget);
    });

    testWidgets('payments off (404) says so', (tester) async {
      await pump(tester, (o) => errorBody(404, 'NOT_FOUND'));
      expect(find.byKey(const Key('fees-disabled')), findsOneWidget);
      expect(find.byKey(const Key('fee-pay')), findsNothing);
    });
  });

  group('entry points', () {
    Future<Harness> pump(
      WidgetTester tester,
      Widget child,
      FakeHandler handler, {
      StudentRegistration? registration,
    }) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final h = Harness.create(
        overrides: [
          registrationProvider.overrideWith(
            () => FixedRegistration(registration ?? approved),
          ),
        ],
      );
      addTearDown(h.container.dispose);
      h.adapter.handler = handler;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(body: child),
          ),
        ),
      );
      await settle(tester);
      return h;
    }

    ResponseBody profileApi(RequestOptions o, Object? fees) {
      if (o.path == 'me/fees') {
        return fees == null
            ? errorBody(404, 'NOT_FOUND')
            : jsonBody(200, fees);
      }
      if (o.path == 'me/bus-card') return jsonBody(200, busCardJson());
      if (o.path == 'me/bus') return jsonBody(200, null);
      if (o.path == 'me/deregistration-request') return jsonBody(200, null);
      return errorBody(404, 'NOT_FOUND');
    }

    testWidgets('profile shows the fee card and opens the fee screen', (
      tester,
    ) async {
      await pump(
        tester,
        const StudentProfileTab(),
        (o) => profileApi(o, overdueFees()),
      );
      expect(find.byKey(const Key('fee-card')), findsOneWidget);
      expect(find.text('₹1,000 overdue since Nov 2026'), findsOneWidget);
      expect(find.byKey(const Key('fee-chip-overdue')), findsOneWidget);

      await tester.tap(find.byKey(const Key('fee-card')));
      await tester.pumpAndSettle();
      expect(find.byType(FeesScreen), findsOneWidget);
    });

    testWidgets('payments off (404) hides the fee card', (tester) async {
      await pump(
        tester,
        const StudentProfileTab(),
        (o) => profileApi(o, null),
      );
      expect(find.byKey(const Key('fee-card')), findsNothing);
      expect(find.byKey(const Key('fee-card-error')), findsNothing);
      expect(find.byKey(const Key('bus-card')), findsOneWidget);
    });

    testWidgets('overdue banner shows when overdue and hides when paid', (
      tester,
    ) async {
      var fees = overdueFees();
      final h = await pump(
        tester,
        const FeeOverdueBanner(),
        (o) => jsonBody(200, fees),
      );
      expect(find.byKey(const Key('fee-overdue-banner')), findsOneWidget);

      fees = paidFees();
      h.container.invalidate(feesProvider);
      await settle(tester);
      expect(find.byKey(const Key('fee-overdue-banner')), findsNothing);
    });

    testWidgets('no fee request before approval', (tester) async {
      final h = await pump(
        tester,
        const FeeOverdueBanner(),
        (o) => jsonBody(200, overdueFees()),
        registration: StudentRegistration.fromJson(registrationJson()),
      );
      expect(find.byKey(const Key('fee-overdue-banner')), findsNothing);
      expect(h.adapter.to('me/fees'), isEmpty);
    });
  });

  group('bus card', () {
    Future<void> pumpCard(WidgetTester tester, BusCard card) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Center(
              child: FittedBox(child: BusCardView(card: card)),
            ),
          ),
        ),
      );
    }

    testWidgets('shows the FEE DUE ribbon only when overdue', (tester) async {
      await pumpCard(
        tester,
        BusCard.fromJson(busCardJson(fee: 'overdue', since: '2026-11-11')),
      );
      expect(find.byKey(const Key('bus-card-fee-due')), findsOneWidget);
      expect(find.text('FEE DUE · SINCE 11 NOV 2026'), findsOneWidget);

      await pumpCard(tester, BusCard.fromJson(busCardJson(fee: 'due')));
      expect(find.byKey(const Key('bus-card-fee-due')), findsNothing);
      await pumpCard(tester, BusCard.fromJson(busCardJson(fee: 'paid')));
      expect(find.byKey(const Key('bus-card-fee-due')), findsNothing);
    });
  });
}
