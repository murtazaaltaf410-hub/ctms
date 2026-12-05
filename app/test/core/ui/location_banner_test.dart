import 'package:ctms/core/ui/theme.dart';
import 'package:ctms/core/ui/widgets/location_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../flutter_test_config.dart';

void main() {
  Future<FakeLocationAccess> pump(
    WidgetTester tester,
    LocationAccess access,
  ) async {
    final source = FakeLocationAccess(access);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [locationAccessSourceProvider.overrideWithValue(source)],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: LocationBanner()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return source;
  }

  testWidgets('hidden while location is fine', (tester) async {
    await pump(tester, LocationAccess.ok);
    expect(find.byKey(const Key('location-banner')), findsNothing);
  });

  testWidgets('services off: warns and opens location settings', (
    tester,
  ) async {
    final source = await pump(tester, LocationAccess.serviceOff);
    expect(find.text('Location is off'), findsOneWidget);
    expect(find.textContaining("map won't update"), findsOneWidget);
    await tester.tap(find.byKey(const Key('location-banner-action')));
    await tester.pumpAndSettle();
    expect(source.calls, ['location-settings']);
  });

  testWidgets('blocked permission opens the app settings', (tester) async {
    final source = await pump(tester, LocationAccess.deniedForever);
    await tester.tap(find.byKey(const Key('location-banner-action')));
    await tester.pumpAndSettle();
    expect(source.calls, ['app-settings']);
  });

  testWidgets('re-checks when location services are switched', (tester) async {
    final source = await pump(tester, LocationAccess.serviceOff);
    expect(find.byKey(const Key('location-banner')), findsOneWidget);
    source.access = LocationAccess.ok;
    source.changes.add(null);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('location-banner')), findsNothing);
  });
}
