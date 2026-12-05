import 'dart:async';

import 'package:ctms/core/ui/widgets/location_banner.dart';

/// Runs before every test file. Location platform channels do not exist in
/// widget tests, so the location banner reads a fake that reports "ok" unless
/// a test overrides `locationAccessSourceProvider`.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  debugLocationAccessSource = FakeLocationAccess();
  await testMain();
}

class FakeLocationAccess implements LocationAccessSource {
  FakeLocationAccess([this.access = LocationAccess.ok]);

  LocationAccess access;
  final changes = StreamController<void>.broadcast();
  final calls = <String>[];

  @override
  Future<LocationAccess> check() async => access;

  @override
  Stream<void> serviceChanges() => changes.stream;

  @override
  Future<void> requestPermission() async => calls.add('request');

  @override
  Future<void> openLocationSettings() async => calls.add('location-settings');

  @override
  Future<void> openAppSettings() async => calls.add('app-settings');
}
