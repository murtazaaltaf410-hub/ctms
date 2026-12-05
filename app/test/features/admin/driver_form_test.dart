import 'package:ctms/features/admin/admin_models.dart';
import 'package:ctms/features/admin/driver_form_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Tall surface so the whole (lazy) form list is built.
  void tall(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  AdminDriverInput? lastPopped;

  Future<void> openForm(
    WidgetTester tester, {
    AdminDriver? driver,
    List<AdminBus> buses = const [],
  }) async {
    tall(tester);
    lastPopped = null;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                lastPopped = await Navigator.push<AdminDriverInput>(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        DriverFormScreen(driver: driver, buses: buses),
                  ),
                ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('needs a name and at least one sign-in identifier', (
    tester,
  ) async {
    await openForm(tester);
    await tester.enterText(find.byKey(const Key('driver-name')), 'Ravi');
    await tester.tap(find.byKey(const Key('driver-save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('identifier-error')), findsOneWidget);
    expect(find.byType(DriverFormScreen), findsOneWidget);
  });

  testWidgets('rejects a bad userid', (tester) async {
    await openForm(tester);
    await tester.enterText(find.byKey(const Key('driver-name')), 'Ravi');
    await tester.enterText(find.byKey(const Key('driver-userid')), 'ab');
    await tester.tap(find.byKey(const Key('driver-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('3-40 letters'), findsOneWidget);
    expect(find.byType(DriverFormScreen), findsOneWidget);
  });

  testWidgets('valid form pops a cleaned input', (tester) async {
    tall(tester);
    AdminDriverInput? popped;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => popped = await Navigator.push(
              context,
              MaterialPageRoute<AdminDriverInput>(
                builder: (_) => const DriverFormScreen(),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('driver-name')), ' Ravi K ');
    await tester.enterText(find.byKey(const Key('driver-userid')), 'Ravi.K');
    await tester.enterText(
      find.byKey(const Key('driver-phone')),
      '98765 43210',
    );
    await tester.enterText(find.byKey(const Key('driver-licence-no')), 'L-1');
    await tester.ensureVisible(find.byKey(const Key('driver-save')));
    await tester.tap(find.byKey(const Key('driver-save')));
    await tester.pumpAndSettle();

    expect(popped, isNotNull);
    expect(popped!.name, 'Ravi K');
    expect(popped!.userid, 'ravi.k');
    expect(popped!.phone, '+919876543210');
    expect(popped!.email, isNull);
    expect(popped!.licenceNo, 'L-1');
  });

  testWidgets('edit form is prefilled', (tester) async {
    await openForm(
      tester,
      driver: const AdminDriver(
        id: 'd1',
        name: 'Ravi',
        userid: 'ravi.k',
        active: true,
        employeeId: 'E-42',
      ),
    );
    expect(find.text('Edit driver'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'ravi.k'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'E-42'), findsOneWidget);
  });

  testWidgets('temporary password dialog shows it once and copies it', (
    tester,
  ) async {
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showTemporaryPassword(
              context,
              driverName: 'Ravi',
              password: 'Zx9-temp-pass',
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();

    expect(find.text('Zx9-temp-pass'), findsOneWidget);
    expect(find.textContaining('Shown only once'), findsOneWidget);

    await tester.tap(find.byKey(const Key('copy-password')));
    await tester.pumpAndSettle();
    expect(clipboard, 'Zx9-temp-pass');

    await tester.tap(find.byKey(const Key('password-done')));
    await tester.pumpAndSettle();
    expect(find.text('Zx9-temp-pass'), findsNothing);
  });

  group('bus assignment', () {
    const buses = [
      AdminBus(
        id: 'b1',
        label: 'NC-01',
        plate: 'JK01A1',
        active: true,
        hasActiveTrip: false,
      ),
      AdminBus(
        id: 'b2',
        label: 'NC-02',
        plate: 'JK01A2',
        active: true,
        driverId: 'other',
        driverName: 'Imran',
        hasActiveTrip: false,
      ),
      AdminBus(
        id: 'b3',
        label: 'NC-03',
        plate: 'JK01A3',
        active: false,
        hasActiveTrip: false,
      ),
    ];
    const driver = AdminDriver(
      id: 'd1',
      name: 'Ravi',
      userid: 'ravi',
      active: true,
      busId: 'b1',
      busLabel: 'NC-01',
    );

    testWidgets('edit keeps the current bus unless changed', (tester) async {
      await openForm(tester, driver: driver, buses: buses);
      expect(find.text('NC-01 · JK01A1'), findsOneWidget);
      await tester.tap(find.byKey(const Key('driver-save')));
      await tester.pumpAndSettle();
      expect(lastPopped!.busId, 'b1');
    });

    testWidgets('picks a bus; inactive buses are not offered', (tester) async {
      await openForm(tester, driver: driver, buses: buses);
      await tester.tap(find.byKey(const Key('driver-bus')));
      await tester.pumpAndSettle();
      expect(find.text('NC-03 · JK01A3'), findsNothing);
      await tester.tap(find.text('NC-02 · JK01A2 (replaces Imran)').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('driver-save')));
      await tester.pumpAndSettle();
      expect(lastPopped!.busId, 'b2');
    });
  });
}
