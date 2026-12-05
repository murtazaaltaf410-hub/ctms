import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../theme.dart';

/// Whether this phone can give the app a location right now.
enum LocationAccess { ok, serviceOff, denied, deniedForever }

/// Reads location access without prompting, and the fixes for it. Lets tests
/// replace the platform plugin.
abstract interface class LocationAccessSource {
  Future<LocationAccess> check();

  /// Fires when location services are switched on or off.
  Stream<void> serviceChanges();

  Future<void> requestPermission();
  Future<void> openLocationSettings();
  Future<void> openAppSettings();
}

class GeolocatorAccessSource implements LocationAccessSource {
  const GeolocatorAccessSource();

  @override
  Future<LocationAccess> check() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      return LocationAccess.serviceOff;
    }
    return switch (await Geolocator.checkPermission()) {
      LocationPermission.denied => LocationAccess.denied,
      LocationPermission.deniedForever => LocationAccess.deniedForever,
      _ => LocationAccess.ok,
    };
  }

  @override
  Stream<void> serviceChanges() => Geolocator.getServiceStatusStream();

  @override
  Future<void> requestPermission() => Geolocator.requestPermission();

  @override
  Future<void> openLocationSettings() => Geolocator.openLocationSettings();

  @override
  Future<void> openAppSettings() => Geolocator.openAppSettings();
}

/// Replaces the plugin-backed source everywhere (widget tests set it once in
/// `flutter_test_config.dart`; the platform channels do not exist there).
@visibleForTesting
LocationAccessSource? debugLocationAccessSource;

final locationAccessSourceProvider = Provider<LocationAccessSource>(
  (ref) => debugLocationAccessSource ?? const GeolocatorAccessSource(),
);

/// Prominent warning while location is off or not allowed: the map will not
/// update until it is fixed. Re-checks when services are toggled and when the
/// app comes back from Settings. Hidden while access is fine or unknown.
class LocationBanner extends ConsumerStatefulWidget {
  const LocationBanner({super.key});

  @override
  ConsumerState<LocationBanner> createState() => _LocationBannerState();
}

class _LocationBannerState extends ConsumerState<LocationBanner>
    with WidgetsBindingObserver {
  LocationAccess? _access;
  StreamSubscription<void>? _changes;

  LocationAccessSource get _source => ref.read(locationAccessSourceProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    try {
      _changes = _source.serviceChanges().listen(
        (_) => unawaited(_check()),
        onError: (Object _) {},
      );
    } catch (_) {
      // No service stream on this platform; resume checks still work.
    }
    unawaited(_check());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _changes?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_check());
  }

  Future<void> _check() async {
    LocationAccess? access;
    try {
      access = await _source.check();
    } catch (_) {
      access = null;
    }
    if (mounted && access != _access) setState(() => _access = access);
  }

  Future<void> _fix(LocationAccess access) async {
    try {
      switch (access) {
        case LocationAccess.serviceOff:
          await _source.openLocationSettings();
        case LocationAccess.denied:
          await _source.requestPermission();
        case LocationAccess.deniedForever:
          await _source.openAppSettings();
        case LocationAccess.ok:
          break;
      }
    } catch (_) {
      // Nothing more to offer; the banner stays until access is fixed.
    }
    await _check();
  }

  @override
  Widget build(BuildContext context) {
    final access = _access;
    if (access == null || access == LocationAccess.ok) {
      return const SizedBox.shrink();
    }
    final c = context.ctms;
    final (title, action) = switch (access) {
      LocationAccess.serviceOff => ('Location is off', 'Turn on location'),
      LocationAccess.denied => ('Location is not allowed', 'Allow location'),
      _ => ('Location is blocked', 'Open settings'),
    };
    return Container(
      key: const Key('location-banner'),
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      decoration: BoxDecoration(
        color: c.breakdown.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.breakdown, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.location_off, color: c.breakdown),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: CtmsText.ui(context, 16, FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Turn on location, or the map won\'t update.',
            style: CtmsText.ui(context, 14),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              key: const Key('location-banner-action'),
              onPressed: () => _fix(access),
              child: Text(action),
            ),
          ),
        ],
      ),
    );
  }
}
