import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../../core/api/api_exception.dart';
import '../../core/ui/polyline.dart';
import 'admin_models.dart';
import 'admin_providers.dart';
import 'fee_admin_widgets.dart';

/// Stop placed on the map by an admin; the server numbers them by list order.
class DraftStop {
  DraftStop(this.name, this.position);

  String name;
  LatLng position;
}

class RouteDraft {
  const RouteDraft({
    required this.name,
    required this.stops,
    this.guidePolyline,
    this.monthlyFeePaise,
  });

  final String name;
  final List<DraftStop> stops;

  /// Create mode only: the monthly fee in paise; null = no fee (ADR-12).
  final int? monthlyFeePaise;

  /// The chosen suggested road (encoded); the server keeps it while the
  /// stops lie on it. Null when the stops were only tapped in.
  final String? guidePolyline;
}

/// What the editor draws; [RouteMapEditor.mapBuilder] turns it into a map.
class RouteMapLayers {
  const RouteMapLayers({
    required this.initialTarget,
    required this.mapType,
    required this.markers,
    required this.polylines,
    required this.onTap,
    required this.onMapCreated,
  });

  final LatLng initialTarget;
  final MapType mapType;
  final Set<Marker> markers;
  final Set<Polyline> polylines;
  final ValueChanged<LatLng> onTap;
  final ValueChanged<GoogleMapController> onMapCreated;
}

/// Builds the map; tests replace it because Google Maps needs a platform view.
typedef RouteMapBuilder = Widget Function(
  BuildContext context,
  RouteMapLayers layers,
);

Widget _googleMap(BuildContext context, RouteMapLayers layers) => GoogleMap(
  initialCameraPosition: CameraPosition(target: layers.initialTarget, zoom: 16),
  mapType: layers.mapType,
  markers: layers.markers,
  polylines: layers.polylines,
  onTap: layers.onTap,
  onMapCreated: layers.onMapCreated,
  myLocationButtonEnabled: false,
);

/// Campus centre used when the route has no stops yet (University of Kashmir, North Campus).
const _campusCenter = LatLng(34.1287, 74.8375);

/// Suggestion colours, in the order Google returns the routes.
const _suggestionColors = [
  Color(0xFF1E88E5),
  Color(0xFFF4511E),
  Color(0xFF43A047),
  Color(0xFF8E24AA),
];

String _letter(int index) => String.fromCharCode(0x41 + index);

String suggestionLabel(RouteSuggestion route, int index) {
  final parts = ['Route ${_letter(index)}'];
  if (route.distanceM != null) {
    parts.add('${(route.distanceM! / 1000).toStringAsFixed(1)} km');
  }
  if (route.durationS != null) {
    parts.add('${(route.durationS! / 60).ceil()} min');
  }
  return parts.join(' · ');
}

/// Full-screen map where admins tap the road to drop stops, so nobody types coordinates.
///
/// Create mode (`askName`) returns the route name too. With [routeSearch] the
/// admin can instead search a start and an end place, pick one of the road
/// routes the server suggests, and then edit the stops along it; taps then
/// slot new stops into order along the chosen road. Add mode shows
/// [existingStops] greyed out for context. Without a chosen road the server
/// fetches the road-following line after saving, so the dashed preview here
/// is only the stop order.
class RouteMapEditor extends ConsumerStatefulWidget {
  const RouteMapEditor({
    super.key,
    required this.title,
    this.askName = false,
    this.routeSearch = false,
    this.existingStops = const [],
    this.minStops = 1,
    this.mapBuilder,
  });

  final String title;
  final bool askName;
  final bool routeSearch;
  final List<AdminStop> existingStops;
  final int minStops;
  final RouteMapBuilder? mapBuilder;

  @override
  ConsumerState<RouteMapEditor> createState() => _RouteMapEditorState();
}

class _RouteMapEditorState extends ConsumerState<RouteMapEditor> {
  final _name = TextEditingController();
  final _fee = TextEditingController();
  final _stops = <DraftStop>[];
  var _mapType = MapType.hybrid;
  GoogleMapController? _map;

  // Route search.
  final _fromQuery = TextEditingController();
  final _toQuery = TextEditingController();
  List<PlaceResult>? _fromResults, _toResults;
  PlaceResult? _from, _to;
  List<RouteSuggestion> _suggestions = const [];
  int? _selected;
  String? _guide;
  List<LatLng> _guidePoints = const [];
  var _searchOpen = true;
  var _busy = false;
  String? _searchError;

  @override
  void dispose() {
    _name.dispose();
    _fee.dispose();
    _fromQuery.dispose();
    _toQuery.dispose();
    super.dispose();
  }

  LatLng get _initialTarget {
    final first = widget.existingStops.isEmpty
        ? null
        : widget.existingStops.first;
    return first == null ? _campusCenter : LatLng(first.lat, first.lng);
  }

  bool get _canSave =>
      _stops.length >= widget.minStops &&
      (!widget.askName ||
          (_name.text.trim().isNotEmpty &&
              validateRouteFee(_fee.text) == null));

  /// Index of the guide vertex nearest [p] (a cheap "how far along" measure).
  int _alongGuide(LatLng p) {
    var best = 0;
    var bestD = double.infinity;
    for (final (i, q) in _guidePoints.indexed) {
      final dLat = q.latitude - p.latitude;
      final dLng = q.longitude - p.longitude;
      final d = dLat * dLat + dLng * dLng;
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    return best;
  }

  void _place(LatLng position) {
    final number = widget.existingStops.length + _stops.length + 1;
    final stop = DraftStop('Stop $number', position);
    setState(() {
      if (_guidePoints.isEmpty || _stops.length < 2) {
        _stops.add(stop);
        return;
      }
      // Keep the first and last stop (the searched places) at the ends.
      final along = _alongGuide(position);
      var index = 1;
      while (index < _stops.length - 1 &&
          _alongGuide(_stops[index].position) <= along) {
        index++;
      }
      _stops.insert(index, stop);
    });
  }

  Future<void> _rename(DraftStop stop) async {
    final controller = TextEditingController(text: stop.name);
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Stop name'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name != null && name.trim().isNotEmpty) {
      setState(() => stop.name = name.trim());
    }
  }

  Future<void> _guarded(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _searchError = null;
    });
    try {
      await action();
    } on ApiException catch (e) {
      if (mounted) setState(() => _searchError = e.userMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _search({required bool from}) async {
    final query = (from ? _fromQuery : _toQuery).text.trim();
    if (query.length < 2) {
      setState(() => _searchError = 'Type at least 2 characters.');
      return;
    }
    await _guarded(() async {
      final results = await ref
          .read(adminRepositoryProvider)
          .searchPlaces(query);
      if (!mounted) return;
      setState(() {
        if (from) {
          _fromResults = results;
        } else {
          _toResults = results;
        }
        if (results.isEmpty) _searchError = 'No places found for "$query".';
      });
    });
  }

  void _choose(PlaceResult place, {required bool from}) {
    setState(() {
      if (from) {
        _from = place;
        _fromResults = null;
        _fromQuery.text = place.name;
      } else {
        _to = place;
        _toResults = null;
        _toQuery.text = place.name;
      }
      _suggestions = const [];
      _selected = null;
    });
    _map?.animateCamera(CameraUpdate.newLatLng(LatLng(place.lat, place.lng)));
  }

  Future<void> _suggest() async {
    final from = _from!, to = _to!;
    await _guarded(() async {
      final routes = await ref
          .read(adminRepositoryProvider)
          .suggestRoutes(
            origin: (lat: from.lat, lng: from.lng),
            destination: (lat: to.lat, lng: to.lng),
          );
      if (!mounted) return;
      setState(() {
        _suggestions = routes;
        _selected = routes.isEmpty ? null : 0;
      });
      _fitCamera([
        for (final route in routes) ...decodePolyline(route.polyline),
      ]);
    });
  }

  void _fitCamera(List<LatLng> points) {
    if (_map == null || points.length < 2) return;
    var south = points.first.latitude, north = south;
    var west = points.first.longitude, east = west;
    for (final p in points) {
      if (p.latitude < south) south = p.latitude;
      if (p.latitude > north) north = p.latitude;
      if (p.longitude < west) west = p.longitude;
      if (p.longitude > east) east = p.longitude;
    }
    _map!.animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(south, west),
          northeast: LatLng(north, east),
        ),
        48,
      ),
    );
  }

  /// Starts the draft from the selected suggestion: the two places become the
  /// first and last stop and the road is kept as the guide.
  void _useSelected() {
    final route = _suggestions[_selected!];
    setState(() {
      _guide = route.polyline;
      _guidePoints = decodePolyline(route.polyline);
      _stops
        ..clear()
        ..add(DraftStop(_from!.name, LatLng(_from!.lat, _from!.lng)))
        ..add(DraftStop(_to!.name, LatLng(_to!.lat, _to!.lng)));
      _searchOpen = false;
    });
  }

  void _clearGuide() => setState(() {
    _guide = null;
    _guidePoints = const [];
    _searchOpen = true;
  });

  Set<Marker> get _markers => {
    for (final stop in widget.existingStops)
      Marker(
        markerId: MarkerId('existing-${stop.id}'),
        position: LatLng(stop.lat, stop.lng),
        infoWindow: InfoWindow(title: '${stop.sequence}. ${stop.name}'),
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
      ),
    for (final (index, stop) in _stops.indexed)
      Marker(
        markerId: MarkerId('draft-$index'),
        position: stop.position,
        draggable: true,
        infoWindow: InfoWindow(
          title: '${widget.existingStops.length + index + 1}. ${stop.name}',
          snippet: 'Drag to adjust',
          onTap: () => _rename(stop),
        ),
        onDragEnd: (position) => setState(() => stop.position = position),
      ),
    if (_guide == null && _from != null)
      Marker(
        markerId: const MarkerId('search-from'),
        position: LatLng(_from!.lat, _from!.lng),
        infoWindow: InfoWindow(title: 'From: ${_from!.name}'),
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen),
      ),
    if (_guide == null && _to != null)
      Marker(
        markerId: const MarkerId('search-to'),
        position: LatLng(_to!.lat, _to!.lng),
        infoWindow: InfoWindow(title: 'To: ${_to!.name}'),
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
      ),
  };

  Set<Polyline> _polylines(ThemeData theme) => {
    if (_guide != null)
      Polyline(
        polylineId: const PolylineId('guide'),
        points: _guidePoints,
        color: theme.colorScheme.primary,
        width: 6,
      )
    else ...[
      for (final (index, route) in _suggestions.indexed)
        Polyline(
          polylineId: PolylineId('suggestion-$index'),
          points: decodePolyline(route.polyline),
          color: _suggestionColors[index % _suggestionColors.length],
          width: index == _selected ? 8 : 4,
          zIndex: index == _selected ? 2 : 1,
          consumeTapEvents: true,
          onTap: () => setState(() => _selected = index),
        ),
      if (_stops.length > 1)
        Polyline(
          polylineId: const PolylineId('order-preview'),
          points: [for (final stop in _stops) stop.position],
          color: theme.colorScheme.primary,
          width: 3,
          patterns: [PatternItem.dash(16), PatternItem.gap(10)],
        ),
    ],
  };

  Widget _placeField({
    required bool from,
    required TextEditingController controller,
    required List<PlaceResult>? results,
  }) {
    final label = from ? 'From' : 'To';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: Key('route-search-${label.toLowerCase()}'),
          controller: controller,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _search(from: from),
          decoration: InputDecoration(
            labelText: label,
            hintText: 'Search a place',
            isDense: true,
            suffixIcon: IconButton(
              key: Key('route-search-${label.toLowerCase()}-go'),
              tooltip: 'Search $label',
              icon: const Icon(Icons.search),
              onPressed: _busy ? null : () => _search(from: from),
            ),
          ),
        ),
        if (results != null && results.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 160),
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final place in results)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.place_outlined),
                    title: Text(place.name),
                    subtitle: place.address == null
                        ? null
                        : Text(
                            place.address!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                    onTap: () => _choose(place, from: from),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _searchPanel(ThemeData theme) {
    if (!_searchOpen) {
      return ListTile(
        dense: true,
        leading: const Icon(Icons.alt_route),
        title: Text(
          _guide == null
              ? 'Find a road route between two places'
              : 'Following ${suggestionLabel(_suggestions[_selected!], _selected!)}',
        ),
        subtitle: _guide == null
            ? null
            : const Text('Keep stops on the line so the route follows it.'),
        trailing: TextButton(
          onPressed: _guide == null
              ? () => setState(() => _searchOpen = true)
              : _clearGuide,
          child: Text(_guide == null ? 'Search' : 'Change'),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _placeField(
            from: true,
            controller: _fromQuery,
            results: _fromResults,
          ),
          const SizedBox(height: 4),
          _placeField(from: false, controller: _toQuery, results: _toResults),
          if (_searchError != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _searchError!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          Row(
            children: [
              FilledButton.tonalIcon(
                key: const Key('route-suggest'),
                onPressed: _busy || _from == null || _to == null
                    ? null
                    : _suggest,
                icon: const Icon(Icons.alt_route),
                label: const Text('Suggest routes'),
              ),
              const SizedBox(width: 8),
              if (_busy)
                const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              const Spacer(),
              TextButton(
                onPressed: () => setState(() => _searchOpen = false),
                child: const Text('Place stops by hand'),
              ),
            ],
          ),
          if (_suggestions.isNotEmpty) ...[
            Wrap(
              spacing: 8,
              children: [
                for (final (index, route) in _suggestions.indexed)
                  ChoiceChip(
                    key: Key('suggestion-$index'),
                    avatar: CircleAvatar(
                      backgroundColor:
                          _suggestionColors[index % _suggestionColors.length],
                      radius: 6,
                    ),
                    label: Text(suggestionLabel(route, index)),
                    tooltip: route.description,
                    selected: index == _selected,
                    onSelected: (_) => setState(() => _selected = index),
                  ),
              ],
            ),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                key: const Key('route-use'),
                onPressed: _selected == null ? null : _useSelected,
                child: Text(
                  _selected == null
                      ? 'Use this route'
                      : 'Use Route ${_letter(_selected!)}',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final remaining = widget.minStops - _stops.length;
    final mapBuilder = widget.mapBuilder ?? _googleMap;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          IconButton(
            tooltip: _mapType == MapType.hybrid ? 'Map view' : 'Satellite view',
            icon: Icon(
              _mapType == MapType.hybrid
                  ? Icons.map_outlined
                  : Icons.satellite_alt,
            ),
            onPressed: () => setState(
              () => _mapType = _mapType == MapType.hybrid
                  ? MapType.normal
                  : MapType.hybrid,
            ),
          ),
          IconButton(
            tooltip: 'Undo last stop',
            icon: const Icon(Icons.undo),
            onPressed: _stops.isEmpty
                ? null
                : () => setState(_stops.removeLast),
          ),
        ],
      ),
      body: Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.45,
            ),
            child: SingleChildScrollView(
              child: Column(
                children: [
                  if (widget.askName)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: TextField(
                        key: const Key('route-name'),
                        controller: _name,
                        onChanged: (_) => setState(() {}),
                        textCapitalization: TextCapitalization.words,
                        decoration: const InputDecoration(
                          labelText: 'Route name',
                        ),
                      ),
                    ),
                  if (widget.askName)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: RouteFeeField(
                        controller: _fee,
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                  if (widget.routeSearch) _searchPanel(theme),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              _guide != null
                  ? 'Tap the road to add stops; they slot into order along the chosen route. '
                        'Drag a pin to adjust; tap its label to rename.'
                  : remaining > 0
                  ? 'Tap the map along the bus route to place stops in order '
                        '(${_stops.length} placed, at least ${widget.minStops} needed).'
                  : 'Tap to add more stops. Drag a pin to adjust; tap its label to rename. '
                        'The road line is generated after saving.',
              style: theme.textTheme.bodySmall,
            ),
          ),
          Expanded(
            child: mapBuilder(
              context,
              RouteMapLayers(
                initialTarget: _initialTarget,
                mapType: _mapType,
                markers: _markers,
                polylines: _polylines(theme),
                onTap: _place,
                onMapCreated: (controller) => _map = controller,
              ),
            ),
          ),
          if (_stops.isNotEmpty)
            SizedBox(
              height: 112,
              child: ListView(
                children: [
                  for (final (index, stop) in _stops.indexed)
                    ListTile(
                      key: Key('draft-stop-$index'),
                      dense: true,
                      leading: CircleAvatar(
                        radius: 12,
                        child: Text(
                          '${widget.existingStops.length + index + 1}',
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                      title: Text(stop.name),
                      onTap: () => _rename(stop),
                      trailing: IconButton(
                        tooltip: 'Remove stop',
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() => _stops.removeAt(index)),
                      ),
                    ),
                ],
              ),
            ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const Key('route-save'),
                  onPressed: _canSave
                      ? () => Navigator.pop(
                          context,
                          RouteDraft(
                            name: _name.text.trim(),
                            stops: _stops,
                            guidePolyline: _guide,
                            monthlyFeePaise: widget.askName
                                ? rupeesToPaise(_fee.text)
                                : null,
                          ),
                        )
                      : null,
                  icon: const Icon(Icons.check),
                  label: Text(
                    widget.askName
                        ? 'Save route'
                        : 'Add ${_stops.length} stop(s)',
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
