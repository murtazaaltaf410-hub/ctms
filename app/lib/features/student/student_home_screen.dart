import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_exception.dart';
import '../../core/models/models.dart';
import '../../core/ui/polyline.dart';
import '../../core/ui/maps/transit_map.dart';
import '../../core/ui/maps/transit_map_models.dart';
import '../../core/ui/theme.dart';
import '../../core/ui/widgets/connection_banner.dart';
import '../../core/ui/widgets/ctms_nav_bar.dart';
import '../../core/ui/widgets/last_updated_text.dart';
import '../../core/ui/widgets/live_state_pill.dart';
import '../../core/ui/widgets/location_banner.dart';
import '../../core/ui/widgets/minute_ticker.dart';
import '../../core/ui/widgets/section_label.dart';
import '../../core/util/route_label.dart';
import '../../core/util/trip_status_text.dart';
import '../../privacy/app_config.dart';
import '../../privacy/consent.dart';
import '../../push/push_service.dart';
import '../../realtime/live_messages.dart';
import '../../realtime/live_providers.dart';
import 'fees/fee_widgets.dart';
import 'journey/journey_widgets.dart';
import 'journey_push.dart';
import 'pickup_screen.dart';
import 'profile/profile_tab.dart';
import 'registration_providers.dart';
import 'student_providers.dart';

class StudentHomeScreen extends ConsumerStatefulWidget {
  const StudentHomeScreen({super.key});

  @override
  ConsumerState<StudentHomeScreen> createState() => _StudentHomeScreenState();
}

class _StudentHomeScreenState extends ConsumerState<StudentHomeScreen> {
  int _tab = 0;
  bool _listView = false;
  StreamSubscription<Position>? _locationSubscription;
  StreamSubscription<ForegroundPush>? _pushSubscription;
  Position? _lastUploaded;
  bool _notificationsDenied = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(liveBusesProvider.notifier).refetch();
    });
    _pushSubscription = ref.read(pushServiceProvider).foregroundMessages.listen(
      (message) {
        if (isJourneyStartedPush(message)) {
          if (mounted) {
            showJourneyStartedBanner(ScaffoldMessenger.of(context));
            unawaited(ref.read(liveBusesProvider.notifier).refetch());
          }
          return;
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                [
                  message.title,
                  message.body,
                ].where((s) => s.isNotEmpty).join(': '),
              ),
            ),
          );
        }
      },
    );
    unawaited(_checkNotificationPermission());
  }

  @override
  void dispose() {
    _locationSubscription?.cancel();
    _pushSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<LiveMessage>>(liveMessagesProvider, (_, next) {
      final message = next.value;
      if (message is AnnouncementMessage && mounted) {
        ref.invalidate(announcementsProvider);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${message.urgent ? 'Urgent: ' : ''}${message.title}',
            ),
          ),
        );
      }
    });
    final titles = ['Live buses', 'Announcements', 'Nearby alerts', 'Profile'];
    return Scaffold(
      appBar: _tab == 0
          ? null
          : AppBar(
              title: Text(titles[_tab]),
              actions: [
                IconButton(
                  tooltip: 'Refresh',
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
      body: Column(
        children: [
          const ConnectionBanner(),
          const FeeOverdueBanner(),
          Expanded(
            child: switch (_tab) {
              0 => _LiveTab(
                listView: _listView,
                onToggleList: () => setState(() => _listView = !_listView),
              ),
              1 => const _AnnouncementsTab(),
              2 => _AlertsTab(
                onEnabled: _enableAlerts,
                notificationsDenied: _notificationsDenied,
              ),
              _ => const StudentProfileTab(),
            },
          ),
        ],
      ),
      bottomNavigationBar: CtmsNavBar(
        selectedIndex: _tab,
        onSelected: (value) => setState(() => _tab = value),
        items: const [
          CtmsNavItem(
            icon: Icons.directions_bus_outlined,
            selectedIcon: Icons.directions_bus,
            label: 'Live',
          ),
          CtmsNavItem(
            icon: Icons.campaign_outlined,
            selectedIcon: Icons.campaign,
            label: 'Notices',
          ),
          CtmsNavItem(
            icon: Icons.notifications_none,
            selectedIcon: Icons.notifications,
            label: 'Alerts',
          ),
          CtmsNavItem(
            icon: Icons.person_outline,
            selectedIcon: Icons.person,
            label: 'Profile',
          ),
        ],
      ),
    );
  }

  Future<void> _refresh() async {
    switch (_tab) {
      case 0:
        await ref.read(liveBusesProvider.notifier).refetch();
        break;
      case 1:
        await ref.read(announcementsProvider.notifier).refresh();
        break;
      case 2:
        ref.invalidate(alertSettingsProvider);
        ref.invalidate(sentAlertsProvider);
        break;
    }
  }

  Future<void> _enableAlerts(bool enabled) async {
    try {
      if (enabled) {
        final consent = await ensureConsent(
          context,
          ref,
          ConsentKind.studentLocation,
        );
        if (!consent) return;
        final permission = await _locationPermission();
        if (permission == null) return;
        await _uploadCurrentLocation();
        _startLocationUpload(permission);
      } else {
        await _locationSubscription?.cancel();
        _locationSubscription = null;
      }
      await ref.read(alertSettingsProvider.notifier).setEnabled(enabled);
    } on ApiException catch (e) {
      _message(
        e.message ?? 'Nearby alerts could not be updated. Please try again.',
      );
    } on LocationServiceDisabledException {
      _message('Turn on location services to use nearby alerts.');
    } catch (_) {
      _message('Nearby alerts could not be updated. Please try again.');
    }
  }

  Future<void> _checkNotificationPermission() async {
    try {
      final settings = await FirebaseMessaging.instance
          .getNotificationSettings();
      if (mounted) {
        setState(
          () => _notificationsDenied =
              settings.authorizationStatus == AuthorizationStatus.denied,
        );
      }
    } catch (_) {
      // Firebase is optional during local development; do not block alerts UI.
    }
  }

  Future<LocationPermission?> _locationPermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      _message('Turn on location services to use nearby alerts.');
      return null;
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.deniedForever) {
      _message(
        'Location permission is blocked. Allow it in Settings to enable alerts.',
      );
      await Geolocator.openAppSettings();
      return null;
    }
    if (permission == LocationPermission.denied) {
      _message('Location permission is needed for nearby alerts.');
      return null;
    }
    return permission;
  }

  Future<void> _uploadCurrentLocation() async {
    final position = await Geolocator.getCurrentPosition();
    await _upload(position);
  }

  void _startLocationUpload(LocationPermission permission) {
    _locationSubscription?.cancel();
    _locationSubscription = Geolocator.getPositionStream().listen((position) {
      final config = ref.read(appConfigProvider).value ?? AppConfig.fallback;
      if (_lastUploaded == null ||
          Geolocator.distanceBetween(
                _lastUploaded!.latitude,
                _lastUploaded!.longitude,
                position.latitude,
                position.longitude,
              ) >=
              config.studentMoveReportM) {
        unawaited(_upload(position));
      }
    });
    if (permission != LocationPermission.always) {
      _message(
        'Alerts refresh while this app is open. Allow background location for continuous alerts.',
      );
    }
  }

  Future<void> _upload(Position position) async {
    final config = ref.read(appConfigProvider).value ?? AppConfig.fallback;
    if (position.accuracy >= config.studentFixMaxAccuracyM) return;
    await ref
        .read(studentRepositoryProvider)
        .uploadLocation(
          lat: position.latitude,
          lng: position.longitude,
          accuracy: position.accuracy,
          recordedAt: position.timestamp,
        );
    _lastUploaded = position;
  }

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }
}

class _LiveTab extends ConsumerWidget {
  const _LiveTab({required this.listView, required this.onToggleList});

  final bool listView;
  final VoidCallback onToggleList;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Students only ever see the route they were approved for; the server
    // filters the buses too, this keeps the screen right if a message slips by.
    final registration = ref.watch(registrationProvider);
    final profile = registration.value;
    final buses = ref.watch(liveBusesProvider).values.toList();
    final config = ref.watch(appConfigProvider).value ?? AppConfig.fallback;
    final selectedRoute = profile?.routeId;
    final visible = buses
        .where(
          (bus) =>
              bus.routeId == selectedRoute ||
              (selectedRoute == null && profile == null),
        )
        .toList();
    final detail = selectedRoute == null
        ? null
        : ref.watch(studentRouteProvider(selectedRoute));
    final route = detail?.value;
    Future<void> refresh() async {
      ref.invalidate(registrationProvider);
      await ref.read(liveBusesProvider.notifier).refetch();
    }

    // The route remains useful before the first bus starts: it shows the
    // approved student's first/last stops and keeps the pickup action usable.
    final showMap = !listView && (visible.isNotEmpty || selectedRoute != null);
    final main = showMap
        ? LayoutBuilder(
            builder: (context, box) => _BusMap(
              routeId: selectedRoute,
              unregistered: profile == null,
              height: box.maxHeight.isFinite ? box.maxHeight : 300,
            ),
          )
        : RefreshIndicator(
            onRefresh: refresh,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _BusList(buses: visible, config: config, route: route),
              ],
            ),
          );
    final panel = _JourneyPanel(
      profile: profile,
      visible: visible,
      registrationLoading: registration.isLoading,
      detail: detail,
      config: config,
      onRetryRoute: () => ref.invalidate(studentRouteProvider(selectedRoute!)),
    );
    final header = _LiveHeader(
      route: route,
      listView: listView,
      onToggleList: onToggleList,
      onRefresh: refresh,
    );

    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth >= 600) {
          return Column(
            children: [
              header,
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: LocationBanner(),
              ),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: main),
                    SizedBox(
                      width: 400,
                      child: SingleChildScrollView(child: panel),
                    ),
                  ],
                ),
              ),
            ],
          );
        }
        return Column(
          children: [
            header,
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: LocationBanner(),
            ),
            Expanded(child: main),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: box.maxHeight * 0.6),
              child: SingleChildScrollView(child: panel),
            ),
          ],
        );
      },
    );
  }
}

/// Eyebrow + serif title, "From A to B" (the only two stops a student gets)
/// and the map/list and refresh buttons.
class _LiveHeader extends StatelessWidget {
  const _LiveHeader({
    required this.route,
    required this.listView,
    required this.onToggleList,
    required this.onRefresh,
  });

  final RouteDetail? route;
  final bool listView;
  final VoidCallback onToggleList;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final c = context.ctms;
    return Material(
      color: c.bg,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SectionLabel('North Campus · Live'),
                    const SizedBox(height: 6),
                    Text(
                      'Your next bus',
                      style: CtmsText.headline(context, 34),
                    ),
                    RouteEndsLine(route: route),
                  ],
                ),
              ),
              IconButton(
                tooltip: listView ? 'Show map' : 'Show list',
                onPressed: onToggleList,
                color: c.muted,
                icon: Icon(
                  listView ? Icons.map_outlined : Icons.format_list_bulleted,
                ),
              ),
              IconButton(
                tooltip: 'Refresh',
                onPressed: onRefresh,
                color: c.muted,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Bottom journey panel: route/bus, live state, ETA card, refresh row, pickup.
class _JourneyPanel extends ConsumerWidget {
  const _JourneyPanel({
    required this.profile,
    required this.visible,
    required this.registrationLoading,
    required this.detail,
    required this.config,
    required this.onRetryRoute,
  });

  final StudentRegistration? profile;
  final List<LiveBus> visible;
  final bool registrationLoading;
  final AsyncValue<RouteDetail>? detail;
  final AppConfig config;
  final VoidCallback onRetryRoute;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.ctms;
    final bus = visible.isEmpty ? null : visible.first;
    final eta = profile == null ? null : ref.watch(myEtaProvider);
    BusEta? primary;
    for (final e in eta?.value?.etas ?? const <BusEta>[]) {
      if (!e.passed && primary == null) primary = e;
    }
    final km = primary?.distanceM;
    final busLabel = bus?.label ?? profile?.busLabel;
    final routeName = bus == null
        ? profile?.routeName
        : directionalRouteName(
            name: bus.routeName,
            direction: bus.direction,
            stops: detail?.value?.stops,
          );
    final title = [busLabel, routeName].whereType<String>().join(' · ');
    final state = bus?.stateAt(
      DateTime.now().toUtc(),
      staleAfter: config.staleAfter,
      offlineAfter: config.offlineAfter,
    );

    return Material(
      color: c.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (profile != null)
              Row(
                key: const Key('student-route-card'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title.isEmpty ? 'Your route' : title,
                          style: CtmsText.ui(context, 20, FontWeight.w500),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          km != null
                              ? '${(km / 1000).toStringAsFixed(1)} km away'
                              : profile!.busLabel == null
                              ? 'Your route'
                              : 'Your bus: ${profile!.busLabel}',
                          style: CtmsText.ui(
                            context,
                            15,
                          ).copyWith(color: c.muted),
                        ),
                      ],
                    ),
                  ),
                  if (state != null) ...[
                    const SizedBox(width: 12),
                    LiveStatePill(
                      label: _stateText(state),
                      tone: switch (state) {
                        BusState.live => PillTone.live,
                        BusState.stopped => PillTone.delayed,
                        _ => PillTone.stale,
                      },
                    ),
                  ],
                ],
              )
            else if (registrationLoading)
              const LinearProgressIndicator(),
            if (detail != null)
              detail!.when(
                loading: () => const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: LinearProgressIndicator(),
                ),
                error: (_, _) => _RetryCard(
                  label: 'Stops could not load.',
                  onRetry: onRetryRoute,
                ),
                data: (_) => const SizedBox.shrink(),
              ),
            const SizedBox(height: 16),
            if (profile != null) MyEtaCard(cap: config.etaDisplayCap),
            if (profile != null && visible.isEmpty) ...[
              const SizedBox(height: 12),
              Text(
                'No bus is running on your route right now',
                style: CtmsText.ui(context, 14).copyWith(color: c.muted),
              ),
            ],
            if (bus != null) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Icon(Icons.sync, size: 18, color: c.muted),
                  const SizedBox(width: 8),
                  LastUpdatedText(
                    bus.lastFixAt,
                    staleAfter: config.staleAfter,
                    offlineAfter: config.offlineAfter,
                    style: CtmsText.ui(context, 14).copyWith(color: c.muted),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            _PickupCard(route: detail?.value),
          ],
        ),
      ),
    );
  }
}

/// How often a waiting pickup is re-read, to show when the driver has seen it
/// or decided on it.
const pickupRefresh = Duration(seconds: 15);

/// "Request a pickup": a temporary pin the driver sees as a waiting student.
/// While a pin waits it is re-read every [pickupRefresh] so "Sent to driver"
/// turns into "Driver received your request" (or the driver's answer).
class _PickupCard extends ConsumerStatefulWidget {
  const _PickupCard({required this.route});

  final RouteDetail? route;

  @override
  ConsumerState<_PickupCard> createState() => _PickupCardState();
}

class _PickupCardState extends ConsumerState<_PickupCard> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(pickupRefresh, (_) {
      final pickup = ref.read(myPickupProvider).value;
      if (mounted && pickup != null && pickup.status == 'waiting') {
        ref.invalidate(myPickupProvider);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _cancel(Pickup pickup) async {
    try {
      await ref.read(studentRepositoryProvider).cancelPickup(pickup.id);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not cancel. Try again.')),
        );
      }
    } finally {
      ref.invalidate(myPickupProvider);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pickup = ref.watch(myPickupProvider).value;
    final rejected = pickup?.decision == PickupDecision.rejected;
    if (pickup != null && !rejected) {
      return PickupStatusCard(pickup: pickup, onCancel: () => _cancel(pickup));
    }
    final current = widget.route;
    final request = OutlinedButton.icon(
      onPressed: current == null
          ? null
          : () async {
              final requested = await Navigator.push<bool>(
                context,
                MaterialPageRoute(builder: (_) => PickupScreen(route: current)),
              );
              if (requested == true && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Pickup sent to the driver.')),
                );
              }
            },
      icon: const Icon(Icons.place_outlined),
      label: const Text('Request a pickup'),
    );
    if (!rejected) return request;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const PickupRejectedNote(),
        const SizedBox(height: 12),
        request,
      ],
    );
  }
}

/// The student's live map. Reads the live buses itself so the fullscreen
/// route keeps moving too, and shows the pickup action there.
class _BusMap extends ConsumerWidget {
  const _BusMap({
    required this.routeId,
    required this.unregistered,
    required this.height,
  });

  /// The approved route, null before approval.
  final String? routeId;

  /// No registration yet: every bus is shown, as before.
  final bool unregistered;
  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) => TransitMapPreview(
    key: const Key('student-map'),
    title: 'Live bus map',
    height: height,
    legend: true,
    dataBuilder: (context, ref) => studentMapData(
      colors: context.ctms,
      buses: ref
          .watch(liveBusesProvider)
          .values
          .where(
            (bus) =>
                bus.routeId == routeId || (routeId == null && unregistered),
          )
          .toList(),
      route: routeId == null
          ? null
          : ref.watch(studentRouteProvider(routeId!)).value,
      pickup: ref.watch(myPickupProvider).value,
    ),
    footerBuilder: (context, ref) => _PickupCard(
      route: routeId == null
          ? null
          : ref.watch(studentRouteProvider(routeId!)).value,
    ),
  );
}

TransitMapTone _mapTone(LiveBus bus) {
  if (bus.state == BusState.stale || bus.state == BusState.offline) {
    return TransitMapTone.stale;
  }
  return switch (bus.status) {
    'delayed' => TransitMapTone.delayed,
    'breakdown' => TransitMapTone.breakdown,
    _ => TransitMapTone.live,
  };
}

/// "On time", "Delayed · 7 min" for a live bus at [now].
String busStatusText(LiveBus bus, [DateTime? now]) =>
    statusWithDelay(bus.status, bus.delayAt(now));

/// The bus's route named the way it is driving; [route] gives the end stops.
String busRouteName(LiveBus bus, RouteDetail? route) => directionalRouteName(
  name: bus.routeName,
  direction: bus.direction,
  stops: route?.id == bus.routeId ? route?.stops : null,
);

/// Map content for a student: the visible buses, the approved route (the
/// server already limits the stops to the first and last) and the student's
/// own pickup pin while it waits.
@visibleForTesting
TransitMapData studentMapData({
  required CtmsColors colors,
  required List<LiveBus> buses,
  required RouteDetail? route,
  Pickup? pickup,
  DateTime? now,
}) => TransitMapData(
  pickups: [
    if (pickup != null &&
        pickup.status == 'waiting' &&
        pickup.decision != PickupDecision.rejected)
      TransitMapPickup(
        id: pickup.id,
        label: pickup.label ?? 'Your pickup',
        position: MapCoordinate(pickup.lat, pickup.lng),
      ),
  ],
  buses: [
    for (final bus in buses)
      TransitMapBus(
        id: bus.busId,
        label: bus.label,
        position: MapCoordinate(bus.lat, bus.lng),
        heading: bus.heading,
        tone: _mapTone(bus),
        detail: '${busRouteName(bus, route)} · ${busStatusText(bus, now)}',
      ),
  ],
  routes: route == null
      ? const []
      : [
          TransitMapRoute(
            id: route.id,
            name: route.name,
            color: colors.olive,
            points: route.polyline == null
                ? const []
                : [
                    for (final point in decodePolyline(route.polyline!))
                      MapCoordinate(point.latitude, point.longitude),
                  ],
            stops: [
              for (final stop in route.stops)
                TransitMapStop(
                  id: stop.id,
                  label: stop.name,
                  position: MapCoordinate(stop.lat, stop.lng),
                  routeId: route.id,
                ),
            ],
          ),
        ],
);

class _BusList extends StatelessWidget {
  const _BusList({required this.buses, required this.config, this.route});
  final List<LiveBus> buses;
  final AppConfig config;
  final RouteDetail? route;
  @override
  Widget build(BuildContext context) {
    if (buses.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Center(
          child: Text(
            'No bus is running on your route right now',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return MinuteTicker(builder: (context, clock) => _rows(clock.toUtc()));
  }

  Widget _rows(DateTime now) {
    return Column(
      children: buses.map((bus) {
        final state = bus.stateAt(
          now,
          staleAfter: config.staleAfter,
          offlineAfter: config.offlineAfter,
        );
        return Card(
          child: ListTile(
            leading: Icon(Icons.directions_bus, color: _stateColor(state)),
            title: Text(bus.label),
            subtitle: Text(
              '${busRouteName(bus, route)}\n${busStatusText(bus, now)}${bus.note == null ? '' : ': ${bus.note}'}',
            ),
            isThreeLine: true,
            trailing: Text(_stateText(state), textAlign: TextAlign.end),
          ),
        );
      }).toList(),
    );
  }
}

class _AnnouncementsTab extends ConsumerWidget {
  const _AnnouncementsTab();
  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(announcementsProvider)
      .when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => _RetryCard(
          label: 'Announcements could not load.',
          onRetry: () => ref.read(announcementsProvider.notifier).refresh(),
        ),
        data: (state) => RefreshIndicator(
          onRefresh: () => ref.read(announcementsProvider.notifier).refresh(),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (state.items.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 48),
                  child: Center(child: Text('No announcements yet.')),
                ),
              ...state.items.map(
                (item) => Card(
                  child: ListTile(
                    title: Text(item.title),
                    subtitle: Text('${item.body}\n${_clock(item.createdAt)}'),
                    isThreeLine: true,
                    leading: item.urgent
                        ? const Icon(
                            Icons.priority_high,
                            color: AppTheme.breakdown,
                          )
                        : const Icon(Icons.campaign_outlined),
                  ),
                ),
              ),
              if (state.hasMore)
                OutlinedButton(
                  onPressed: () =>
                      ref.read(announcementsProvider.notifier).loadMore(),
                  child: const Text('Load more'),
                ),
            ],
          ),
        ),
      );
}

class _AlertsTab extends ConsumerWidget {
  const _AlertsTab({
    required this.onEnabled,
    required this.notificationsDenied,
  });
  final ValueChanged<bool> onEnabled;
  final bool notificationsDenied;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(alertSettingsProvider);
    final alerts = ref.watch(sentAlertsProvider);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (notificationsDenied)
          const Card(
            child: ListTile(
              leading: Icon(Icons.notifications_off),
              title: Text('Notifications are blocked'),
              subtitle: Text(
                'Allow notifications in device Settings to receive nearby-bus alerts.',
              ),
            ),
          ),
        settings.when(
          loading: () => const LinearProgressIndicator(),
          error: (_, _) => _RetryCard(
            label: 'Alert settings could not load.',
            onRetry: () => ref.invalidate(alertSettingsProvider),
          ),
          data: (value) => Card(
            child: SwitchListTile(
              title: const Text('Alert me when a bus is near'),
              subtitle: const Text(
                'Uses your location to send nearby-bus alerts.',
              ),
              value: value.enabled,
              onChanged: onEnabled,
            ),
          ),
        ),
        const SizedBox(height: 16),
        const Text(
          'Recent alerts',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        alerts.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (_, _) => _RetryCard(
            label: 'Alert history could not load.',
            onRetry: () => ref.invalidate(sentAlertsProvider),
          ),
          data: (items) => items.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('No nearby-bus alerts have been sent.'),
                )
              : Column(
                  children: items
                      .map(
                        (alert) => ListTile(
                          leading: const Icon(Icons.directions_bus),
                          title: Text(alert.busLabel),
                          subtitle: Text(
                            '${alert.routeName} · ${_clock(alert.sentAt)}',
                          ),
                        ),
                      )
                      .toList(),
                ),
        ),
      ],
    );
  }
}

class _RetryCard extends StatelessWidget {
  const _RetryCard({required this.label, required this.onRetry});
  final String label;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    ),
  );
}

Color _stateColor(BusState state) => switch (state) {
  BusState.live => AppTheme.onTime,
  BusState.stopped => AppTheme.delayed,
  BusState.stale || BusState.offline => AppTheme.stale,
};
String _stateText(BusState state) => switch (state) {
  BusState.live => 'Live',
  BusState.stopped => 'Stopped',
  BusState.stale => 'Last seen',
  BusState.offline => 'Offline',
};
String _clock(DateTime time) =>
    DateFormat.yMMMd().add_jm().format(time.toLocal());
