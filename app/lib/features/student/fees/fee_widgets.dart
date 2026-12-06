import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/models/models.dart';
import '../../../core/ui/theme.dart';
import '../../../core/ui/widgets/state_views.dart';
import '../../../core/util/money.dart';
import '../registration_providers.dart';
import '../student_providers.dart';
import 'fees_screen.dart';

/// Opens the fee screen: through the app router when there is one (the
/// `/student/fees` route), else as a plain page.
void openFees(BuildContext context) {
  if (GoRouter.maybeOf(context) != null) {
    context.push(FeesScreen.path);
  } else {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const FeesScreen()));
  }
}

/// Text and colour of a fee status; shared by the student screens and the
/// driver's scan result.
({String label, Color color}) feeStatusStyle(
  BuildContext context,
  FeeStatus status,
) {
  final c = context.ctms;
  return switch (status) {
    FeeStatus.noFee => (label: 'No fee', color: c.stale),
    FeeStatus.paid => (label: 'Fee paid', color: c.onTime),
    FeeStatus.due => (label: 'Fee due', color: c.delayed),
    FeeStatus.overdue => (label: 'Fee overdue', color: c.breakdown),
  };
}

class FeeStatusChip extends StatelessWidget {
  const FeeStatusChip({super.key, required this.status});

  final FeeStatus status;

  @override
  Widget build(BuildContext context) {
    final style = feeStatusStyle(context, status);
    return Container(
      key: Key('fee-chip-${status.wire}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: style.color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: style.color),
      ),
      child: Text(
        style.label,
        style: CtmsText.ui(
          context,
          13,
          FontWeight.w600,
        ).copyWith(color: style.color),
      ),
    );
  }
}

/// One line about what is owed, for the profile card.
String feeSummary(FeesOverview fees) {
  final since = fees.unpaidSince;
  return switch (fees.feeStatus) {
    FeeStatus.noFee => 'Your route has no monthly fee.',
    FeeStatus.paid =>
      fees.monthlyFeePaise == null
          ? 'All months are paid.'
          : 'All paid · ${formatPaise(fees.monthlyFeePaise!)} a month',
    FeeStatus.due =>
      '${formatPaise(fees.outstandingPaise)} due'
          '${since == null ? '' : ' for ${monthLabel(since)}'}',
    FeeStatus.overdue =>
      '${formatPaise(fees.outstandingPaise)} overdue'
          '${since == null ? '' : ' since ${monthLabel(since)}'}',
  };
}

/// "Transport fee" on the Profile tab (approved students only). Hidden while
/// payments are disabled and for routes without a fee.
class TransportFeeCard extends ConsumerWidget {
  const TransportFeeCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fees = ref.watch(feesProvider);
    return fees.when(
      loading: () => const SizedBox.shrink(),
      error: (error, _) => Card(
        key: const Key('fee-card-error'),
        child: ListTile(
          leading: const Icon(Icons.payments_outlined),
          title: const Text('Transport fee could not load'),
          subtitle: Text(ErrorView.describe(error)),
          trailing: TextButton(
            onPressed: () => ref.invalidate(feesProvider),
            child: const Text('Retry'),
          ),
        ),
      ),
      data: (data) {
        if (data == null ||
            (data.feeStatus == FeeStatus.noFee && data.dues.isEmpty)) {
          return const SizedBox.shrink();
        }
        return Card(
          key: const Key('fee-card'),
          child: ListTile(
            contentPadding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
            leading: const Icon(Icons.payments_outlined),
            title: Text(
              'Transport fee',
              style: CtmsText.ui(context, 16, FontWeight.w600),
            ),
            subtitle: Text(feeSummary(data)),
            trailing: FeeStatusChip(status: data.feeStatus),
            onTap: () => openFees(context),
          ),
        );
      },
    );
  }
}

/// Red banner on the student home while a fee is overdue. Only an approved
/// student asks the server (anyone else would get REGISTRATION_REQUIRED).
class FeeOverdueBanner extends ConsumerWidget {
  const FeeOverdueBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final approved =
        ref.watch(registrationProvider).value?.status ==
        RegistrationStatus.approved;
    if (!approved) return const SizedBox.shrink();
    final fees = ref.watch(feesProvider).value;
    if (fees == null || fees.feeStatus != FeeStatus.overdue) {
      return const SizedBox.shrink();
    }
    final c = context.ctms;
    return Material(
      key: const Key('fee-overdue-banner'),
      color: c.maroon,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(
            children: [
              const Icon(Icons.error_outline, color: Colors.white),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Transport fee overdue: ${feeSummary(fees)}',
                  style: CtmsText.ui(
                    context,
                    14,
                    FontWeight.w600,
                  ).copyWith(color: Colors.white),
                ),
              ),
              TextButton(
                onPressed: () => openFees(context),
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white,
                  minimumSize: const Size(48, 48),
                ),
                child: const Text('Pay now'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
