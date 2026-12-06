import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/models/models.dart';
import '../../core/ui/theme.dart';
import '../../core/util/money.dart';
import '../student/fees/fee_widgets.dart';
import '../student/widgets/photo_views.dart';
import 'card_scanner.dart';
import 'driver_controller.dart';

/// Verdict colours: strong fills with white text, readable in sunlight.
const _green = Color(0xFF2E7D32);
const _amber = Color(0xFFB26A00);
const _red = Color(0xFFC62828);
const _grey = Color(0xFF616161);

String _months(int n) => '$n month${n == 1 ? '' : 's'}';

/// The big line on the result screen: what the in-charge should do.
({String key, String title, String? detail, Color color}) scanVerdict(
  CardScan scan,
) {
  switch (scan.result) {
    case ScanResult.fake:
      return (
        key: 'fake',
        title: 'FAKE CARD',
        detail: 'This card was not issued by the transport office.',
        color: _red,
      );
    case ScanResult.notRegistered:
      final status = scan.registrationStatus;
      return (
        key: 'not_registered',
        title: 'NOT REGISTERED',
        detail: status == null
            ? null
            : 'Registration ${status[0].toUpperCase()}${status.substring(1)}',
        color: _red,
      );
    case ScanResult.expired:
      final until = scan.validUntil;
      return (
        key: 'expired',
        title: 'EXPIRED',
        detail: until == null ? null : 'Card was valid until ${dayLabel(until)}',
        color: _grey,
      );
    case ScanResult.valid:
      final owed = [
        if (scan.monthsUnpaid != null && scan.monthsUnpaid! > 0)
          _months(scan.monthsUnpaid!),
        if (scan.outstandingPaise != null && scan.outstandingPaise! > 0)
          formatPaise(scan.outstandingPaise!),
      ].join(' · ');
      return switch (scan.feeStatus) {
        FeeStatus.overdue => (
          key: 'overdue',
          title: 'FEE OVERDUE',
          detail: [
            if (scan.overdueSince != null)
              'Since ${dayLabel(scan.overdueSince!)}',
            if (owed.isNotEmpty) owed,
          ].join(' · '),
          color: _red,
        ),
        FeeStatus.due => (
          key: 'due',
          title: 'FEE DUE',
          detail: owed.isEmpty ? null : owed,
          color: _amber,
        ),
        _ => (key: 'valid', title: 'VALID', detail: null, color: _green),
      };
  }
}

/// "Scan card" for bus in-charges (driver role) and admins: reads the QR on a
/// student's bus card, on screen or printed, and shows the server's verdict.
class CardScanScreen extends StatelessWidget {
  const CardScanScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      Theme(data: AppTheme.driverDark(), child: const _ScanBody());
}

class _ScanBody extends ConsumerStatefulWidget {
  const _ScanBody();

  @override
  ConsumerState<_ScanBody> createState() => _ScanBodyState();
}

class _ScanBodyState extends ConsumerState<_ScanBody> {
  bool _checking = false;
  CardScan? _scan;
  Object? _error;

  bool get _scanning => !_checking && _scan == null && _error == null;

  Future<void> _check(String token) async {
    setState(() => _checking = true);
    try {
      final scan = await ref.read(driverRepositoryProvider).scanCard(token);
      if (mounted) setState(() => _scan = scan);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  void _next() => setState(() {
    _scan = null;
    _error = null;
  });

  @override
  Widget build(BuildContext context) {
    final c = context.ctms;
    final scan = _scan;
    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(title: const Text('Scan bus card')),
      body: SafeArea(
        child: _scanning
            ? Column(
                children: [
                  Expanded(
                    child: ref.watch(scanCodeSourceProvider)(_check),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      'Point the camera at the QR code on the bus card.',
                      textAlign: TextAlign.center,
                      style: CtmsText.ui(context, 16),
                    ),
                  ),
                ],
              )
            : _checking
            ? Center(
                child: Column(
                  key: const Key('scan-checking'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 16),
                    Text('Checking card…', style: CtmsText.ui(context, 16)),
                  ],
                ),
              )
            : scan != null
            ? _ScanResultView(scan: scan, onNext: _next)
            : _ScanErrorView(error: _error, onNext: _next),
      ),
    );
  }
}

class _NextButton extends StatelessWidget {
  const _NextButton({required this.onNext, this.label = 'Scan next'});

  final VoidCallback onNext;
  final String label;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 64,
    child: FilledButton.icon(
      key: const Key('scan-next'),
      onPressed: onNext,
      icon: const Icon(Icons.qr_code_scanner),
      label: Text(label, style: const TextStyle(fontSize: 18)),
    ),
  );
}

class _ScanErrorView extends StatelessWidget {
  const _ScanErrorView({required this.error, required this.onNext});

  final Object? error;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final e = error;
    final offline = e is ApiException && e.code == ApiErrorCode.network;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        key: Key(offline ? 'scan-offline' : 'scan-error'),
        children: [
          const Spacer(),
          Icon(
            offline ? Icons.cloud_off_outlined : Icons.error_outline,
            size: 64,
            color: context.ctms.muted,
          ),
          const SizedBox(height: 16),
          Text(
            offline
                ? 'No connection, cannot verify'
                : e is ApiException
                ? e.userMessage
                : 'The card could not be checked. Please try again.',
            textAlign: TextAlign.center,
            style: CtmsText.headline(context, 26),
          ),
          if (offline) ...[
            const SizedBox(height: 8),
            Text(
              'Cards are checked by the server. Get a signal and scan again.',
              textAlign: TextAlign.center,
              style: CtmsText.ui(context, 15),
            ),
          ],
          const Spacer(),
          _NextButton(onNext: onNext, label: 'Scan again'),
        ],
      ),
    );
  }
}

class _ScanResultView extends StatelessWidget {
  const _ScanResultView({required this.scan, required this.onNext});

  final CardScan scan;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final c = context.ctms;
    final verdict = scanVerdict(scan);
    final studentId = scan.studentId;
    final fake = scan.result == ScanResult.fake;
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Semantics(
                liveRegion: true,
                child: Container(
                  key: Key('scan-verdict-${verdict.key}'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 24,
                  ),
                  decoration: BoxDecoration(
                    color: verdict.color,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Column(
                    children: [
                      Text(
                        verdict.title,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontFamily: 'Geist',
                          fontSize: 34,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1,
                          color: Colors.white,
                        ),
                      ),
                      if (verdict.detail != null &&
                          verdict.detail!.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text(
                          verdict.detail!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontFamily: 'Geist',
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (scan.busMatch == false) ...[
                const SizedBox(height: 12),
                Container(
                  key: const Key('scan-wrong-bus'),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: _amber.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _amber, width: 2),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.warning_amber_rounded, color: _amber),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          scan.busLabel == null
                              ? 'Wrong bus: this student has no bus assigned.'
                              : 'Wrong bus: this student rides ${scan.busLabel}.',
                          style: CtmsText.ui(context, 16, FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (!fake) ...[
                const SizedBox(height: 20),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    scan.hasPhoto && studentId != null
                        ? StudentPhotoImage(
                            key: const Key('scan-photo'),
                            userId: studentId,
                            width: 120,
                          )
                        : const PhotoBox(
                            key: Key('scan-photo'),
                            bytes: null,
                            width: 120,
                          ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            scan.name ?? 'Unknown student',
                            key: const Key('scan-name'),
                            style: CtmsText.headline(context, 26),
                          ),
                          if (scan.enrollmentNo != null) ...[
                            const SizedBox(height: 4),
                            Text(
                              scan.enrollmentNo!,
                              style: CtmsText.data(
                                context,
                                15,
                              ).copyWith(color: c.olive),
                            ),
                          ],
                          if (scan.department != null) ...[
                            const SizedBox(height: 2),
                            Text(
                              scan.department!,
                              style: CtmsText.ui(
                                context,
                                14,
                              ).copyWith(color: c.muted),
                            ),
                          ],
                          if (scan.feeStatus != null &&
                              scan.feeStatus != FeeStatus.noFee) ...[
                            const SizedBox(height: 10),
                            FeeStatusChip(status: scan.feeStatus!),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.route),
                        title: const Text('Route'),
                        subtitle: Text(scan.routeName ?? 'Not set'),
                      ),
                      ListTile(
                        leading: const Icon(Icons.directions_bus),
                        title: const Text('Bus'),
                        subtitle: Text(scan.busLabel ?? 'Not assigned'),
                      ),
                      if (scan.validUntil != null)
                        ListTile(
                          leading: const Icon(Icons.event),
                          title: const Text('Card valid until'),
                          subtitle: Text(dayLabel(scan.validUntil!)),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: SizedBox(
            width: double.infinity,
            child: _NextButton(onNext: onNext),
          ),
        ),
      ],
    );
  }
}
