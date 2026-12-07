import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/fees.dart';
import '../../core/models/json.dart';
import 'admin_models.dart';
import 'admin_providers.dart';

/// One student's dues and fee status; null while payments are off.
final adminStudentFeesProvider = FutureProvider.autoDispose
    .family<StudentFees?, String>(
      (ref, id) => ref.watch(adminRepositoryProvider).studentFees(id),
    );

/// The latest boarding-log entries of one student (student detail).
final adminStudentScansProvider = FutureProvider.autoDispose
    .family<List<CardScanEntry>, String>(
      (ref, id) async =>
          (await ref
                  .watch(adminRepositoryProvider)
                  .cardScans(studentId: id, limit: 5))
              .items,
    );

/// The month the fees screen shows (the 1st of it).
class FeePeriodNotifier extends Notifier<DateTime> {
  @override
  DateTime build() => monthOf(DateTime.now());

  void set(DateTime period) => state = monthOf(period);
}

final adminFeePeriodProvider = NotifierProvider<FeePeriodNotifier, DateTime>(
  FeePeriodNotifier.new,
);

/// Per-route totals of the selected month; null while payments are off.
final adminFeeSummaryProvider = FutureProvider.autoDispose<FeeSummary?>(
  (ref) => ref
      .watch(adminRepositoryProvider)
      .feeSummary(ref.watch(adminFeePeriodProvider)),
);

/// Status and route filter of the dues list.
class FeeDueFilter {
  const FeeDueFilter({this.status, this.routeId});

  final DueStatus? status;
  final String? routeId;
}

class FeeDueFilterNotifier extends Notifier<FeeDueFilter> {
  @override
  /// Opens on who still has to pay.
  FeeDueFilter build() => const FeeDueFilter(status: DueStatus.due);

  void setStatus(DueStatus? status) =>
      state = FeeDueFilter(status: status, routeId: state.routeId);

  void setRoute(String? routeId) =>
      state = FeeDueFilter(status: state.status, routeId: routeId);
}

final adminFeeDueFilterProvider =
    NotifierProvider<FeeDueFilterNotifier, FeeDueFilter>(
      FeeDueFilterNotifier.new,
    );

class FeeDuesState {
  const FeeDuesState({required this.items, required this.nextCursor});

  final List<AdminFeeDue> items;
  final String? nextCursor;

  bool get hasMore => nextCursor != null;
}

/// The selected month's dues, filtered and cursor-paged.
class AdminFeeDuesNotifier extends AsyncNotifier<FeeDuesState> {
  Future<CursorPage<AdminFeeDue>> _fetch([String? cursor]) {
    final filter = ref.read(adminFeeDueFilterProvider);
    return ref
        .read(adminRepositoryProvider)
        .feeDues(
          period: ref.read(adminFeePeriodProvider),
          status: filter.status,
          routeId: filter.routeId,
          cursor: cursor,
        );
  }

  @override
  Future<FeeDuesState> build() async {
    ref.watch(adminFeeDueFilterProvider);
    ref.watch(adminFeePeriodProvider);
    final page = await _fetch();
    return FeeDuesState(items: page.items, nextCursor: page.nextCursor);
  }

  Future<void> loadMore() async {
    final current = state.value;
    if (current == null || current.nextCursor == null) return;
    final page = await _fetch(current.nextCursor);
    state = AsyncData(
      FeeDuesState(
        items: [...current.items, ...page.items],
        nextCursor: page.nextCursor,
      ),
    );
  }
}

final adminFeeDuesProvider =
    AsyncNotifierProvider<AdminFeeDuesNotifier, FeeDuesState>(
      AdminFeeDuesNotifier.new,
    );

/// Orders paid for months that were already settled: refund in Razorpay.
final adminRefundFollowUpsProvider =
    FutureProvider.autoDispose<List<AdminPayment>>(
      (ref) => ref.watch(adminRepositoryProvider).refundFollowUps(),
    );

/// After a cash / waive / reopen / refund-done.
void refreshFees(WidgetRef ref) {
  ref.invalidate(adminStudentFeesProvider);
  ref.invalidate(adminFeeSummaryProvider);
  ref.invalidate(adminFeeDuesProvider);
  ref.invalidate(adminRefundFollowUpsProvider);
}
