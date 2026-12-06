import 'json.dart';

/// Monthly transport fees (ADR-12). Money is integer paise everywhere; only
/// the UI formats it (`formatPaise`). A period is the 1st of a month, kept as
/// a date with no time zone (`YYYY-MM-01` on the wire).

/// The card fee status the server derives for a student.
enum FeeStatus {
  noFee('no_fee'),
  paid('paid'),
  due('due'),
  overdue('overdue');

  const FeeStatus(this.wire);

  final String wire;

  static FeeStatus parse(Object? value) =>
      values.firstWhere((s) => s.wire == value, orElse: () => noFee);

  static FeeStatus? tryParse(Object? value) =>
      value == null ? null : parse(value);
}

enum DueStatus {
  due,
  paid,
  waived;

  static DueStatus parse(Object? value) =>
      values.firstWhere((s) => s.name == value, orElse: () => due);
}

/// A `date` from the API as a local midnight (no time zone shift).
DateTime parseDate(Object? value) {
  final d = DateTime.parse(value as String);
  return DateTime(d.year, d.month, d.day);
}

DateTime? parseDateOrNull(Object? value) =>
    value == null ? null : parseDate(value);

/// `2026-12-01`, the wire form of a date.
String dateWire(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// One month of `GET /me/fees` `dues`.
class FeeDue {
  const FeeDue({
    required this.id,
    required this.period,
    required this.amountPaise,
    required this.status,
    this.paidVia,
    this.settledAt,
    this.overdue = false,
  });

  factory FeeDue.fromJson(Json json) => FeeDue(
    id: json['id'] as String,
    period: parseDate(json['period']),
    amountPaise: json['amount_paise'] as int,
    status: DueStatus.parse(json['status']),
    paidVia: json['paid_via'] as String?,
    settledAt: parseTimeOrNull(json['settled_at']),
    overdue: json['overdue'] as bool? ?? false,
  );

  final String id;
  final DateTime period;
  final int amountPaise;
  final DueStatus status;

  /// `razorpay` | `cash`, set when paid.
  final String? paidVia;
  final DateTime? settledAt;
  final bool overdue;
}

/// A month the student may pay now. Orders must be the N oldest of these.
class PayablePeriod {
  const PayablePeriod({
    required this.period,
    required this.amountPaise,
    required this.required,
  });

  factory PayablePeriod.fromJson(Json json) => PayablePeriod(
    period: parseDate(json['period']),
    amountPaise: json['amount_paise'] as int,
    required: json['required'] as bool? ?? false,
  );

  final DateTime period;
  final int amountPaise;

  /// The oldest unpaid month: part of every order.
  final bool required;
}

/// `GET /me/fees` (also the body of a verify).
class FeesOverview {
  const FeesOverview({
    required this.feeStatus,
    required this.currency,
    required this.monthlyFeePaise,
    required this.dueDay,
    required this.graceDays,
    required this.dues,
    required this.payablePeriods,
  });

  factory FeesOverview.fromJson(Json json) => FeesOverview(
    feeStatus: FeeStatus.parse(json['fee_status']),
    currency: json['currency'] as String? ?? 'INR',
    monthlyFeePaise: json['monthly_fee_paise'] as int?,
    dueDay: json['due_day'] as int? ?? 1,
    graceDays: json['grace_days'] as int? ?? 0,
    dues: parseList(json['dues'], FeeDue.fromJson),
    payablePeriods: parseList(json['payable_periods'], PayablePeriod.fromJson),
  );

  final FeeStatus feeStatus;
  final String currency;

  /// Null when the route has no fee.
  final int? monthlyFeePaise;
  final int dueDay;
  final int graceDays;

  /// Newest first.
  final List<FeeDue> dues;

  /// Oldest first.
  final List<PayablePeriod> payablePeriods;

  List<FeeDue> get unpaid =>
      dues.where((d) => d.status == DueStatus.due).toList(growable: false);

  int get outstandingPaise => unpaid.fold(0, (sum, d) => sum + d.amountPaise);

  /// The oldest unpaid month, or null when nothing is owed.
  DateTime? get unpaidSince => unpaid.isEmpty
      ? null
      : unpaid.map((d) => d.period).reduce((a, b) => a.isBefore(b) ? a : b);

  /// True while any of [periods] is still unpaid (a verify that the bank has
  /// not confirmed yet).
  bool anyUnpaid(Iterable<DateTime> periods) {
    final open = unpaid.map((d) => d.period).toSet();
    return periods.any(open.contains);
  }
}

/// `POST /me/fees/orders`: what checkout needs. `keyId` is the public key id;
/// the secret never leaves the server.
class FeeOrder {
  const FeeOrder({
    required this.orderId,
    required this.keyId,
    required this.providerOrderId,
    required this.amountPaise,
    required this.currency,
    required this.name,
    required this.description,
    this.prefillEmail,
    this.prefillContact,
  });

  factory FeeOrder.fromJson(Json json) {
    final prefill = json['prefill'] as Json? ?? const {};
    return FeeOrder(
      orderId: json['order_id'] as String,
      keyId: json['key_id'] as String,
      providerOrderId: json['provider_order_id'] as String,
      amountPaise: json['amount_paise'] as int,
      currency: json['currency'] as String? ?? 'INR',
      name: json['name'] as String? ?? '',
      description: json['description'] as String? ?? '',
      prefillEmail: prefill['email'] as String?,
      prefillContact: prefill['contact'] as String?,
    );
  }

  /// Our order id (used for verify).
  final String orderId;
  final String keyId;

  /// Razorpay's `order_…` id (given to checkout).
  final String providerOrderId;
  final int amountPaise;
  final String currency;
  final String name;
  final String description;
  final String? prefillEmail;
  final String? prefillContact;
}

/// `GET /me/fees/receipts/{due_id}`.
class FeeReceipt {
  const FeeReceipt({
    required this.dueId,
    required this.studentName,
    required this.period,
    required this.amountPaise,
    required this.currency,
    required this.paidVia,
    required this.settledAt,
    this.enrollmentNo,
    this.routeName,
    this.providerPaymentId,
    this.cashReceiptNo,
  });

  factory FeeReceipt.fromJson(Json json) => FeeReceipt(
    dueId: json['due_id'] as String,
    studentName: json['student_name'] as String,
    enrollmentNo: json['enrollment_no'] as String?,
    routeName: json['route_name'] as String?,
    period: parseDate(json['period']),
    amountPaise: json['amount_paise'] as int,
    currency: json['currency'] as String? ?? 'INR',
    paidVia: json['paid_via'] as String,
    providerPaymentId: json['provider_payment_id'] as String?,
    cashReceiptNo: json['cash_receipt_no'] as String?,
    settledAt: parseTime(json['settled_at']),
  );

  final String dueId;
  final String studentName;
  final String? enrollmentNo;
  final String? routeName;
  final DateTime period;
  final int amountPaise;
  final String currency;
  final String paidVia;
  final String? providerPaymentId;
  final String? cashReceiptNo;
  final DateTime settledAt;
}

/// `POST /staff/bus-card/scan`.
enum ScanResult {
  fake,
  notRegistered('not_registered'),
  expired,
  valid;

  const ScanResult([this._wire]);

  final String? _wire;

  String get wire => _wire ?? name;

  static ScanResult parse(Object? value) =>
      values.firstWhere((r) => r.wire == value, orElse: () => fake);
}

/// The verdict of a staff scan. `fake` carries nothing else; every other
/// result describes the student the card was issued to.
class CardScan {
  const CardScan({
    required this.result,
    this.studentId,
    this.name,
    this.enrollmentNo,
    this.department,
    this.routeName,
    this.busLabel,
    this.hasPhoto = false,
    this.registrationStatus,
    this.validUntil,
    this.busMatch,
    this.feeStatus,
    this.unpaidSince,
    this.overdueSince,
    this.monthsUnpaid,
    this.outstandingPaise,
  });

  factory CardScan.fromJson(Json json) => CardScan(
    result: ScanResult.parse(json['result']),
    studentId: json['student_id'] as String?,
    name: json['name'] as String?,
    enrollmentNo: json['enrollment_no'] as String?,
    department: json['department'] as String?,
    routeName: json['route_name'] as String?,
    busLabel: json['bus_label'] as String?,
    hasPhoto: json['has_photo'] as bool? ?? false,
    registrationStatus: json['registration_status'] as String?,
    validUntil: parseDateOrNull(json['valid_until']),
    busMatch: json['bus_match'] as bool?,
    feeStatus: FeeStatus.tryParse(json['fee_status']),
    unpaidSince: parseDateOrNull(json['unpaid_since']),
    overdueSince: parseDateOrNull(json['overdue_since']),
    monthsUnpaid: json['months_unpaid'] as int?,
    outstandingPaise: json['outstanding_paise'] as int?,
  );

  final ScanResult result;
  final String? studentId;
  final String? name;
  final String? enrollmentNo;
  final String? department;
  final String? routeName;
  final String? busLabel;
  final bool hasPhoto;

  /// `pending` | `rejected` | `deregistered`, for `not_registered` only.
  final String? registrationStatus;
  final DateTime? validUntil;

  /// Null when the scanner has no bus.
  final bool? busMatch;
  final FeeStatus? feeStatus;
  final DateTime? unpaidSince;
  final DateTime? overdueSince;
  final int? monthsUnpaid;
  final int? outstandingPaise;
}
