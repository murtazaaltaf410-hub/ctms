import 'package:ctms/features/admin/admin_models.dart';
import 'package:ctms/features/admin/admin_providers.dart';
import 'package:ctms/features/admin/admin_repository.dart';
import 'package:ctms/features/admin/route_map_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

// An L-shaped road A -> corner -> B, and the straight line A -> B.
const _a = PlaceResult(
  name: 'Naseem Bagh Gate',
  lat: 34.126,
  lng: 74.835,
  placeId: 'pa',
);
const _b = PlaceResult(
  name: 'Hazratbal Chowk',
  address: 'Hazratbal, Srinagar',
  lat: 34.131,
  lng: 74.84,
  placeId: 'pb',
);
const _lShaped = 'ofhoEwewgM?g^g^?';
const _straight = 'ofhoEwewgMg^g^';

class FakeAdminRepository implements AdminRepository {
  final queries = <String>[];
  final suggestCalls = <(double, double, double, double)>[];

  @override
  Future<List<PlaceResult>> searchPlaces(String query) async {
    queries.add(query);
    return query.startsWith('Nas') ? [_a] : [_b];
  }

  @override
  Future<List<RouteSuggestion>> suggestRoutes({
    required ({double lat, double lng}) origin,
    required ({double lat, double lng}) destination,
    List<({double lat, double lng})> intermediates = const [],
  }) async {
    suggestCalls.add((
      origin.lat,
      origin.lng,
      destination.lat,
      destination.lng,
    ));
    return const [
      RouteSuggestion(polyline: _straight, distanceM: 690, durationS: 95),
      RouteSuggestion(
        polyline: _lShaped,
        distanceM: 1012,
        durationS: 150,
        description: 'via Hazratbal Rd',
      ),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Stands in for Google Maps: lists the polylines and taps a point on the
/// L-shaped road's east leg.
Widget fakeMap(BuildContext context, RouteMapLayers layers) => GestureDetector(
  key: const Key('fake-map'),
  onTap: () => layers.onTap(const LatLng(34.126, 74.8375)),
  child: Container(
    constraints: const BoxConstraints.expand(),
    color: Colors.green,
    child: Column(
      children: [
        for (final line in layers.polylines)
          Text('line:${line.polylineId.value}:${line.width}'),
      ],
    ),
  ),
);

void main() {
  late FakeAdminRepository repo;
  RouteDraft? result;

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    repo = FakeAdminRepository();
    result = null;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [adminRepositoryProvider.overrideWithValue(repo)],
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await Navigator.push<RouteDraft>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const RouteMapEditor(
                      title: 'Create route',
                      askName: true,
                      routeSearch: true,
                      minStops: 2,
                      mapBuilder: fakeMap,
                    ),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> pickPlaces(WidgetTester tester) async {
    await tester.enterText(find.byKey(const Key('route-search-from')), 'Nas');
    await tester.tap(find.byKey(const Key('route-search-from-go')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Naseem Bagh Gate'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('route-search-to')), 'Hazrat');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('Hazratbal, Srinagar'), findsOneWidget);
    await tester.tap(find.widgetWithText(ListTile, 'Hazratbal Chowk'));
    await tester.pumpAndSettle();
  }

  testWidgets('search, suggest, select, edit and save a route along the road', (
    tester,
  ) async {
    await pump(tester);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('route-suggest')))
          .onPressed,
      isNull,
    );
    await pickPlaces(tester);
    expect(repo.queries, ['Nas', 'Hazrat']);

    await tester.tap(find.byKey(const Key('route-suggest')));
    await tester.pumpAndSettle();
    expect(repo.suggestCalls, [(34.126, 74.835, 34.131, 74.84)]);
    expect(find.text('Route A · 0.7 km · 2 min'), findsOneWidget);
    expect(find.text('Route B · 1.0 km · 3 min'), findsOneWidget);
    // Both alternatives are drawn; the first is selected (wider).
    expect(find.text('line:suggestion-0:8'), findsOneWidget);
    expect(find.text('line:suggestion-1:4'), findsOneWidget);

    await tester.tap(find.byKey(const Key('suggestion-1')));
    await tester.pumpAndSettle();
    expect(find.text('line:suggestion-1:8'), findsOneWidget);
    await tester.tap(find.byKey(const Key('route-use')));
    await tester.pumpAndSettle();

    // The places became the first and last stop; only the chosen road is drawn.
    expect(find.textContaining('Following Route B'), findsOneWidget);
    expect(find.text('line:guide:6'), findsOneWidget);
    expect(find.textContaining('line:suggestion'), findsNothing);
    expect(find.text('Naseem Bagh Gate'), findsOneWidget);
    expect(find.text('Hazratbal Chowk'), findsOneWidget);

    // Manual tap-to-place still works and slots in between the two places.
    await tester.tap(find.byKey(const Key('fake-map')));
    await tester.pumpAndSettle();
    final middle = find.descendant(
      of: find.byKey(const Key('draft-stop-1')),
      matching: find.text('Stop 3'),
    );
    expect(middle, findsOneWidget);

    await tester.enterText(find.byKey(const Key('route-name')), 'North loop');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('route-save')));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.name, 'North loop');
    expect(result!.guidePolyline, _lShaped);
    expect(result!.stops.map((s) => s.name), [
      'Naseem Bagh Gate',
      'Stop 3',
      'Hazratbal Chowk',
    ]);
  });

  testWidgets('placing stops by hand saves without a guide', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Place stops by hand'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byKey(const Key('fake-map')));
      await tester.pumpAndSettle();
    }
    expect(find.text('line:order-preview:3'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('route-name')), 'Manual');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('route-save')));
    await tester.pumpAndSettle();
    expect(result!.guidePolyline, isNull);
    expect(result!.stops.map((s) => s.name), ['Stop 1', 'Stop 2']);
    expect(repo.queries, isEmpty);
  });
}
