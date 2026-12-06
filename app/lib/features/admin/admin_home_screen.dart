import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/auth_controller.dart';
import '../../core/api/api_exception.dart';
import '../../core/ui/theme.dart';
import '../../core/ui/widgets/ctms_nav_bar.dart';
import '../../core/ui/widgets/ctms_rail.dart';
import '../../core/ui/widgets/state_views.dart';
import '../../realtime/live_providers.dart';
import '../../core/util/clock_format.dart';
import '../../core/util/money.dart';
import 'admin_models.dart';
import 'campus_location_screen.dart';
import 'card_scans_screen.dart';
import 'fee_admin_widgets.dart';
import 'fee_settings_screen.dart';
import 'fees_screen.dart';
import 'admin_providers.dart';
import 'bus_form_dialog.dart';
import 'driver_form_screen.dart';
import 'fleet_pulse.dart';
import 'route_map_editor.dart';
import 'schedule_form_dialog.dart';
import 'students_tab.dart';
import 'deregistrations_screen.dart';
import 'driver_detail_screen.dart';

/// Operational admin console. The live list remains useful when Maps is unavailable.
class AdminHomeScreen extends ConsumerStatefulWidget {
  const AdminHomeScreen({super.key});

  @override
  ConsumerState<AdminHomeScreen> createState() => _AdminHomeScreenState();
}

// Section indexes, in the order of [_titles] and the tablet rail.
const _liveSection = 0;
const _fleetSection = 1;
const _routesSection = 2;
const _moreSection = 6;

class _AdminHomeScreenState extends ConsumerState<AdminHomeScreen> {
  var _tab = _liveSection;
  var _fleetTab = 0;
  var _fleetRequest = 0;

  static const _railItems = [
    CtmsNavItem(
      icon: Icons.radar_outlined,
      selectedIcon: Icons.radar,
      label: 'Live fleet',
    ),
    CtmsNavItem(
      icon: Icons.directions_bus_outlined,
      selectedIcon: Icons.directions_bus,
      label: 'Fleet',
    ),
    CtmsNavItem(
      icon: Icons.route_outlined,
      selectedIcon: Icons.route,
      label: 'Routes',
    ),
    CtmsNavItem(
      icon: Icons.calendar_month_outlined,
      selectedIcon: Icons.calendar_month,
      label: 'Schedule',
    ),
    CtmsNavItem(
      icon: Icons.campaign_outlined,
      selectedIcon: Icons.campaign,
      label: 'Notices',
    ),
    CtmsNavItem(
      icon: Icons.bar_chart_outlined,
      selectedIcon: Icons.bar_chart,
      label: 'Reports',
    ),
    CtmsNavItem(
      icon: Icons.more_horiz,
      selectedIcon: Icons.more_horiz,
      label: 'More',
    ),
  ];

  // Phone: Live, Fleet, Routes, More. Schedule, notices and reports sit under More.
  static const _phoneItems = [
    CtmsNavItem(
      icon: Icons.radar_outlined,
      selectedIcon: Icons.radar,
      label: 'Live',
    ),
    CtmsNavItem(
      icon: Icons.directions_bus_outlined,
      selectedIcon: Icons.directions_bus,
      label: 'Fleet',
    ),
    CtmsNavItem(
      icon: Icons.route_outlined,
      selectedIcon: Icons.route,
      label: 'Routes',
    ),
    CtmsNavItem(
      icon: Icons.more_horiz,
      selectedIcon: Icons.more_horiz,
      label: 'More',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 600;
        final content = _section(wide);
        if (wide) {
          return Scaffold(
            body: Row(
              children: [
                CtmsRail(
                  items: _railItems,
                  selectedIndex: _tab,
                  onSelected: (index) => setState(() => _tab = index),
                  header: Text('CTMS', style: CtmsText.headline(context, 24)),
                  trailing: TextButton.icon(
                    onPressed: _signOut,
                    icon: const Icon(Icons.logout, size: 18),
                    label: const Text('Sign out'),
                  ),
                ),
                Expanded(child: content),
              ],
            ),
          );
        }
        return Scaffold(
          appBar: _tab == _liveSection ? null : _appBar(),
          // Mount only the active section. Several sections have a floating action
          // button, and keeping all of them in an IndexedStack duplicates its Hero.
          body: _tab == _liveSection ? SafeArea(child: content) : content,
          bottomNavigationBar: CtmsNavBar(
            items: _phoneItems,
            selectedIndex: _tab <= _routesSection ? _tab : 3,
            onSelected: (index) => setState(
              () => _tab = index <= _routesSection ? index : _moreSection,
            ),
          ),
        );
      },
    );
  }

  PreferredSizeWidget _appBar() => AppBar(
    title: Text(_titles[_tab]),
    actions: [
      IconButton(
        tooltip: 'Refresh',
        icon: const Icon(Icons.refresh),
        onPressed: _refresh,
      ),
      IconButton(
        tooltip: 'Sign out',
        icon: const Icon(Icons.logout),
        onPressed: _signOut,
      ),
    ],
  );

  /// Body of the current section. On wide screens non-live sections get their
  /// own title bar, since the rail replaces the page-level app bar.
  Widget _section(bool wide) {
    final body = switch (_tab) {
      _liveSection => FleetPulse(
        wide: wide,
        eyebrow: _eyebrow(),
        onOpen: _open,
        onRefresh: _refreshAsync,
        onSignOut: wide ? null : _signOut,
      ),
      _fleetSection => _FleetTab(
        key: ValueKey('fleet-$_fleetRequest'),
        initialTab: _fleetTab,
      ),
      2 => const _RoutesTab(),
      3 => const _SchedulesTab(),
      4 => const _AnnouncementsTab(),
      5 => const _ReportsTab(),
      _ => _MoreTab(onOpenSection: (tab) => setState(() => _tab = tab)),
    };
    if (!wide || _tab == _liveSection) return body;
    return Scaffold(appBar: _appBar(), body: body);
  }

  String _eyebrow() {
    final name = ref.watch(authControllerProvider).user?.name;
    return name == null || name.isEmpty ? 'Admin' : 'Admin · $name';
  }

  void _open(PulseTarget target) => setState(() {
    switch (target) {
      case PulseTarget.students:
        _tab = _fleetSection;
        _fleetTab = 2;
      case PulseTarget.buses:
        _tab = _fleetSection;
        _fleetTab = 0;
      case PulseTarget.routes:
        _tab = _routesSection;
      case PulseTarget.deregistrations:
        // Not a section: a full-screen page above the console.
        Navigator.of(context).push<void>(
          MaterialPageRoute(builder: (_) => const DeregistrationsScreen()),
        );
        return;
    }
    _fleetRequest++;
  });

  void _signOut() => ref.read(authControllerProvider.notifier).signOut();

  void _refresh() {
    refreshAdmin(ref);
    ref.read(liveBusesProvider.notifier).refetch();
  }

  Future<void> _refreshAsync() async {
    refreshAdmin(ref);
    await ref.read(liveBusesProvider.notifier).refetch();
  }
}

const _titles = [
  'Live fleet',
  'Buses, drivers & students',
  'Routes & stops',
  'Timetables',
  'Announcements',
  'Trip history',
  'Administration',
];

class _FleetTab extends ConsumerWidget {
  const _FleetTab({super.key, this.initialTab = 0});

  final int initialTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return DefaultTabController(
      length: 3,
      initialIndex: initialTab,
      child: Builder(
        builder: (tabContext) => Scaffold(
          appBar: const TabBar(
            tabs: [
              Tab(text: 'Buses'),
              Tab(text: 'Drivers'),
              Tab(text: 'Students'),
            ],
          ),
          body: TabBarView(
            children: [
              _AsyncList<AdminBus>(
                value: ref.watch(adminBusesProvider),
                empty: 'No buses yet.',
                item: (bus) => ListTile(
                  title: Text(bus.label),
                  subtitle: Text(
                    '${bus.plate}  ${bus.driverName ?? 'No driver'}\n'
                    '${bus.capacity == null ? 'Capacity not set' : '${bus.capacity} seats'}'
                    '${bus.defaultRouteId == null ? '  ·  No student route' : '  ·  Student route set'}',
                  ),
                  isThreeLine: true,
                  onTap: () => _editBus(tabContext, ref, bus),
                  trailing: Switch(
                    value: bus.active,
                    onChanged: bus.hasActiveTrip
                        ? null
                        : (active) => _run(
                            context,
                            ref,
                            () => ref.read(adminRepositoryProvider).updateBus(
                              bus.id,
                              {'active': active},
                            ),
                          ),
                  ),
                ),
              ),
              _AsyncList<AdminDriver>(
                value: ref.watch(adminDriversProvider),
                empty: 'No drivers yet.',
                item: (driver) => ListTile(
                  key: Key('driver-${driver.id}'),
                  title: Row(
                    children: [
                      Flexible(child: Text(driver.name)),
                      if (driver.locked) ...[
                        const SizedBox(width: 8),
                        const Chip(
                          key: Key('locked-chip'),
                          label: Text('Locked'),
                          visualDensity: VisualDensity.compact,
                          avatar: Icon(Icons.lock_outline, size: 16),
                        ),
                      ],
                    ],
                  ),
                  subtitle: Text(
                    '${driver.contactLine}\n'
                    '${driver.busLabel ?? 'Unassigned'}'
                    '${driver.mustChangePassword ? '  (temporary password)' : ''}',
                  ),
                  isThreeLine: true,
                  onTap: () => Navigator.of(tabContext).push<void>(
                    MaterialPageRoute(
                      builder: (_) => DriverDetailScreen(driver: driver),
                    ),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      PopupMenuButton<String>(
                        key: Key('driver-menu-${driver.id}'),
                        onSelected: (choice) {
                          if (choice == 'edit') {
                            _editDriver(tabContext, ref, driver);
                          } else if (choice == 'bus') {
                            _assignDriverBus(tabContext, ref, driver);
                          } else if (choice == 'routes') {
                            _assignDriverRoutes(tabContext, ref, driver);
                          } else {
                            _resetDriverPassword(tabContext, ref, driver);
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'edit', child: Text('Edit')),
                          PopupMenuItem(
                            value: 'bus',
                            child: Text('Assign bus'),
                          ),
                          PopupMenuItem(
                            value: 'routes',
                            child: Text('Assign routes'),
                          ),
                          PopupMenuItem(
                            value: 'reset',
                            child: Text('Reset password'),
                          ),
                        ],
                      ),
                      Switch(
                        value: driver.active,
                        onChanged: (active) => _run(
                          context,
                          ref,
                          () => ref.read(adminRepositoryProvider).updateDriver(
                            driver.id,
                            {'active': active},
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const StudentsTab(),
            ],
          ),
          floatingActionButton: ListenableBuilder(
            listenable: DefaultTabController.of(tabContext),
            builder: (_, _) => DefaultTabController.of(tabContext).index == 2
                ? const SizedBox.shrink()
                : FloatingActionButton.extended(
                    onPressed: () => _fleetForm(tabContext, ref),
                    icon: const Icon(Icons.add),
                    label: const Text('Add'),
                  ),
          ),
        ),
      ),
    );
  }
}

class _RoutesTab extends ConsumerWidget {
  const _RoutesTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: _AsyncList<AdminRoute>(
        value: ref.watch(adminRoutesProvider),
        empty: 'Create a route, then add its ordered stops.',
        item: (route) => Card(
          child: ListTile(
            title: Text(route.name),
            // `active` is the admin on/off toggle; `status` is only whether
            // the road line is ready ('draft' until directions succeed).
            subtitle: Text(
              '${route.stopCount} stops  •  ${route.active ? 'active' : 'inactive'}'
              '${route.status == 'draft' ? '  •  draft' : ''}'
              '${route.monthlyFeePaise == null ? '' : '  •  ${formatPaise(route.monthlyFeePaise!)}/month'}'
              '${route.polylineError == null ? '' : '\nDraft error: ${route.polylineError}'}'
              '${route.warning == null ? '' : '\n${route.warning}'}',
            ),
            isThreeLine: route.polylineError != null || route.warning != null,
            leading: Icon(
              route.status == 'draft'
                  ? Icons.warning_amber_outlined
                  : route.active
                  ? Icons.route
                  : Icons.block_outlined,
            ),
            trailing: route.status == 'draft'
                ? IconButton(
                    tooltip: 'Retry directions',
                    icon: const Icon(Icons.refresh),
                    onPressed: () => _run(
                      context,
                      ref,
                      () => ref
                          .read(adminRepositoryProvider)
                          .retryRoute(route.id),
                    ),
                  )
                : Switch(
                    value: route.active,
                    onChanged: (active) => _run(
                      context,
                      ref,
                      () => ref.read(adminRepositoryProvider).updateRoute(
                        route.id,
                        {'active': active},
                      ),
                    ),
                  ),
            onTap: () => _routeDetail(context, ref, route),
          ),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _routeForm(context, ref),
        icon: const Icon(Icons.add),
        label: const Text('Route'),
      ),
    );
  }
}

class _SchedulesTab extends ConsumerWidget {
  const _SchedulesTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final routeValue = ref.watch(adminRoutesProvider);
    final routes = routeValue.when(
      data: (items) => items,
      loading: () => const <AdminRoute>[],
      error: (_, _) => const <AdminRoute>[],
    );

    return Scaffold(
      body: _AsyncList<AdminSchedule>(
        value: ref.watch(adminSchedulesProvider),
        empty: 'No timetable slots. Drivers can still start ad hoc trips.',
        item: (schedule) {
          AdminRoute? route;
          for (final candidate in routes) {
            if (candidate.id == schedule.routeId) {
              route = candidate;
              break;
            }
          }
          return ListTile(
            title: Text(
              '${route?.name ?? 'Unknown route'} • ${schedule.departureTime} • ${schedule.direction.label}',
            ),
            subtitle: Text(_days(schedule.days)),
            trailing: Switch(
              value: schedule.active,
              onChanged: (active) => _run(
                context,
                ref,
                () => ref.read(adminRepositoryProvider).updateSchedule(
                  schedule.id,
                  {'active': active},
                ),
              ),
            ),
          );
        },
      ),
      // Always enabled: when no slot can be added yet, the tap says why.
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('schedule-fab'),
        onPressed: () => _scheduleForm(context, ref, routeValue),
        icon: const Icon(Icons.add),
        label: const Text('Slot'),
      ),
    );
  }
}

class _AnnouncementsTab extends ConsumerWidget {
  const _AnnouncementsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: _AsyncList<AdminAnnouncement>(
        value: ref.watch(adminAnnouncementsProvider),
        empty: 'No announcements.',
        item: (announcement) => ListTile(
          leading: Icon(
            announcement.urgent ? Icons.priority_high : Icons.campaign_outlined,
          ),
          title: Text(announcement.title),
          subtitle: Text(
            announcement.body,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => _announcementForm(context, ref, existing: announcement),
          trailing: IconButton(
            tooltip: 'Delete',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _confirm(
              context,
              'Delete announcement?',
              () => _run(
                context,
                ref,
                () => ref
                    .read(adminRepositoryProvider)
                    .deleteAnnouncement(announcement.id),
              ),
            ),
          ),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _announcementForm(context, ref),
        icon: const Icon(Icons.add),
        label: const Text('Announce'),
      ),
    );
  }
}

class _ReportsTab extends ConsumerWidget {
  const _ReportsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: _AsyncList<TripReport>(
        value: ref.watch(adminTripsProvider),
        empty: 'No trips match this report.',
        item: (trip) => ListTile(
          title: Text('${trip.busLabel} • ${trip.routeName}'),
          subtitle: Text(tripSubtitle(trip)),
          isThreeLine: true,
          onTap: () => _showTripPath(context, ref, trip),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _exportTrips(context, ref),
        icon: const Icon(Icons.download),
        label: const Text('CSV'),
      ),
    );
  }
}

/// Trip history row text: driver, direction, times, distance and how it ended.
String tripSubtitle(TripReport trip) =>
    '${trip.driverName} • ${trip.direction.label}\n'
    '${tripTimesText(trip)}\n'
    '${trip.distanceM.toStringAsFixed(0)} m • ${trip.status} • '
    '${trip.closedByLabel ?? 'Active'}';

String tripTimesText(TripReport trip) {
  String at(DateTime? time) => time == null ? '-' : formatClock(time);
  return 'Started ${at(trip.startedAt)} • Moved ${at(trip.movedAt)} • '
      'Arrived ${at(trip.arrivedAt)}';
}

class _MoreTab extends ConsumerWidget {
  const _MoreTab({required this.onOpenSection});

  final ValueChanged<int> onOpenSection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListView(
      children: [
        ListTile(
          key: const Key('more-schedule'),
          leading: const Icon(Icons.calendar_month_outlined),
          title: const Text('Schedule'),
          subtitle: const Text('Timetable slots'),
          onTap: () => onOpenSection(3),
        ),
        ListTile(
          key: const Key('more-notices'),
          leading: const Icon(Icons.campaign_outlined),
          title: const Text('Announcements'),
          subtitle: const Text('Notices to students and drivers'),
          onTap: () => onOpenSection(4),
        ),
        ListTile(
          key: const Key('more-reports'),
          leading: const Icon(Icons.bar_chart_outlined),
          title: const Text('Reports'),
          subtitle: const Text('Trip history and CSV export'),
          onTap: () => onOpenSection(5),
        ),
        ListTile(
          key: const Key('more-deregistrations'),
          leading: const Icon(Icons.person_remove_outlined),
          title: const Text('Deregistration requests'),
          subtitle: const Text('Students asking to delete their account'),
          trailing: ref
              .watch(adminDeregistrationsProvider)
              .maybeWhen(
                data: (items) => items.isEmpty
                    ? null
                    : Badge(
                        key: const Key('more-deregistrations-count'),
                        label: Text('${items.length}'),
                      ),
                orElse: () => null,
              ),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(builder: (_) => const DeregistrationsScreen()),
          ),
        ),
        const Divider(),
        ListTile(
          key: const Key('more-fees'),
          leading: const Icon(Icons.currency_rupee),
          title: const Text('Transport fees'),
          subtitle: const Text('Dues, cash, waivers and refunds by month'),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(builder: (_) => const AdminFeesScreen()),
          ),
        ),
        ListTile(
          key: const Key('more-card-scans'),
          leading: const Icon(Icons.qr_code_scanner),
          title: const Text('Card scans'),
          subtitle: const Text('Boarding log of scanned bus cards'),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(builder: (_) => const CardScansScreen()),
          ),
        ),
        ListTile(
          key: const Key('more-fee-settings'),
          leading: const Icon(Icons.tune),
          title: const Text('Fee settings'),
          subtitle: ref
              .watch(adminSettingsProvider)
              .maybeWhen(
                data: (settings) => Text(
                  settings.fees.paymentsEnabled
                      ? 'Payments on · due day ${settings.fees.dueDay}'
                      : 'Payments off',
                ),
                orElse: () => const Text('Payments, due day and grace'),
              ),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(builder: (_) => const FeeSettingsScreen()),
          ),
        ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.admin_panel_settings_outlined),
          title: const Text('Administrators'),
          subtitle: const Text('Add or remove administration access'),
          onTap: () => _adminsDialog(context, ref),
        ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.pin_drop_outlined),
          title: const Text('Campus location'),
          subtitle: ref
              .watch(adminSettingsProvider)
              .maybeWhen(
                data: (settings) => Text(
                  settings.hasCampusPoint
                      ? 'Arrival geofence on · ${settings.campusRadiusM.round()} m'
                      : 'Not set · trips end by the driver or the timeout',
                ),
                orElse: () => const Text('Arrival geofence'),
              ),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const CampusLocationScreen(),
            ),
          ),
        ),
        const Divider(),
        ref
            .watch(adminAlertRadiusProvider)
            .when(
              data: (radius) => ListTile(
                leading: const Icon(Icons.radar),
                title: const Text('Student alert radius'),
                subtitle: Text('${radius.toStringAsFixed(0)} metres'),
                onTap: () => _radiusDialog(context, ref, radius),
              ),
              loading: () => const ListTile(title: Text('Loading settings...')),
              error: (_, _) =>
                  const ListTile(title: Text('Settings unavailable')),
            ),
      ],
    );
  }
}

class _AsyncList<T> extends StatelessWidget {
  const _AsyncList({
    required this.value,
    required this.empty,
    required this.item,
  });

  final AsyncValue<List<T>> value;
  final String empty;
  final Widget Function(T) item;

  @override
  Widget build(BuildContext context) {
    return value.when(
      // Keep the list on screen while it reloads after an edit (no spinner flash).
      skipLoadingOnReload: true,
      data: (items) {
        if (items.isEmpty) {
          return EmptyView(title: empty);
        }
        return RefreshIndicator(
          onRefresh: () async {},
          child: ListView.separated(
            padding: const EdgeInsets.all(8),
            itemCount: items.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, index) => item(items[index]),
          ),
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, _) => ErrorView(error: error),
    );
  }
}

Future<void> _run(
  BuildContext context,
  WidgetRef ref,
  Future<void> Function() action, {
  void Function()? refresh,
}) async {
  try {
    await action();
  } catch (error) {
    if (context.mounted) {
      _error(context, error);
    }
  } finally {
    // A stop edit only changes routes; avoid re-fetching every admin list.
    if (refresh != null) {
      refresh();
    } else {
      refreshAdmin(ref);
    }
  }
}

void _error(BuildContext context, Object error) {
  final message = error is ApiException
      ? error.userMessage
      : 'Something went wrong. Please try again.';
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

Future<void> _confirm(
  BuildContext context,
  String text,
  Future<void> Function() action,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(text),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Confirm'),
        ),
      ],
    ),
  );
  if (confirmed == true) {
    await action();
  }
}

String _days(List<int> days) {
  const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return days.map((day) => names[day - 1]).join(', ');
}

Future<void> _fleetForm(BuildContext context, WidgetRef ref) async {
  final isBus = DefaultTabController.of(context).index == 0;
  if (!isBus) {
    await _createDriver(context, ref);
    return;
  }
  final routes = await ref.read(adminRoutesProvider.future);
  final drivers = await _driverChoices(ref);
  if (!context.mounted) return;
  final bus = await showDialog<BusFormResult>(
    context: context,
    builder: (_) => BusFormDialog(routes: routes, drivers: drivers),
  );
  if (bus == null || !context.mounted) return;
  await _run(context, ref, () async {
    final repository = ref.read(adminRepositoryProvider);
    final busId = await repository.createBus(
      label: bus.label,
      plate: bus.plate,
      routeId: bus.routeId,
      capacity: bus.capacity,
    );
    if (bus.driverId != null) {
      await repository.updateDriver(bus.driverId!, {'bus_id': busId});
    }
  });
}

Future<void> _editBus(BuildContext context, WidgetRef ref, AdminBus bus) async {
  final routes = await ref.read(adminRoutesProvider.future);
  final drivers = await _driverChoices(ref);
  if (!context.mounted) return;
  final edited = await showDialog<BusFormResult>(
    context: context,
    builder: (_) => BusFormDialog(bus: bus, routes: routes, drivers: drivers),
  );
  if (edited == null || !context.mounted) return;
  await _run(context, ref, () async {
    final repository = ref.read(adminRepositoryProvider);
    await repository.updateBus(bus.id, edited.toPatch());
    if (edited.driverId == bus.driverId) return;
    // Linking the new driver replaces the old one; only "No driver" needs
    // the old driver unlinked explicitly.
    if (edited.driverId != null) {
      await repository.updateDriver(edited.driverId!, {'bus_id': bus.id});
    } else {
      await repository.updateDriver(bus.driverId!, {'bus_id': null});
    }
  });
}

/// Drivers for the bus form; empty when the list cannot load.
Future<List<AdminDriver>> _driverChoices(WidgetRef ref) async {
  try {
    return await ref.read(adminDriversProvider.future);
  } catch (_) {
    return const [];
  }
}

Future<void> _createDriver(BuildContext context, WidgetRef ref) async {
  final buses = await busChoices(ref);
  if (!context.mounted) return;
  final input = await Navigator.push<AdminDriverInput>(
    context,
    MaterialPageRoute(builder: (_) => DriverFormScreen(buses: buses)),
  );
  if (input == null || !context.mounted) return;
  String? password;
  await _run(context, ref, () async {
    password = await ref.read(adminRepositoryProvider).createDriver(input);
  });
  if (password != null && context.mounted) {
    await showTemporaryPassword(
      context,
      driverName: input.name,
      password: password!,
    );
  }
}

Future<void> _editDriver(
  BuildContext context,
  WidgetRef ref,
  AdminDriver driver,
) async {
  final buses = await busChoices(ref);
  if (!context.mounted) return;
  final input = await Navigator.push<AdminDriverInput>(
    context,
    MaterialPageRoute(
      builder: (_) => DriverFormScreen(driver: driver, buses: buses),
    ),
  );
  if (input == null || !context.mounted) return;
  await _run(
    context,
    ref,
    () => ref
        .read(adminRepositoryProvider)
        .updateDriver(driver.id, input.toJson()),
  );
}

/// Quick "Assign bus" from the driver list menu.
Future<void> _assignDriverBus(
  BuildContext context,
  WidgetRef ref,
  AdminDriver driver,
) async {
  if (!driver.active) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Switch the driver on before assigning a bus.'),
      ),
    );
    return;
  }
  final buses = (await busChoices(ref)).where((bus) => bus.active).toList();
  if (!context.mounted) return;
  // The dialog returns a one-element list so "No bus" (null) differs from
  // dismissing the dialog.
  final picked = await showDialog<List<String?>>(
    context: context,
    builder: (dialogContext) => SimpleDialog(
      title: Text('Bus for ${driver.name}'),
      children: [
        if (buses.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: Text('No active buses. Add a bus on the Buses tab first.'),
          ),
        for (final bus in buses)
          ListTile(
            key: Key('assign-bus-${bus.id}'),
            leading: Icon(
              bus.id == driver.busId
                  ? Icons.check_circle
                  : Icons.directions_bus_outlined,
            ),
            onTap: () => Navigator.pop(dialogContext, [bus.id]),
            title: Text('${bus.label} · ${bus.plate}'),
            subtitle: bus.driverId != null && bus.driverId != driver.id
                ? Text('Replaces ${bus.driverName ?? 'its driver'}')
                : null,
          ),
        if (driver.busId != null)
          ListTile(
            key: const Key('assign-bus-none'),
            leading: const Icon(Icons.link_off),
            onTap: () => Navigator.pop(dialogContext, [null]),
            title: const Text('No bus'),
          ),
      ],
    ),
  );
  if (picked == null || picked.single == driver.busId || !context.mounted) {
    return;
  }
  await _run(
    context,
    ref,
    () => ref.read(adminRepositoryProvider).updateDriver(driver.id, {
      'bus_id': picked.single,
    }),
  );
}

Future<void> _assignDriverRoutes(
  BuildContext context,
  WidgetRef ref,
  AdminDriver driver,
) async {
  final routes = await ref.read(adminRoutesProvider.future);
  final assigned = await ref
      .read(adminRepositoryProvider)
      .driverRouteIds(driver.id);
  if (!context.mounted) return;
  final selected = await showDialog<List<String>>(
    context: context,
    builder: (dialogContext) => _DriverRoutesDialog(
      routes: routes
          .where((route) => route.active && route.status == 'active')
          .toList(),
      initialRouteIds: assigned.toSet(),
    ),
  );
  if (selected == null || !context.mounted) return;
  await _run(
    context,
    ref,
    () => ref
        .read(adminRepositoryProvider)
        .replaceDriverRoutes(driver.id, selected),
  );
}

class _DriverRoutesDialog extends StatefulWidget {
  const _DriverRoutesDialog({
    required this.routes,
    required this.initialRouteIds,
  });

  final List<AdminRoute> routes;
  final Set<String> initialRouteIds;

  @override
  State<_DriverRoutesDialog> createState() => _DriverRoutesDialogState();
}

class _DriverRoutesDialogState extends State<_DriverRoutesDialog> {
  late final Set<String> _selected = {...widget.initialRouteIds};

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Assigned routes'),
    content: SizedBox(
      width: double.maxFinite,
      child: widget.routes.isEmpty
          ? const Text('No active routes are available.')
          : ListView(
              shrinkWrap: true,
              children: [
                for (final route in widget.routes)
                  CheckboxListTile(
                    value: _selected.contains(route.id),
                    title: Text(route.name),
                    onChanged: (checked) => setState(() {
                      if (checked ?? false) {
                        _selected.add(route.id);
                      } else {
                        _selected.remove(route.id);
                      }
                    }),
                  ),
              ],
            ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _selected.toList()..sort()),
        child: const Text('Save'),
      ),
    ],
  );
}

Future<void> _resetDriverPassword(
  BuildContext context,
  WidgetRef ref,
  AdminDriver driver,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('Reset password for ${driver.name}?'),
      content: const Text(
        'The driver is signed out everywhere and must choose a new password '
        'at the next sign-in.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('confirm-reset'),
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Reset'),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return;
  String? password;
  await _run(context, ref, () async {
    password = await ref
        .read(adminRepositoryProvider)
        .resetDriverPassword(driver.id);
  });
  if (password != null && context.mounted) {
    await showTemporaryPassword(
      context,
      driverName: driver.name,
      password: password!,
    );
  }
}

Future<void> _routeForm(BuildContext context, WidgetRef ref) async {
  final draft = await Navigator.push<RouteDraft>(
    context,
    MaterialPageRoute(
      builder: (_) => const RouteMapEditor(
        title: 'Create route',
        askName: true,
        routeSearch: true,
        minStops: 2,
      ),
    ),
  );
  if (draft == null || !context.mounted) {
    return;
  }
  await _run(
    context,
    ref,
    () => ref
        .read(adminRepositoryProvider)
        .createRoute(
          name: draft.name,
          stops: [
            for (final stop in draft.stops)
              {
                'name': stop.name,
                'lat': stop.position.latitude,
                'lng': stop.position.longitude,
              },
          ],
          guidePolyline: draft.guidePolyline,
          monthlyFeePaise: draft.monthlyFeePaise,
        ),
  );
}

Future<void> _routeDetail(
  BuildContext context,
  WidgetRef ref,
  AdminRoute route,
) async {
  try {
    final detail = await ref.read(adminRepositoryProvider).route(route.id);
    if (!context.mounted) {
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(detail.name, style: Theme.of(sheetContext).textTheme.titleLarge),
          if (detail.warning != null)
            Text(
              detail.warning!,
              style: TextStyle(color: Theme.of(sheetContext).colorScheme.error),
            ),
          ListTile(
            key: const Key('route-fee-tile'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.currency_rupee),
            title: const Text('Monthly fee'),
            subtitle: Text(
              detail.monthlyFeePaise == null
                  ? 'No fee'
                  : formatPaise(detail.monthlyFeePaise!),
            ),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () async {
              final picked = await showDialog<({int? fee})>(
                context: sheetContext,
                builder: (_) =>
                    RouteFeeDialog(currentPaise: detail.monthlyFeePaise),
              );
              if (picked == null || !context.mounted) {
                return;
              }
              if (sheetContext.mounted) {
                Navigator.pop(sheetContext);
              }
              await _run(
                context,
                ref,
                () => ref
                    .read(adminRepositoryProvider)
                    .setRouteFee(route.id, picked.fee),
                refresh: () => ref.invalidate(adminRoutesProvider),
              );
            },
          ),
          ...detail.stops.map(
            (stop) => ListTile(
              leading: Text('${stop.sequence}'),
              title: Text(stop.name),
              onTap: () async {
                final name = await _askStopName(sheetContext, stop.name);
                if (name == null || !context.mounted) {
                  return;
                }
                if (sheetContext.mounted) {
                  Navigator.pop(sheetContext);
                }
                await _run(
                  context,
                  ref,
                  () => ref.read(adminRepositoryProvider).updateStop(stop.id, {
                    'name': name,
                  }),
                  refresh: () => ref.invalidate(adminRoutesProvider),
                );
              },
              subtitle: Text(
                '${stop.lat.toStringAsFixed(5)}, ${stop.lng.toStringAsFixed(5)}',
              ),
              trailing: IconButton(
                tooltip: 'Remove stop',
                icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  Navigator.pop(sheetContext);
                  await _run(
                    context,
                    ref,
                    () => ref.read(adminRepositoryProvider).updateStop(
                      stop.id,
                      {'active': false},
                    ),
                  );
                },
              ),
            ),
          ),
          OutlinedButton.icon(
            onPressed: () {
              Navigator.pop(sheetContext);
              _addStop(context, ref, route.id, detail.stops);
            },
            icon: const Icon(Icons.add_location_alt_outlined),
            label: const Text('Add stop'),
          ),
        ],
      ),
    );
  } catch (error) {
    if (context.mounted) {
      _error(context, error);
    }
  }
}

Future<String?> _askStopName(BuildContext context, String current) async {
  final name = await showDialog<String>(
    context: context,
    builder: (_) => _RenameStopDialog(current: current),
  );
  return name == null || name.isEmpty || name == current ? null : name;
}

/// Owns its [TextEditingController] so it is disposed only after the dialog's
/// exit animation has finished (disposing it right after `showDialog` returns
/// throws "used after being disposed" while the field is still on screen).
class _RenameStopDialog extends StatefulWidget {
  const _RenameStopDialog({required this.current});

  final String current;

  @override
  State<_RenameStopDialog> createState() => _RenameStopDialogState();
}

class _RenameStopDialogState extends State<_RenameStopDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.current,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Rename stop'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

Future<void> _addStop(
  BuildContext context,
  WidgetRef ref,
  String routeId,
  List<AdminStop> existing,
) async {
  final draft = await Navigator.push<RouteDraft>(
    context,
    MaterialPageRoute(
      builder: (_) =>
          RouteMapEditor(title: 'Add stops', existingStops: existing),
    ),
  );
  if (draft == null || !context.mounted) {
    return;
  }
  await _run(context, ref, () async {
    for (final stop in draft.stops) {
      await ref.read(adminRepositoryProvider).addStop(routeId, {
        'name': stop.name,
        'lat': stop.position.latitude,
        'lng': stop.position.longitude,
      });
    }
  });
}

Future<void> _scheduleForm(
  BuildContext context,
  WidgetRef ref,
  AsyncValue<List<AdminRoute>> routeValue,
) async {
  void tell(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  if (routeValue.isLoading && !routeValue.hasValue) {
    tell('Routes are still loading. Try again in a moment.');
    return;
  }
  if (routeValue.hasError && !routeValue.hasValue) {
    tell('Could not load routes. Pull down to refresh, then try again.');
    return;
  }
  final activeRoutes = (routeValue.value ?? const <AdminRoute>[])
      .where((route) => route.active)
      .toList();
  if (activeRoutes.isEmpty) {
    tell('Add a route and switch it on (Routes) before adding a slot.');
    return;
  }
  final added = await showDialog<bool>(
    context: context,
    builder: (_) => ScheduleFormDialog(routes: activeRoutes),
  );
  if (added == true) ref.invalidate(adminSchedulesProvider);
}

Future<void> _announcementForm(
  BuildContext context,
  WidgetRef ref, {
  AdminAnnouncement? existing,
}) async {
  final title = TextEditingController(text: existing?.title);
  final body = TextEditingController(text: existing?.body);
  var urgent = existing?.urgent ?? false;
  var push = false;

  await showDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        title: Text(
          existing == null ? 'New announcement' : 'Edit announcement',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: title,
              decoration: const InputDecoration(labelText: 'Title'),
            ),
            TextField(
              controller: body,
              minLines: 3,
              maxLines: 5,
              decoration: const InputDecoration(labelText: 'Message'),
            ),
            SwitchListTile(
              value: urgent,
              onChanged: (value) => setDialogState(() => urgent = value),
              title: const Text('Urgent'),
            ),
            if (existing == null)
              SwitchListTile(
                value: push,
                onChanged: (value) => setDialogState(() => push = value),
                title: const Text('Send push notification'),
              ),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () async {
              if (title.text.trim().isEmpty) {
                return;
              }
              Navigator.pop(dialogContext);
              await _run(
                context,
                ref,
                () => existing == null
                    ? ref
                          .read(adminRepositoryProvider)
                          .createAnnouncement(
                            title: title.text.trim(),
                            body: body.text.trim(),
                            urgent: urgent,
                            push: push,
                          )
                    : ref.read(adminRepositoryProvider).updateAnnouncement(
                        existing.id,
                        {
                          'title': title.text.trim(),
                          'body': body.text.trim(),
                          'urgent': urgent,
                        },
                      ),
              );
            },
            child: Text(existing == null ? 'Publish' : 'Save'),
          ),
        ],
      ),
    ),
  );
}

Future<void> _adminsDialog(BuildContext context, WidgetRef ref) async {
  final email = TextEditingController();

  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) {
      final accounts = ref.watch(adminAccountsProvider);
      return accounts.when(
        data: (items) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Administrators',
              style: Theme.of(sheetContext).textTheme.titleLarge,
            ),
            ...items.map(
              (account) => ListTile(
                title: Text(account.email),
                subtitle: Text(
                  account.seed
                      ? 'Configured by the server'
                      : account.signedIn
                      ? 'Signed in'
                      : 'Invitation pending',
                ),
                trailing: account.id == null || account.seed
                    ? null
                    : IconButton(
                        tooltip: 'Remove admin',
                        icon: const Icon(Icons.person_remove_outlined),
                        onPressed: () => _confirm(
                          sheetContext,
                          'Remove ${account.email}?',
                          () => _run(
                            context,
                            ref,
                            () => ref
                                .read(adminRepositoryProvider)
                                .removeAdmin(account.id!),
                          ),
                        ),
                      ),
              ),
            ),
            TextField(
              controller: email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Admin email'),
            ),
            FilledButton(
              onPressed: () async {
                if (!email.text.contains('@')) {
                  return;
                }
                Navigator.pop(sheetContext);
                await _run(
                  context,
                  ref,
                  () => ref
                      .read(adminRepositoryProvider)
                      .addAdmin(email.text.trim()),
                );
              },
              child: const Text('Add administrator'),
            ),
          ],
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ErrorView(error: error),
      );
    },
  );
}

Future<void> _radiusDialog(
  BuildContext context,
  WidgetRef ref,
  double radius,
) async {
  final value = TextEditingController(text: radius.toStringAsFixed(0));

  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Student alert radius'),
      content: TextField(
        controller: value,
        keyboardType: TextInputType.number,
        decoration: const InputDecoration(labelText: 'Metres'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () async {
            final metres = double.tryParse(value.text);
            if (metres == null) {
              return;
            }
            Navigator.pop(dialogContext);
            await _run(
              context,
              ref,
              () => ref.read(adminRepositoryProvider).setAlertRadius(metres),
            );
          },
          child: const Text('Save'),
        ),
      ],
    ),
  );
}

Future<void> _showTripPath(
  BuildContext context,
  WidgetRef ref,
  TripReport trip,
) async {
  try {
    final path = await ref.read(adminRepositoryProvider).tripPath(trip.id);
    if (context.mounted) {
      _pathDialog(context, trip, path);
    }
  } catch (error) {
    if (context.mounted) {
      _error(context, error);
    }
  }
}

Future<void> _exportTrips(BuildContext context, WidgetRef ref) async {
  try {
    final csv = await ref.read(adminRepositoryProvider).tripsCsv();
    if (context.mounted) {
      _csvDialog(context, csv);
    }
  } catch (error) {
    if (context.mounted) {
      _error(context, error);
    }
  }
}

void _pathDialog(BuildContext context, TripReport trip, TripPath path) {
  showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('${trip.busLabel} path'),
      content: Text(
        path.points.isEmpty
            ? 'No recorded GPS positions.'
            : '${path.points.length} ordered positions\n'
                  'First: ${path.points.first.recordedAt.toLocal()}\n'
                  'Last: ${path.points.last.recordedAt.toLocal()}\n'
                  'Distance: ${trip.distanceM.toStringAsFixed(0)} m\n'
                  '${trip.direction.label} • ${trip.closedByLabel ?? 'Active'}\n'
                  '${tripTimesText(trip)}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

void _csvDialog(BuildContext context, String csv) {
  showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('CSV export ready'),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: SelectableText(csv.isEmpty ? 'No trip rows.' : csv),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}
