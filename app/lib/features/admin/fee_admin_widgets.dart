import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/api/api_exception.dart';
import '../../core/models/fees.dart';
import '../../core/ui/theme.dart';
import '../../core/util/money.dart';
import '../student/fees/fee_widgets.dart';
import 'admin_fee_providers.dart';
import 'admin_models.dart';
import 'admin_providers.dart';
import 'card_scans_screen.dart';
import 'reject_note_dialog.dart';

/// Shared pieces of the admin fee screens (ADR-12, plan Phase 5).

/// What [CashDialog] pops.
typedef CashEntry = ({String receiptNo, String? note});

/// Records a month paid at the office: the receipt number is required.
class CashDialog extends StatefulWidget {
  const CashDialog({super.key, required this.title});

  final String title;

  @override
  State<CashDialog> createState() => _CashDialogState();
}

class _CashDialogState extends State<CashDialog> {
  final _receipt = TextEditingController();
  final _note = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _receipt.dispose();
    _note.dispose();
    super.dispose();
  }

  void _submit() {
    final receipt = _receipt.text.trim();
    if (receipt.isEmpty) {
      setState(() => _error = 'Enter the receipt number');
      return;
    }
    final note = _note.text.trim();
    Navigator.pop<CashEntry>(context, (
      receiptNo: receipt,
      note: note.isEmpty ? null : note,
    ));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const Key('cash-receipt'),
            controller: _receipt,
            maxLength: 60,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'Receipt number',
              errorText: _error,
            ),
          ),
          TextField(
            key: const Key('cash-note'),
            controller: _note,
            maxLength: 500,
            maxLines: 2,
            decoration: const InputDecoration(labelText: 'Note (optional)'),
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
        key: const Key('cash-confirm'),
        onPressed: _submit,
        child: const Text('Record'),
      ),
    ],
  );
}

/// "Due", "Overdue", "Paid online", "Paid in cash · receipt 42", "Waived".
String dueStatusText(AdminFeeDue due) => switch (due.status) {
  DueStatus.due => due.overdue ? 'Overdue' : 'Due',
  DueStatus.paid =>
    due.paidVia == 'cash'
        ? 'Paid in cash${due.cashReceiptNo == null ? '' : ' · receipt ${due.cashReceiptNo}'}'
        : 'Paid online',
  DueStatus.waived => 'Waived',
};

Color dueStatusColor(BuildContext context, AdminFeeDue due) {
  final c = context.ctms;
  return switch (due.status) {
    DueStatus.due => due.overdue ? c.breakdown : c.delayed,
    DueStatus.paid => c.onTime,
    DueStatus.waived => c.stale,
  };
}

enum _DueAction { cash, waive, reopen }

/// Runs cash / waive / reopen for [due] and refreshes the fee views. Errors
/// show in a snackbar; the page stays open.
Future<void> _runDueAction(
  BuildContext context,
  WidgetRef ref,
  AdminFeeDue due,
  _DueAction action,
) async {
  final month = monthLabel(due.period);
  final repo = ref.read(adminRepositoryProvider);
  Future<void> Function()? call;
  switch (action) {
    case _DueAction.cash:
      final entry = await showDialog<CashEntry>(
        context: context,
        builder: (_) => CashDialog(title: 'Cash for $month'),
      );
      if (entry != null) {
        call = () => repo.recordCash(
          due.id,
          receiptNo: entry.receiptNo,
          note: entry.note,
        );
      }
    case _DueAction.waive:
      final note = await showDialog<String>(
        context: context,
        builder: (_) => RejectNoteDialog(
          title: 'Waive $month',
          label: 'Why is it waived?',
          confirmLabel: 'Waive',
          emptyError: 'A note is required',
        ),
      );
      if (note != null) call = () => repo.waiveDue(due.id, note);
    case _DueAction.reopen:
      final note = await showDialog<String>(
        context: context,
        builder: (_) => RejectNoteDialog(
          title: 'Reopen $month',
          label: 'Why is it due again?',
          confirmLabel: 'Reopen',
          emptyError: 'A note is required',
        ),
      );
      if (note != null) call = () => repo.reopenDue(due.id, note);
  }
  if (call == null) return;
  try {
    await call();
  } on ApiException catch (e) {
    if (context.mounted) {
      final message = e.code == ApiErrorCode.alreadyPaid && e.message != null
          ? e.message!
          : e.userMessage;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  } finally {
    refreshFees(ref);
  }
}

/// One month of dues with its actions: Record cash and Waive while due,
/// Reopen for cash or waived (never for an online payment).
class DueTile extends ConsumerWidget {
  const DueTile({super.key, required this.due, this.showStudent = false});

  final AdminFeeDue due;

  /// The fees list names the student; the student detail names the month.
  final bool showStudent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final color = dueStatusColor(context, due);
    final actions = [
      if (due.isDue) ...[_DueAction.cash, _DueAction.waive],
      if (due.canReopen) _DueAction.reopen,
    ];
    final where = [
      if (due.routeName != null) due.routeName!,
      if (due.busLabel != null) due.busLabel!,
    ].join(' · ');
    return ListTile(
      key: Key('due-${due.id}'),
      contentPadding: EdgeInsets.zero,
      title: Text(
        showStudent
            ? '${due.studentName}${due.enrollmentNo == null ? '' : ' (${due.enrollmentNo})'}'
            : '${monthLabel(due.period)} · ${formatPaise(due.amountPaise)}',
      ),
      subtitle: Text(
        [
          if (showStudent)
            '${monthLabel(due.period)} · ${formatPaise(due.amountPaise)}'
                '${where.isEmpty ? '' : ' · $where'}',
          dueStatusText(due),
          if (due.note != null && due.note!.isNotEmpty) due.note!,
        ].join('\n'),
        style: TextStyle(color: color),
      ),
      isThreeLine: showStudent || (due.note?.isNotEmpty ?? false),
      trailing: actions.isEmpty
          ? null
          : PopupMenuButton<_DueAction>(
              key: Key('due-actions-${due.id}'),
              tooltip: 'Fee actions',
              onSelected: (action) => _runDueAction(context, ref, due, action),
              itemBuilder: (_) => [
                for (final action in actions)
                  PopupMenuItem(
                    key: Key('due-${action.name}'),
                    value: action,
                    child: Text(switch (action) {
                      _DueAction.cash => 'Record cash',
                      _DueAction.waive => 'Waive',
                      _DueAction.reopen => 'Reopen',
                    }),
                  ),
              ],
            ),
    );
  }
}

/// The "Fees" section of the student detail. Hidden while payments are off
/// (the server answers 404).
class StudentFeesSection extends ConsumerWidget {
  const StudentFeesSection({super.key, required this.studentId});

  final String studentId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(adminStudentFeesProvider(studentId));
    final fees = value.asData?.value;
    if (fees == null) {
      return value.hasError
          ? const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Text('Fees could not be loaded.'),
            )
          : const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final lines = [
      fees.monthlyFeePaise == null
          ? 'The route has no fee'
          : '${formatPaise(fees.monthlyFeePaise!)} a month',
      if (fees.monthsUnpaid > 0)
        '${fees.monthsUnpaid} unpaid · ${formatPaise(fees.outstandingPaise)}',
      if (fees.overdueSince != null)
        'Overdue since ${dayLabel(fees.overdueSince!)}',
    ];
    return Card(
      key: const Key('student-fees'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('Fees', style: theme.textTheme.titleSmall),
                ),
                FeeStatusChip(status: fees.feeStatus),
              ],
            ),
            const SizedBox(height: 4),
            Text(lines.join('\n'), style: theme.textTheme.bodySmall),
            if (fees.dues.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('No months yet.'),
              ),
            for (final due in fees.dues) DueTile(due: due),
          ],
        ),
      ),
    );
  }
}

/// One boarding-log line: when, result, fee status and who scanned.
class CardScanTile extends StatelessWidget {
  const CardScanTile({super.key, required this.scan, this.showStudent = true});

  final CardScanEntry scan;
  final bool showStudent;

  @override
  Widget build(BuildContext context) {
    final c = context.ctms;
    final color = switch (scan.result) {
      ScanResult.valid => switch (scan.feeStatus) {
        FeeStatus.overdue => c.breakdown,
        FeeStatus.due => c.delayed,
        _ => c.onTime,
      },
      ScanResult.expired => c.stale,
      ScanResult.fake || ScanResult.notRegistered => c.breakdown,
    };
    final fee = scan.feeStatus == null || scan.feeStatus == FeeStatus.noFee
        ? null
        : feeStatusStyle(context, scan.feeStatus!).label;
    final when = DateFormat('d MMM, h:mm a').format(scan.scannedAt.toLocal());
    return ListTile(
      key: Key('scan-${scan.id}'),
      contentPadding: EdgeInsets.zero,
      leading: Icon(Icons.qr_code_2, color: color),
      title: Text(
        showStudent
            ? (scan.studentName ?? 'Unknown card')
            : scanResultLabel(scan.result),
      ),
      subtitle: Text(
        [
          [
            when,
            if (showStudent) scanResultLabel(scan.result),
            ?fee,
          ].join(' · '),
          [
            if (scan.busLabel != null) scan.busLabel!,
            if (scan.scannerName != null) 'by ${scan.scannerName}',
          ].join(' · '),
        ].where((line) => line.isNotEmpty).join('\n'),
      ),
    );
  }
}

/// The "Card scans" section of the student detail: the latest boarding-log
/// entries. Quiet when the log cannot load.
class StudentScansSection extends ConsumerWidget {
  const StudentScansSection({
    super.key,
    required this.studentId,
    required this.studentName,
  });

  final String studentId;
  final String studentName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scans = ref.watch(adminStudentScansProvider(studentId)).asData?.value;
    if (scans == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Card(
      key: const Key('student-scans'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Card scans', style: theme.textTheme.titleSmall),
            if (scans.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('No scans yet.'),
              ),
            for (final scan in scans)
              CardScanTile(scan: scan, showStudent: false),
            if (scans.isNotEmpty)
              TextButton(
                key: const Key('student-scans-all'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => CardScansScreen(
                      studentId: studentId,
                      title: 'Scans · $studentName',
                    ),
                  ),
                ),
                child: const Text('All scans'),
              ),
          ],
        ),
      ),
    );
  }
}

/// Asks for a route's monthly fee in rupees. Pops the fee in paise wrapped in
/// a record (`fee: null` = no fee), or null on cancel.
class RouteFeeDialog extends StatefulWidget {
  const RouteFeeDialog({super.key, this.currentPaise});

  final int? currentPaise;

  @override
  State<RouteFeeDialog> createState() => _RouteFeeDialogState();
}

class _RouteFeeDialogState extends State<RouteFeeDialog> {
  late final _fee = TextEditingController(
    text: paiseToRupeesText(widget.currentPaise),
  );
  final _form = GlobalKey<FormState>();

  @override
  void dispose() {
    _fee.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop<({int? fee})>(context, (fee: rupeesToPaise(_fee.text)));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Monthly fee'),
    content: Form(
      key: _form,
      child: RouteFeeField(controller: _fee),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const Key('route-fee-save'),
        onPressed: _submit,
        child: const Text('Save'),
      ),
    ],
  );
}

/// "Monthly fee (₹)": rupees, empty for no fee.
class RouteFeeField extends StatelessWidget {
  const RouteFeeField({super.key, required this.controller, this.onChanged});

  final TextEditingController controller;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => TextFormField(
    key: const Key('route-fee'),
    controller: controller,
    onChanged: onChanged,
    autovalidateMode: AutovalidateMode.onUserInteraction,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    validator: validateRouteFee,
    decoration: const InputDecoration(
      labelText: 'Monthly fee (₹)',
      helperText: 'Leave empty if the route has no fee',
    ),
  );
}
