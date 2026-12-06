import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../core/api/api_client.dart';
import '../../core/api/api_exception.dart';
import '../../core/models/fees.dart';
import '../../core/models/json.dart';
import '../../core/models/registration.dart';
import '../../core/models/trip.dart';
import 'admin_models.dart';

/// Admin-only HTTP boundary. All paths are relative to `/api/v1`.
class AdminRepository {
  const AdminRepository(this._api);
  final ApiClient _api;

  Future<List<T>> _page<T>(
    String path,
    T Function(Json) fromJson, {
    Map<String, dynamic>? query,
  }) async {
    final body = await _api.get(path, query: query) as Json;
    return (body['items'] as List).map((e) => fromJson(e as Json)).toList();
  }

  Future<List<AdminBus>> buses() => _page('admin/buses', AdminBus.fromJson);
  Future<List<AdminDriver>> drivers() =>
      _page('admin/drivers', AdminDriver.fromJson);
  Future<List<AdminRoute>> routes() =>
      _page('admin/routes', AdminRoute.fromJson);
  Future<AdminRoute> route(String id) async =>
      AdminRoute.fromJson(await _api.get('admin/routes/$id') as Json);
  Future<List<AdminSchedule>> schedules() =>
      _page('admin/schedules', AdminSchedule.fromJson);
  Future<List<AdminAnnouncement>> announcements() =>
      _page('announcements', AdminAnnouncement.fromJson);
  Future<List<AdminAccount>> admins() =>
      _page('admin/admins', AdminAccount.fromJson);
  Future<List<TripReport>> trips({String? busId}) =>
      _page('admin/trips', TripReport.fromJson, query: {'bus_id': ?busId});
  Future<TripPath> tripPath(String id) async =>
      TripPath.fromJson(await _api.get('admin/trips/$id/path') as Json);
  Future<double> alertRadius() async => (await settings()).alertRadiusM;
  Future<CampusSettings> settings() async =>
      CampusSettings.fromJson(await _api.get('admin/settings') as Json);
  Future<CampusSettings> updateSettings(Map<String, dynamic> changes) async =>
      CampusSettings.fromJson(
        await _api.put('admin/settings', body: changes) as Json,
      );

  /// Returns the new bus id.
  Future<String> createBus({
    required String label,
    required String plate,
    String? routeId,
    int? capacity,
  }) async {
    final body = await _api.post(
      'admin/buses',
      body: {
        'label': label,
        'plate': plate,
        'active': true,
        'default_route_id': ?routeId,
        'capacity': ?capacity,
      },
    ) as Json;
    return body['id'] as String;
  }

  Future<void> updateBus(String id, Map<String, dynamic> changes) =>
      _api.patch('admin/buses/$id', body: changes);

  // --- students (ADR-10) ---------------------------------------------------
  Future<CursorPage<AdminStudent>> students({
    RegistrationStatus? status,
    String? routeId,
    String? busId,
    String? query,
    String? cursor,
    int limit = 50,
  }) async => CursorPage.fromJson(
    await _api.get(
      'admin/students',
      query: {
        'limit': limit,
        'status': ?status?.name,
        'route_id': ?routeId,
        'bus_id': ?busId,
        'q': ?((query ?? '').trim().isEmpty ? null : query!.trim()),
        'cursor': ?cursor,
      },
    ) as Json,
    AdminStudent.fromJson,
  );

  Future<StudentSummary> studentSummary() async =>
      StudentSummary.fromJson(await _api.get('admin/students/summary') as Json);

  /// `GET /admin/students/{id}`: the row plus address and deregistration.
  Future<AdminStudent> student(String id) async =>
      AdminStudent.fromJson(await _api.get('admin/students/$id') as Json);

  /// With [busId] the manual path; without it the server auto-assigns a bus.
  Future<AdminStudent> approveStudent(String id, [String? busId]) async =>
      AdminStudent.fromJson(
        await _api.post('admin/students/$id/approve', body: {'bus_id': ?busId})
            as Json,
      );

  Future<AdminStudent> reassignStudent(String id, String busId) async =>
      AdminStudent.fromJson(
        await _api.post('admin/students/$id/reassign', body: {'bus_id': busId})
            as Json,
      );

  Future<AdminStudent> rejectStudent(String id, String note) async =>
      AdminStudent.fromJson(
        await _api.post('admin/students/$id/reject', body: {'note': note})
            as Json,
      );

  // --- deregistration requests (V1.3) ---------------------------------------
  Future<List<AdminDeregistration>> deregistrations({
    String status = 'pending',
  }) => _page(
    'admin/deregistrations',
    AdminDeregistration.fromJson,
    query: {'status': status, 'limit': 200},
  );

  /// Deletes the student's account and all its data.
  Future<void> approveDeregistration(String id) =>
      _api.post('admin/deregistrations/$id/approve');

  Future<void> rejectDeregistration(String id, String note) =>
      _api.post('admin/deregistrations/$id/reject', body: {'note': note});

  Future<AdminDriver> driver(String id) async =>
      AdminDriver.fromJson(await _api.get('admin/drivers/$id') as Json);

  /// `PUT /admin/drivers/{id}/photo`: the raw JPEG body (not JSON/multipart).
  Future<AdminDriver> uploadDriverPhoto(String id, Uint8List jpeg) async {
    try {
      final response = await _api.dio.put<dynamic>(
        'admin/drivers/$id/photo',
        data: jpeg,
        options: Options(
          contentType: 'image/jpeg',
          headers: {Headers.contentLengthHeader: jpeg.length},
        ),
      );
      return AdminDriver.fromJson(response.data as Json);
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  /// Returns the one-time temporary password.
  Future<String> createDriver(AdminDriverInput input) async {
    final body = await _api.post(
      'admin/drivers',
      body: {...input.toJson(), 'active': true},
    ) as Json;
    return body['temporary_password'] as String;
  }

  Future<void> updateDriver(String id, Map<String, dynamic> changes) =>
      _api.patch('admin/drivers/$id', body: changes);

  Future<List<String>> driverRouteIds(String id) async {
    final body = await _api.get('admin/drivers/$id/routes') as Json;
    return (body['route_ids'] as List).cast<String>();
  }

  Future<void> replaceDriverRoutes(String id, List<String> routeIds) =>
      _api.put('admin/drivers/$id/routes', body: {'route_ids': routeIds});

  /// New temporary password (shown once); unlocks the account and signs the
  /// driver out everywhere.
  Future<String> resetDriverPassword(String id) async {
    final body = await _api.post('admin/drivers/$id/reset-password') as Json;
    return body['temporary_password'] as String;
  }

  /// [guidePolyline] is the chosen [RouteSuggestion.polyline]; the server
  /// keeps that road while the stops lie on it.
  Future<AdminRoute> createRoute({
    required String name,
    required List<Map<String, Object>> stops,
    String? guidePolyline,
    int? monthlyFeePaise,
  }) async => AdminRoute.fromJson(
    await _api.post(
      'admin/routes',
      body: {
        'name': name,
        'active': true,
        'stops': stops,
        'guide_polyline': ?guidePolyline,
        'monthly_fee_paise': ?monthlyFeePaise,
      },
    ) as Json,
  );

  /// Places for the route designer's From/To search (biased to the campus).
  Future<List<PlaceResult>> searchPlaces(String query) =>
      _page('admin/places/search', PlaceResult.fromJson, query: {'q': query});

  /// Road routes from [origin] to [destination]: the default first, then
  /// Google's alternatives (none when [intermediates] are given).
  Future<List<RouteSuggestion>> suggestRoutes({
    required ({double lat, double lng}) origin,
    required ({double lat, double lng}) destination,
    List<({double lat, double lng})> intermediates = const [],
  }) async {
    Json point(({double lat, double lng}) p) => {'lat': p.lat, 'lng': p.lng};
    final body = await _api.post(
      'admin/routes/suggest',
      body: {
        'origin': point(origin),
        'destination': point(destination),
        if (intermediates.isNotEmpty)
          'intermediates': [for (final p in intermediates) point(p)],
      },
    ) as Json;
    return (body['items'] as List)
        .map((e) => RouteSuggestion.fromJson(e as Json))
        .toList();
  }

  Future<AdminRoute> retryRoute(String id) async => AdminRoute.fromJson(
    await _api.patch('admin/routes/$id', body: {'regenerate': true}) as Json,
  );
  Future<void> updateRoute(String id, Map<String, dynamic> changes) =>
      _api.patch('admin/routes/$id', body: changes);

  /// Sends a literal null to clear the fee (the server reads the sent keys).
  Future<void> setRouteFee(String id, int? monthlyFeePaise) => _api.patch(
    'admin/routes/$id',
    body: {'monthly_fee_paise': monthlyFeePaise},
  );
  Future<void> addStop(String routeId, Map<String, Object> stop) =>
      _api.post('admin/routes/$routeId/stops', body: stop);
  Future<void> updateStop(String stopId, Map<String, dynamic> changes) =>
      _api.patch('admin/stops/$stopId', body: changes);
  Future<void> createSchedule({
    required String routeId,
    required String time,
    required List<int> days,
    TripDirection direction = TripDirection.toCampus,
  }) => _api.post(
    'admin/schedules',
    body: {
      'route_id': routeId,
      'departure_time': time,
      'days_of_week': days,
      'direction': direction.wire,
      'active': true,
    },
  );
  Future<void> updateSchedule(String id, Map<String, dynamic> changes) =>
      _api.patch('admin/schedules/$id', body: changes);
  Future<void> createAnnouncement({
    required String title,
    required String body,
    required bool urgent,
    required bool push,
  }) => _api.post(
    'admin/announcements',
    body: {'title': title, 'body': body, 'urgent': urgent, 'push': push},
  );
  Future<void> updateAnnouncement(String id, Map<String, dynamic> changes) =>
      _api.patch('admin/announcements/$id', body: changes);
  Future<void> deleteAnnouncement(String id) =>
      _api.delete('admin/announcements/$id');
  Future<void> addAdmin(String email) =>
      _api.post('admin/admins', body: {'email': email});
  Future<void> removeAdmin(String id) => _api.delete('admin/admins/$id');
  Future<void> setAlertRadius(double metres) =>
      _api.put('admin/settings', body: {'alert_radius_m': metres});

  // --- fees (ADR-12): every fee endpoint is 404 while payments are off -----

  /// Null when payments are switched off.
  Future<T?> _unlessPaymentsOff<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on ApiException catch (e) {
      if (e.code == ApiErrorCode.notFound) return null;
      rethrow;
    }
  }

  /// `GET /admin/students/{id}/fees`; null when payments are off.
  Future<StudentFees?> studentFees(String studentId) => _unlessPaymentsOff(
    () async => StudentFees.fromJson(
      await _api.get('admin/students/$studentId/fees') as Json,
    ),
  );

  /// `GET /admin/fees/summary`; null when payments are off.
  Future<FeeSummary?> feeSummary(DateTime period) => _unlessPaymentsOff(
    () async => FeeSummary.fromJson(
      await _api.get(
        'admin/fees/summary',
        query: {'period': dateWire(monthOf(period))},
      ) as Json,
    ),
  );

  Future<CursorPage<AdminFeeDue>> feeDues({
    DateTime? period,
    DueStatus? status,
    String? routeId,
    String? cursor,
    int limit = 50,
  }) async => CursorPage.fromJson(
    await _api.get(
      'admin/fees',
      query: {
        'limit': limit,
        'period': ?(period == null ? null : dateWire(monthOf(period))),
        'status': ?status?.name,
        'route_id': ?routeId,
        'cursor': ?cursor,
      },
    ) as Json,
    AdminFeeDue.fromJson,
  );

  Future<AdminFeeDue> recordCash(
    String dueId, {
    required String receiptNo,
    String? note,
  }) async => AdminFeeDue.fromJson(
    await _api.post(
      'admin/fees/$dueId/cash',
      body: {'receipt_no': receiptNo, 'note': ?note},
    ) as Json,
  );

  Future<AdminFeeDue> waiveDue(String dueId, String note) async =>
      AdminFeeDue.fromJson(
        await _api.post('admin/fees/$dueId/waive', body: {'note': note})
            as Json,
      );

  Future<AdminFeeDue> reopenDue(String dueId, String note) async =>
      AdminFeeDue.fromJson(
        await _api.post('admin/fees/$dueId/reopen', body: {'note': note})
            as Json,
      );

  /// Paid orders flagged for a refund in the Razorpay dashboard.
  Future<List<AdminPayment>> refundFollowUps() => _page(
    'admin/payments',
    AdminPayment.fromJson,
    query: {'needs_refund': true, 'limit': 200},
  );

  Future<AdminPayment> markRefunded(String orderId) async =>
      AdminPayment.fromJson(
        await _api.post('admin/payments/$orderId/refund-done') as Json,
      );

  /// `GET /admin/card-scans`, newest first. [from] is a local time.
  Future<CursorPage<CardScanEntry>> cardScans({
    String? studentId,
    String? busId,
    DateTime? from,
    String? cursor,
    int limit = 50,
  }) async => CursorPage.fromJson(
    await _api.get(
      'admin/card-scans',
      query: {
        'limit': limit,
        'student_id': ?studentId,
        'bus_id': ?busId,
        'from': ?from?.toUtc().toIso8601String(),
        'cursor': ?cursor,
      },
    ) as Json,
    CardScanEntry.fromJson,
  );

  /// Text is deliberately exposed rather than a device-specific share/save flow.
  /// It remains usable from a desktop browser and can be pasted into a spreadsheet.
  Future<String> tripsCsv({String? busId}) async {
    try {
      final response = await _api.dio.get<String>(
        'admin/reports/trips.csv',
        queryParameters: {'bus_id': ?busId},
        options: Options(responseType: ResponseType.plain),
      );
      return response.data ?? '';
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }
}
