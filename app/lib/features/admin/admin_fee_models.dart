import '../../core/models/fees.dart';
import '../../core/models/json.dart';

/// Admin side of the monthly transport fees (ADR-12). Money is integer paise;
/// a period is the 1st of a month (`YYYY-MM-01` on the wire).

// --- Route fee ---------------------------------------------------------------

/// Server bounds of `routes.monthly_fee_paise`.
const routeFeeMinPaise = 100;
const routeFeeMaxPaise = 100000000;

final _rupeesPattern = RegExp(r'^(\d+)(?:\.(\d{1,2}))?$');

/// `"1200"` → `120000`, `"99.5"` → `9950`; null for empty or malformed text.
/// Integer arithmetic only: money never passes through a double.
int? rupeesToPaise(String? text) {
  final match = _rupeesPattern.firstMatch((text ?? '').trim());
  if (match == null) return null;
  final rupees = int.parse(match.group(1)!);
  final paise = int.parse((match.group(2) ?? '0').padRight(2, '0'));
  return rupees * 100 + paise;
}

/// Paise as an editable rupee amount: `120000` → `"1200"`, `9950` → `"99.50"`.
String paiseToRupeesText(int? paise) {
  if (paise == null) return '';
  final rest = paise % 100;
  return rest == 0
      ? '${paise ~/ 100}'
      : '${paise ~/ 100}.${rest.toString().padLeft(2, '0')}';
}

/// Validates the "Monthly fee (₹)" field; empty means no fee. Null when valid.
String? validateRouteFee(String? text) {
  if ((text ?? '').trim().isEmpty) return null;
  final paise = rupeesToPaise(text);
  if (paise == null) return 'Enter an amount in rupees, like 1200';
  if (paise < routeFeeMinPaise) return 'At least ₹1, or leave empty for no fee';
  if (paise > routeFeeMaxPaise) return 'Too large';
  return null;
}

// --- Settings ----------------------------------------------------------------

/// Server bounds of the fee settings.
const feeDueDayMax = 28;
const feeDaysMax = 60;
const feeMonthsAheadMax = 12;

/// The fee keys of `GET /admin/settings`. Defaults match the server's when an
/// older response lacks them.
class FeeSettings {
  const FeeSettings({
    this.paymentsEnabled = false,
    this.dueDay = 1,
    this.graceDays = 10,
    this.maxMonthsAhead = 1,
    this.reminderLeadDays = 3,
    this.startPeriod,
  });

  factory FeeSettings.fromJson(Json j) => FeeSettings(
    paymentsEnabled: j['payments_enabled'] as bool? ?? false,
    dueDay: (j['fee_due_day'] as num?)?.toInt() ?? 1,
    graceDays: (j['fee_grace_days'] as num?)?.toInt() ?? 10,
    maxMonthsAhead: (j['fee_max_months_ahead'] as num?)?.toInt() ?? 1,
    reminderLeadDays: (j['fee_reminder_lead_days'] as num?)?.toInt() ?? 3,
    startPeriod: parseDateOrNull(j['fee_start_period']),
  );

  final bool paymentsEnabled;
  final int dueDay;
  final int graceDays;
  final int maxMonthsAhead;
  final int reminderLeadDays;

  /// The first month dues are created for; null = no dues are created.
  final DateTime? startPeriod;
}

/// The 1st of [d]'s month.
DateTime monthOf(DateTime d) => DateTime(d.year, d.month);

/// The 1st of each month from [before] months before [around] to [after]
/// months after it, oldest first.
List<DateTime> monthsAround(DateTime around, {int before = 12, int after = 1}) {
  final first = DateTime(around.year, around.month - before);
  return [
    for (var i = 0; i <= before + after; i++)
      DateTime(first.year, first.month + i),
  ];
}

/// Validates a whole-number setting between [low] and [high]; null when valid.
String? validateIntRange(String? text, int low, int high) {
  final value = int.tryParse((text ?? '').trim());
  if (value == null) return 'Enter a whole number';
  if (value < low || value > high) return 'Between $low and $high';
  return null;
}

// --- Dues --------------------------------------------------------------------

/// One `fee_dues` row as the admin sees it (`AdminDueOut`).
class AdminFeeDue {
  const AdminFeeDue({
    required this.id,
    required this.studentId,
    required this.studentName,
    required this.period,
    required this.amountPaise,
    required this.status,
    required this.createdAt,
    this.enrollmentNo,
    this.routeId,
    this.routeName,
    this.busLabel,
    this.paidVia,
    this.overdue = false,
    this.cashReceiptNo,
    this.note,
    this.orderId,
    this.settledAt,
  });

  factory AdminFeeDue.fromJson(Json j) => AdminFeeDue(
    id: j['id'] as String,
    studentId: j['student_id'] as String,
    studentName: j['student_name'] as String? ?? 'Student',
    enrollmentNo: j['enrollment_no'] as String?,
    routeId: j['route_id'] as String?,
    routeName: j['route_name'] as String?,
    busLabel: j['bus_label'] as String?,
    period: parseDate(j['period']),
    amountPaise: (j['amount_paise'] as num).toInt(),
    status: DueStatus.parse(j['status']),
    paidVia: j['paid_via'] as String?,
    overdue: j['overdue'] as bool? ?? false,
    cashReceiptNo: j['cash_receipt_no'] as String?,
    note: j['note'] as String?,
    orderId: j['order_id'] as String?,
    settledAt: parseTimeOrNull(j['settled_at']),
    createdAt: parseTime(j['created_at']),
  );

  final String id, studentId, studentName;
  final String? enrollmentNo, routeId, routeName, busLabel;
  final DateTime period;
  final int amountPaise;
  final DueStatus status;

  /// `razorpay` | `cash`, set when paid.
  final String? paidVia;
  final bool overdue;
  final String? cashReceiptNo, note, orderId;
  final DateTime? settledAt;
  final DateTime createdAt;

  bool get isDue => status == DueStatus.due;

  /// Cash payments and waivers can be undone here; online payments are
  /// refunded in the Razorpay dashboard instead.
  bool get canReopen => !isDue && paidVia != 'razorpay';
}

/// Totals of one route (or of every route, with a null [routeId]).
class RouteFeeTotals {
  const RouteFeeTotals({
    this.routeId,
    this.routeName,
    required this.expectedPaise,
    required this.collectedOnlinePaise,
    required this.collectedCashPaise,
    required this.waivedPaise,
    required this.outstandingPaise,
    required this.overdueCount,
  });

  factory RouteFeeTotals.fromJson(Json j) => RouteFeeTotals(
    routeId: j['route_id'] as String?,
    routeName: j['route_name'] as String?,
    expectedPaise: (j['expected_paise'] as num).toInt(),
    collectedOnlinePaise: (j['collected_online_paise'] as num).toInt(),
    collectedCashPaise: (j['collected_cash_paise'] as num).toInt(),
    waivedPaise: (j['waived_paise'] as num).toInt(),
    outstandingPaise: (j['outstanding_paise'] as num).toInt(),
    overdueCount: (j['overdue_count'] as num).toInt(),
  );

  final String? routeId, routeName;
  final int expectedPaise;
  final int collectedOnlinePaise;
  final int collectedCashPaise;
  final int waivedPaise;
  final int outstandingPaise;
  final int overdueCount;
}

/// `GET /admin/fees/summary?period=`.
class FeeSummary {
  const FeeSummary({
    required this.period,
    required this.currency,
    required this.routes,
    required this.totals,
    required this.needsRefundCount,
    this.startPeriod,
    this.routesWithoutFee = const [],
  });

  factory FeeSummary.fromJson(Json j) => FeeSummary(
    period: parseDate(j['period']),
    currency: j['currency'] as String? ?? 'INR',
    routes: parseList(j['routes'], RouteFeeTotals.fromJson),
    totals: RouteFeeTotals.fromJson(j['totals'] as Json),
    needsRefundCount: (j['needs_refund_count'] as num?)?.toInt() ?? 0,
    startPeriod: parseDateOrNull(j['start_period']),
    routesWithoutFee: parseList(
      j['routes_without_fee'],
      RouteWithoutFee.fromJson,
    ),
  );

  final DateTime period;
  final String currency;
  final List<RouteFeeTotals> routes;
  final RouteFeeTotals totals;

  /// Paid orders flagged for a refund (all periods).
  final int needsRefundCount;

  /// The billing start month; null means no dues are created at all.
  final DateTime? startPeriod;

  /// Routes with approved students but no monthly fee: those students get
  /// no dues, so they appear nowhere in the list.
  final List<RouteWithoutFee> routesWithoutFee;
}

class RouteWithoutFee {
  const RouteWithoutFee({
    required this.routeId,
    required this.routeName,
    required this.studentCount,
  });

  factory RouteWithoutFee.fromJson(Json j) => RouteWithoutFee(
    routeId: j['route_id'] as String,
    routeName: j['route_name'] as String,
    studentCount: (j['student_count'] as num).toInt(),
  );

  final String routeId;
  final String routeName;
  final int studentCount;
}

/// `GET /admin/students/{id}/fees`.
class StudentFees {
  const StudentFees({
    required this.studentId,
    required this.feeStatus,
    required this.dues,
    this.monthlyFeePaise,
    this.unpaidSince,
    this.overdueSince,
    this.monthsUnpaid = 0,
    this.outstandingPaise = 0,
  });

  factory StudentFees.fromJson(Json j) => StudentFees(
    studentId: j['student_id'] as String,
    feeStatus: FeeStatus.parse(j['fee_status']),
    monthlyFeePaise: (j['monthly_fee_paise'] as num?)?.toInt(),
    unpaidSince: parseDateOrNull(j['unpaid_since']),
    overdueSince: parseDateOrNull(j['overdue_since']),
    monthsUnpaid: (j['months_unpaid'] as num?)?.toInt() ?? 0,
    outstandingPaise: (j['outstanding_paise'] as num?)?.toInt() ?? 0,
    dues: parseList(j['dues'], AdminFeeDue.fromJson),
  );

  final String studentId;
  final FeeStatus feeStatus;
  final int? monthlyFeePaise;
  final DateTime? unpaidSince, overdueSince;
  final int monthsUnpaid;
  final int outstandingPaise;

  /// Newest first.
  final List<AdminFeeDue> dues;
}

/// `GET /admin/payments` item: a Razorpay order.
class AdminPayment {
  const AdminPayment({
    required this.id,
    required this.studentId,
    required this.studentName,
    required this.amountPaise,
    required this.status,
    required this.needsRefund,
    required this.periods,
    required this.createdAt,
    this.enrollmentNo,
    this.providerOrderId,
    this.providerPaymentId,
    this.paidAt,
  });

  factory AdminPayment.fromJson(Json j) => AdminPayment(
    id: j['id'] as String,
    studentId: j['student_id'] as String,
    studentName: j['student_name'] as String? ?? 'Student',
    enrollmentNo: j['enrollment_no'] as String?,
    amountPaise: (j['amount_paise'] as num).toInt(),
    status: j['status'] as String,
    providerOrderId: j['provider_order_id'] as String?,
    providerPaymentId: j['provider_payment_id'] as String?,
    needsRefund: j['needs_refund'] as bool? ?? false,
    periods: [
      for (final p in (j['periods'] as List? ?? const [])) parseDate(p),
    ],
    createdAt: parseTime(j['created_at']),
    paidAt: parseTimeOrNull(j['paid_at']),
  );

  final String id, studentId, studentName, status;
  final String? enrollmentNo, providerOrderId, providerPaymentId;
  final int amountPaise;
  final bool needsRefund;
  final List<DateTime> periods;
  final DateTime createdAt;
  final DateTime? paidAt;
}

// --- Card scans ----------------------------------------------------------------

/// `GET /admin/card-scans` item: one boarding-log entry.
class CardScanEntry {
  const CardScanEntry({
    required this.id,
    required this.scannedAt,
    required this.result,
    this.feeStatus,
    this.studentId,
    this.studentName,
    this.enrollmentNo,
    this.busId,
    this.busLabel,
    this.scannedBy,
    this.scannerName,
  });

  factory CardScanEntry.fromJson(Json j) => CardScanEntry(
    id: j['id'] as String,
    scannedAt: parseTime(j['scanned_at']),
    result: ScanResult.parse(j['result']),
    feeStatus: FeeStatus.tryParse(j['fee_status']),
    studentId: j['student_id'] as String?,
    studentName: j['student_name'] as String?,
    enrollmentNo: j['enrollment_no'] as String?,
    busId: j['bus_id'] as String?,
    busLabel: j['bus_label'] as String?,
    scannedBy: j['scanned_by'] as String?,
    scannerName: j['scanner_name'] as String?,
  );

  final String id;
  final DateTime scannedAt;
  final ScanResult result;
  final FeeStatus? feeStatus;

  /// Null for a fake card.
  final String? studentId, studentName, enrollmentNo;
  final String? busId, busLabel, scannedBy, scannerName;
}

/// Text of a scan result in the log.
String scanResultLabel(ScanResult result) => switch (result) {
  ScanResult.valid => 'Valid',
  ScanResult.expired => 'Expired',
  ScanResult.notRegistered => 'Not registered',
  ScanResult.fake => 'Fake card',
};
