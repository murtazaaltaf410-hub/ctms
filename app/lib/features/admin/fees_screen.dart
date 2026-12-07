import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/models/fees.dart';
import '../../core/ui/theme.dart';
import '../../core/ui/widgets/state_views.dart';
import '../../core/util/money.dart';
import 'admin_fee_providers.dart';
import 'admin_models.dart';
import 'admin_providers.dart';
import 'fee_admin_widgets.dart';
import 'fee_settings_screen.dart';

/// Transport fees for one month (ADR-12): per-route totals, refund
/// follow-ups and the filterable dues list with the cash/waive/reopen actions.
class AdminFeesScreen extends ConsumerWidget {
  const AdminFeesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final period = ref.watch(adminFeePeriodProvider);
    final summary = ref.watch(adminFeeSummaryProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Transport fees')),
      body: RefreshIndicator(
        onRefresh: () async {
          refreshFees(ref);
          await ref.read(adminFeeSummaryProvider.future);
        },
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _PeriodPicker(period: period),
            const SizedBox(height: 12),
            ...summary.when(
              skipLoadingOnReload: true,
              data: (value) => value == null
                  ? [const _PaymentsOff()]
                  : [
                      if (value.startPeriod == null ||
                          value.routesWithoutFee.isNotEmpty)
                        _SetupWarning(summary: value),
                      _SummaryCard(
                        key: const Key('fee-summary-totals'),
                        title: 'All routes',
                        totals: value.totals,
                      ),
                      for (final route in value.routes)
                        _SummaryCard(
                          key: Key('fee-route-${route.routeId}'),
                          title: route.routeName ?? 'Removed route',
                          totals: route,
                        ),
                      if (value.needsRefundCount > 0) const _RefundFollowUps(),
                      const SizedBox(height: 8),
                      const _DuesList(),
                    ],
              loading: () => [
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ],
              error: (error, _) => [ErrorView(error: error)],
            ),
          ],
        ),
      ),
    );
  }
}

class _PeriodPicker extends ConsumerWidget {
  const _PeriodPicker({required this.period});

  final DateTime period;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final months = monthsAround(DateTime.now()).reversed.toList();
    if (!months.contains(period)) months.add(period);
    return DropdownButtonFormField<DateTime>(
      key: const Key('fees-period'),
      initialValue: period,
      decoration: const InputDecoration(labelText: 'Month'),
      items: [
        for (final month in months)
          DropdownMenuItem(value: month, child: Text(monthLabel(month))),
      ],
      onChanged: (month) {
        if (month != null) ref.read(adminFeePeriodProvider.notifier).set(month);
      },
    );
  }
}

class _PaymentsOff extends StatelessWidget {
  const _PaymentsOff();

  @override
  Widget build(BuildContext context) => Card(
    key: const Key('fees-off'),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Payments are switched off. Students see no fees and their bus '
            'cards show no fee status.',
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const FeeSettingsScreen(),
              ),
            ),
            child: const Text('Fee settings'),
          ),
        ],
      ),
    ),
  );
}

/// Why students may be missing from the list: dues are only created from the
/// start month, and only on routes that have a monthly fee.
class _SetupWarning extends StatelessWidget {
  const _SetupWarning({required this.summary});

  final FeeSummary summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final routes = summary.routesWithoutFee;
    return Card(
      key: const Key('fees-setup-warning'),
      color: theme.colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Some students are not being billed',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            if (summary.startPeriod == null)
              const Text(
                'No billing start month is set, so no fees are created. '
                'Set it in Fee settings.',
              ),
            if (routes.isNotEmpty)
              Text(
                'No monthly fee on: '
                '${routes.map((r) => '${r.routeName} (${r.studentCount} '
                    'student${r.studentCount == 1 ? '' : 's'})').join(', ')}. '
                'Set the fee on the route to bill these students.',
              ),
            if (summary.startPeriod == null) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const FeeSettingsScreen(),
                  ),
                ),
                child: const Text('Fee settings'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({super.key, required this.title, required this.totals});

  final String title;
  final RouteFeeTotals totals;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.ctms;
    Widget figure(String label, int paise, [Color? color]) => SizedBox(
      width: 140,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.bodySmall),
          Text(
            formatPaise(paise),
            style: theme.textTheme.titleMedium?.copyWith(color: color),
          ),
        ],
      ),
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                figure('Expected', totals.expectedPaise),
                figure('Online', totals.collectedOnlinePaise, c.onTime),
                figure('Cash', totals.collectedCashPaise, c.onTime),
                figure('Waived', totals.waivedPaise),
                figure('Outstanding', totals.outstandingPaise, c.delayed),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              totals.overdueCount == 0
                  ? 'Nobody overdue'
                  : '${totals.overdueCount} overdue',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: totals.overdueCount == 0 ? null : c.breakdown,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RefundFollowUps extends ConsumerWidget {
  const _RefundFollowUps();

  Future<void> _markRefunded(
    BuildContext context,
    WidgetRef ref,
    AdminPayment payment,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Mark refunded?'),
        content: Text(
          'Refund ${formatPaise(payment.amountPaise)} to ${payment.studentName} '
          'in the Razorpay dashboard first. This only clears the flag.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('refund-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Mark refunded'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref.read(adminRepositoryProvider).markRefunded(payment.id);
    } on ApiException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.userMessage)));
      }
    } finally {
      refreshFees(ref);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final payments = ref.watch(adminRefundFollowUpsProvider);
    return Card(
      key: const Key('fee-refunds'),
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Refund follow-ups', style: theme.textTheme.titleSmall),
            Text(
              'Paid online for months that were already settled. Refund them '
              'in the Razorpay dashboard.',
              style: theme.textTheme.bodySmall,
            ),
            ...payments.when(
              data: (items) => [
                if (items.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('Nothing to refund.'),
                  ),
                for (final payment in items)
                  ListTile(
                    key: Key('refund-${payment.id}'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '${payment.studentName} · ${formatPaise(payment.amountPaise)}',
                    ),
                    subtitle: Text(
                      [
                        payment.periods.map(monthLabel).join(', '),
                        ?payment.providerPaymentId,
                      ].where((s) => s.isNotEmpty).join('\n'),
                    ),
                    trailing: TextButton(
                      key: Key('refund-done-${payment.id}'),
                      onPressed: () => _markRefunded(context, ref, payment),
                      child: const Text('Mark refunded'),
                    ),
                  ),
              ],
              loading: () => [
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: LinearProgressIndicator(),
                ),
              ],
              error: (error, _) => [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    error is ApiException
                        ? error.userMessage
                        : 'Could not load the refunds.',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DuesList extends ConsumerWidget {
  const _DuesList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final filter = ref.watch(adminFeeDueFilterProvider);
    final filterNotifier = ref.read(adminFeeDueFilterProvider.notifier);
    final routes = ref.watch(adminRoutesProvider).asData?.value ?? const [];
    final dues = ref.watch(adminFeeDuesProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Students', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final status in [null, ...DueStatus.values])
              ChoiceChip(
                key: Key('dues-status-${status?.name ?? 'all'}'),
                label: Text(switch (status) {
                  null => 'All',
                  DueStatus.due => 'Unpaid',
                  DueStatus.paid => 'Paid',
                  DueStatus.waived => 'Waived',
                }),
                selected: filter.status == status,
                onSelected: (_) => filterNotifier.setStatus(status),
              ),
            DropdownButton<String?>(
              key: const Key('dues-route'),
              value: routes.any((r) => r.id == filter.routeId)
                  ? filter.routeId
                  : null,
              hint: const Text('All routes'),
              items: [
                const DropdownMenuItem(child: Text('All routes')),
                for (final route in routes)
                  DropdownMenuItem(value: route.id, child: Text(route.name)),
              ],
              onChanged: filterNotifier.setRoute,
            ),
          ],
        ),
        ...dues.when(
          skipLoadingOnReload: true,
          data: (state) => [
            if (state.items.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: Text('No students match.')),
              ),
            for (final due in state.items) DueTile(due: due, showStudent: true),
            if (state.hasMore)
              Center(
                child: TextButton(
                  key: const Key('dues-more'),
                  onPressed: () =>
                      ref.read(adminFeeDuesProvider.notifier).loadMore(),
                  child: const Text('Load more'),
                ),
              ),
          ],
          loading: () => [
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
          ],
          error: (error, _) => [ErrorView(error: error)],
        ),
      ],
    );
  }
}
