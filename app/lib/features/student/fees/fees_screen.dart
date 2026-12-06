import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/api/api_exception.dart';
import '../../../core/models/models.dart';
import '../../../core/ui/theme.dart';
import '../../../core/ui/widgets/section_label.dart';
import '../../../core/ui/widgets/state_views.dart';
import '../../../core/util/money.dart';
import '../student_providers.dart';
import 'fee_widgets.dart';
import 'payment_launcher.dart';

/// Monthly transport fee: status, the months that can be paid (always the
/// oldest first, as the server requires), checkout, and past payments with
/// receipts.
class FeesScreen extends ConsumerStatefulWidget {
  const FeesScreen({
    super.key,
    this.pollInterval = const Duration(seconds: 3),
    this.pollAttempts = 5,
  });

  static const path = '/student/fees';

  /// How often, and how many times, to re-read the fees after a payment the
  /// bank has not confirmed yet (the webhook or reconcile job settles it).
  final Duration pollInterval;
  final int pollAttempts;

  @override
  ConsumerState<FeesScreen> createState() => _FeesScreenState();
}

class _FeesScreenState extends ConsumerState<FeesScreen> {
  /// How many of the payable months (oldest first) are selected; null until
  /// the student changes the default.
  int? _count;
  bool _busy = false;
  bool _confirming = false;

  /// Unpaid months are preselected; months ahead are not.
  static int _defaultCount(FeesOverview fees) {
    final open = fees.unpaid.map((d) => d.period).toSet();
    var n = 0;
    for (final p in fees.payablePeriods) {
      if (!open.contains(p.period)) break;
      n++;
    }
    return n;
  }

  static int _minCount(FeesOverview fees) =>
      fees.payablePeriods.isNotEmpty && fees.payablePeriods.first.required
      ? 1
      : 0;

  int _selected(FeesOverview fees) => (_count ?? _defaultCount(fees)).clamp(
    _minCount(fees),
    fees.payablePeriods.length,
  );

  /// Checking a month selects every older one too; unchecking it drops every
  /// newer one, so the choice is always an oldest-first prefix.
  void _toggle(int index, bool checked) {
    setState(() => _count = checked ? index + 1 : index);
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// Validation messages from the fee endpoints say what is wrong ("the
  /// oldest unpaid month (Nov 2026) must be paid first"); drop the field.
  static String _describe(ApiException e) {
    final message = e.message;
    if (e.code == ApiErrorCode.validationError && message != null) {
      return message.replaceFirst(RegExp(r'^\w+: '), '');
    }
    return e.userMessage;
  }

  Future<void> _pay(List<DateTime> periods) async {
    setState(() => _busy = true);
    final repository = ref.read(studentRepositoryProvider);
    try {
      final order = await repository.createFeeOrder(periods);
      final result = await ref.read(paymentLauncherProvider).pay(order);
      switch (result) {
        case PaymentCancelled():
          _message('Payment cancelled. You can try again.');
        case PaymentFailed(:final message):
          _message(message);
        case PaymentSucceeded():
          await _verify(order, result, periods);
      }
    } on ApiException catch (e) {
      _message(_describe(e));
    } catch (_) {
      _message('The payment could not start. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify(
    FeeOrder order,
    PaymentSucceeded payment,
    List<DateTime> periods,
  ) async {
    final repository = ref.read(studentRepositoryProvider);
    final controller = ref.read(feesProvider.notifier);
    try {
      final fees = await repository.verifyFeeOrder(
        order.orderId,
        paymentId: payment.paymentId,
        signature: payment.signature,
      );
      if (!fees.anyUnpaid(periods)) {
        _paid(fees);
        return;
      }
    } on ApiException catch (e) {
      if (e.code == ApiErrorCode.validationError) {
        unawaited(controller.refresh());
        _message(
          'The payment could not be verified. If money was taken, it is '
          'settled or refunded automatically; ask the transport office if '
          'it does not show here.',
        );
        return;
      }
      // No answer (offline, server asleep): the webhook settles it anyway.
    }
    await _poll(periods);
  }

  Future<void> _poll(List<DateTime> periods) async {
    final repository = ref.read(studentRepositoryProvider);
    setState(() => _confirming = true);
    try {
      for (var i = 0; i < widget.pollAttempts; i++) {
        await Future<void>.delayed(widget.pollInterval);
        if (!mounted) return;
        try {
          final fees = await repository.fees();
          if (fees != null && !fees.anyUnpaid(periods)) {
            _paid(fees);
            return;
          }
        } on ApiException {
          // Keep trying until the attempts run out.
        }
      }
      if (!mounted) return;
      unawaited(ref.read(feesProvider.notifier).refresh());
      _message(
        'Payment received. It will show here once the bank confirms it; '
        'this can take a few minutes.',
      );
    } finally {
      if (mounted) setState(() => _confirming = false);
    }
  }

  void _paid(FeesOverview fees) {
    if (!mounted) return;
    ref.read(feesProvider.notifier).settle(fees);
    setState(() => _count = null);
    _message('Payment successful. Thank you!');
  }

  @override
  Widget build(BuildContext context) {
    final fees = ref.watch(feesProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Transport fee')),
      body: fees.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ErrorView(
          error: error,
          onRetry: () => ref.invalidate(feesProvider),
        ),
        data: (data) => data == null
            ? const EmptyView(
                key: Key('fees-disabled'),
                title: 'Online fee payment is not available',
                message: 'Pay at the transport office for now.',
                icon: Icons.payments_outlined,
              )
            : RefreshIndicator(
                onRefresh: () => ref.read(feesProvider.notifier).refresh(),
                child: _body(data),
              ),
      ),
    );
  }

  Widget _body(FeesOverview fees) {
    final payable = fees.payablePeriods;
    final count = _selected(fees);
    final chosen = payable.take(count).toList();
    final total = chosen.fold(0, (sum, p) => sum + p.amountPaise);
    final open = fees.unpaid.map((d) => d.period).toSet();
    final payableSet = payable.map((p) => p.period).toSet();
    final history = fees.dues
        .where((d) => !payableSet.contains(d.period))
        .toList();

    return ListView(
      key: const Key('fees-screen'),
      padding: const EdgeInsets.all(16),
      children: [
        _StatusHeader(fees: fees),
        if (payable.isNotEmpty) ...[
          const SizedBox(height: 20),
          const SectionLabel('Pay'),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                for (final (i, p) in payable.indexed)
                  CheckboxListTile(
                    key: Key('fee-month-${dateWire(p.period)}'),
                    value: i < count,
                    onChanged: _busy || (p.required && i == 0)
                        ? null
                        : (v) => _toggle(i, v ?? false),
                    title: Text(monthLabel(p.period)),
                    subtitle: Text(
                      p.required && i == 0
                          ? 'Oldest unpaid month: pay this first'
                          : open.contains(p.period)
                          ? 'Unpaid'
                          : 'Pay ahead (optional)',
                    ),
                    secondary: Text(
                      formatPaise(p.amountPaise),
                      style: CtmsText.data(context, 15, FontWeight.w600),
                    ),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_confirming)
            Padding(
              key: const Key('fee-confirming'),
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Payment received, confirming…',
                      style: CtmsText.ui(context, 15),
                    ),
                  ),
                ],
              ),
            ),
          SizedBox(
            height: 56,
            child: FilledButton.icon(
              key: const Key('fee-pay'),
              onPressed: _busy || count == 0
                  ? null
                  : () => _pay([for (final p in chosen) p.period]),
              icon: _busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.lock_outline),
              label: Text(
                count == 0 ? 'Choose a month' : 'Pay ${formatPaise(total)}',
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'UPI, cards and netbanking through Razorpay.',
            textAlign: TextAlign.center,
            style: CtmsText.ui(
              context,
              13,
            ).copyWith(color: context.ctms.muted),
          ),
        ],
        const SizedBox(height: 24),
        const SectionLabel('Payments'),
        const SizedBox(height: 8),
        if (history.isEmpty)
          Text(
            'No payments yet.',
            style: CtmsText.ui(
              context,
              15,
            ).copyWith(color: context.ctms.muted),
          )
        else
          Card(
            child: Column(
              children: [for (final due in history) _HistoryTile(due: due)],
            ),
          ),
      ],
    );
  }
}

class _StatusHeader extends StatelessWidget {
  const _StatusHeader({required this.fees});

  final FeesOverview fees;

  @override
  Widget build(BuildContext context) {
    final style = feeStatusStyle(context, fees.feeStatus);
    final since = fees.unpaidSince;
    final (title, detail) = switch (fees.feeStatus) {
      FeeStatus.noFee => (
        'No transport fee',
        'Your route has no monthly fee.',
      ),
      FeeStatus.paid => ('All paid', feeSummary(fees)),
      FeeStatus.due => (
        'Fee due${since == null ? '' : ' for ${monthLabel(since)}'}',
        'Pay ${formatPaise(fees.outstandingPaise)} within the grace period '
            'to keep your bus card clear.',
      ),
      FeeStatus.overdue => (
        'Overdue${since == null ? '' : ' since ${monthLabel(since)}'}',
        '${formatPaise(fees.outstandingPaise)} unpaid. Your bus card shows '
            'FEE DUE until you pay.',
      ),
    };
    return Container(
      key: Key('fee-status-${fees.feeStatus.wire}'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: style.color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: style.color),
      ),
      child: Row(
        children: [
          Icon(
            switch (fees.feeStatus) {
              FeeStatus.paid => Icons.check_circle,
              FeeStatus.noFee => Icons.info_outline,
              _ => Icons.error_outline,
            },
            color: style.color,
            size: 32,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: CtmsText.headline(context, 22)),
                const SizedBox(height: 4),
                Text(detail, style: CtmsText.ui(context, 14)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _via(FeeDue due) => switch (due.status) {
  DueStatus.waived => 'Waived',
  DueStatus.due => due.overdue ? 'Overdue' : 'Unpaid',
  DueStatus.paid => due.paidVia == 'cash' ? 'Paid in cash' : 'Paid online',
};

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.due});

  final FeeDue due;

  @override
  Widget build(BuildContext context) {
    final paid = due.status == DueStatus.paid;
    return ListTile(
      key: Key('fee-history-${dateWire(due.period)}'),
      title: Text(monthLabel(due.period)),
      subtitle: Text(_via(due)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            formatPaise(due.amountPaise),
            style: CtmsText.data(context, 15, FontWeight.w600),
          ),
          if (paid) ...[
            const SizedBox(width: 4),
            const Icon(Icons.receipt_long_outlined, size: 20),
          ],
        ],
      ),
      onTap: paid ? () => _showReceipt(context, due.id) : null,
    );
  }
}

Future<void> _showReceipt(BuildContext context, String dueId) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => SafeArea(child: _ReceiptSheet(dueId: dueId)),
    );

class _ReceiptSheet extends ConsumerWidget {
  const _ReceiptSheet({required this.dueId});

  final String dueId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final receipt = ref.watch(feeReceiptProvider(dueId));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: receipt.when(
        loading: () => const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        ),
        error: (error, _) => ErrorView(
          error: error,
          onRetry: () => ref.invalidate(feeReceiptProvider(dueId)),
        ),
        data: (r) => Column(
          key: const Key('fee-receipt'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Fee receipt', style: CtmsText.headline(context, 24)),
            const SizedBox(height: 12),
            _row(context, 'Student', r.studentName),
            if (r.enrollmentNo != null)
              _row(context, 'Enrollment no.', r.enrollmentNo!),
            if (r.routeName != null) _row(context, 'Route', r.routeName!),
            _row(context, 'Month', monthLabel(r.period)),
            _row(context, 'Amount', formatPaise(r.amountPaise)),
            _row(
              context,
              'Paid via',
              r.paidVia == 'cash' ? 'Cash' : 'Online (Razorpay)',
            ),
            if (r.providerPaymentId != null)
              _row(context, 'Payment ID', r.providerPaymentId!, mono: true),
            if (r.cashReceiptNo != null)
              _row(context, 'Receipt no.', r.cashReceiptNo!, mono: true),
            _row(
              context,
              'Paid on',
              DateFormat('d MMM y, h:mm a').format(r.settledAt.toLocal()),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context,
    String label,
    String value, {
    bool mono = false,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 130,
          child: Text(
            label,
            style: CtmsText.ui(context, 14).copyWith(color: context.ctms.muted),
          ),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: mono
                ? CtmsText.data(context, 14)
                : CtmsText.ui(context, 15, FontWeight.w500),
          ),
        ),
      ],
    ),
  );
}
