import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/models/fees.dart';
import '../../core/ui/widgets/state_views.dart';
import '../../core/util/money.dart';
import 'admin_fee_providers.dart';
import 'admin_models.dart';
import 'admin_providers.dart';

/// The fee keys of `PUT /admin/settings` that differ from [before]. A cleared
/// start month is sent as a literal null (no dues are created then).
Map<String, dynamic> feeSettingsChanges(
  FeeSettings before,
  FeeSettings after,
) => {
  if (after.paymentsEnabled != before.paymentsEnabled)
    'payments_enabled': after.paymentsEnabled,
  if (after.dueDay != before.dueDay) 'fee_due_day': after.dueDay,
  if (after.graceDays != before.graceDays) 'fee_grace_days': after.graceDays,
  if (after.maxMonthsAhead != before.maxMonthsAhead)
    'fee_max_months_ahead': after.maxMonthsAhead,
  if (after.reminderLeadDays != before.reminderLeadDays)
    'fee_reminder_lead_days': after.reminderLeadDays,
  if (after.startPeriod != before.startPeriod)
    'fee_start_period': after.startPeriod == null
        ? null
        : dateWire(monthOf(after.startPeriod!)),
};

/// Payments switch, due day, grace, months ahead, reminder lead and the first
/// month dues are created for (ADR-12).
class FeeSettingsScreen extends ConsumerWidget {
  const FeeSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(adminSettingsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Fee settings')),
      body: settings.when(
        data: (value) => _FeeSettingsForm(initial: value.fees),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ErrorView(
          error: error,
          onRetry: () => ref.invalidate(adminSettingsProvider),
        ),
      ),
    );
  }
}

class _FeeSettingsForm extends ConsumerStatefulWidget {
  const _FeeSettingsForm({required this.initial});

  final FeeSettings initial;

  @override
  ConsumerState<_FeeSettingsForm> createState() => _FeeSettingsFormState();
}

class _FeeSettingsFormState extends ConsumerState<_FeeSettingsForm> {
  final _form = GlobalKey<FormState>();
  late bool _enabled = widget.initial.paymentsEnabled;
  late DateTime? _start = widget.initial.startPeriod;
  late final _dueDay = TextEditingController(text: '${widget.initial.dueDay}');
  late final _grace = TextEditingController(
    text: '${widget.initial.graceDays}',
  );
  late final _ahead = TextEditingController(
    text: '${widget.initial.maxMonthsAhead}',
  );
  late final _lead = TextEditingController(
    text: '${widget.initial.reminderLeadDays}',
  );
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _dueDay.dispose();
    _grace.dispose();
    _ahead.dispose();
    _lead.dispose();
    super.dispose();
  }

  Future<void> _toggle(bool on) async {
    if (!on) {
      setState(() => _enabled = false);
      return;
    }
    final start = _start;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Switch payments on?'),
        content: Text(
          start == null
              ? 'Students on a route with a fee will see their dues. Set the '
                    'first fee month too: no dues are created until it is set.'
              : 'Dues start from ${monthLabel(start)}. Every approved student '
                    'on a route with a fee owes each month from then on, and '
                    'overdue cards show FEE DUE to the bus in-charge.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('payments-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Switch on'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) setState(() => _enabled = true);
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final after = FeeSettings(
      paymentsEnabled: _enabled,
      dueDay: int.parse(_dueDay.text.trim()),
      graceDays: int.parse(_grace.text.trim()),
      maxMonthsAhead: int.parse(_ahead.text.trim()),
      reminderLeadDays: int.parse(_lead.text.trim()),
      startPeriod: _start,
    );
    final changes = feeSettingsChanges(widget.initial, after);
    if (changes.isEmpty) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(adminRepositoryProvider).updateSettings(changes);
      ref.invalidate(adminSettingsProvider);
      refreshFees(ref);
      if (mounted) Navigator.pop(context);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message ?? e.userMessage);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _number(
    TextEditingController controller,
    String key,
    String label,
    int low,
    int high, {
    String? helper,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      key: Key(key),
      controller: controller,
      keyboardType: TextInputType.number,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      validator: (text) => validateIntRange(text, low, high),
      decoration: InputDecoration(labelText: label, helperText: helper),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final months = monthsAround(DateTime.now(), before: 12, after: 12);
    if (_start != null && !months.contains(_start)) months.add(_start!);
    return Form(
      key: _form,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SwitchListTile(
            key: const Key('fee-payments-enabled'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Payments on'),
            subtitle: const Text(
              'Off: no fees anywhere in the app and cards show no fee status.',
            ),
            value: _enabled,
            onChanged: _saving ? null : _toggle,
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<DateTime?>(
            key: const Key('fee-start-period'),
            initialValue: _start,
            decoration: const InputDecoration(
              labelText: 'First fee month',
              helperText: 'Dues are created from this month on',
            ),
            items: [
              const DropdownMenuItem(child: Text('Not set (no dues)')),
              for (final month in months)
                DropdownMenuItem(value: month, child: Text(monthLabel(month))),
            ],
            onChanged: (month) => setState(() => _start = month),
          ),
          const SizedBox(height: 16),
          _number(
            _dueDay,
            'fee-due-day',
            'Due day of the month',
            1,
            feeDueDayMax,
          ),
          _number(
            _grace,
            'fee-grace-days',
            'Grace days',
            0,
            feeDaysMax,
            helper: 'Overdue this many days after the due day',
          ),
          _number(
            _ahead,
            'fee-max-months-ahead',
            'Months students may pay ahead',
            0,
            feeMonthsAheadMax,
          ),
          _number(
            _lead,
            'fee-reminder-lead-days',
            'Reminder days before overdue',
            0,
            feeDaysMax,
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                _error!,
                key: const Key('fee-settings-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          SizedBox(
            height: 48,
            child: FilledButton(
              key: const Key('fee-settings-save'),
              onPressed: _saving ? null : _save,
              child: const Text('Save'),
            ),
          ),
        ],
      ),
    );
  }
}
