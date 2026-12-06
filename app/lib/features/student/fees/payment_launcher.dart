import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';

import '../../../core/models/models.dart';

/// How a checkout ended. Success still has to be verified by the server.
sealed class PaymentResult {
  const PaymentResult();
}

class PaymentSucceeded extends PaymentResult {
  const PaymentSucceeded({required this.paymentId, required this.signature});

  final String paymentId;
  final String signature;
}

class PaymentCancelled extends PaymentResult {
  const PaymentCancelled();
}

class PaymentFailed extends PaymentResult {
  const PaymentFailed(this.message);

  final String message;
}

/// Opens checkout for an order. Behind an interface so tests never touch the
/// Razorpay platform channel.
abstract class PaymentLauncher {
  Future<PaymentResult> pay(FeeOrder order);
}

/// Razorpay Standard Checkout (Android). One [Razorpay] per payment, cleared
/// when it ends. Only the public key id from the order is used.
class RazorpayPaymentLauncher implements PaymentLauncher {
  const RazorpayPaymentLauncher();

  /// The brand olive, for the checkout header.
  static const _themeColor = '#5C7D1F';

  @override
  Future<PaymentResult> pay(FeeOrder order) async {
    final razorpay = Razorpay();
    final done = Completer<PaymentResult>();
    void finish(PaymentResult result) {
      if (!done.isCompleted) done.complete(result);
    }

    razorpay.on(Razorpay.EVENT_PAYMENT_SUCCESS, (PaymentSuccessResponse r) {
      final paymentId = r.paymentId;
      final signature = r.signature;
      finish(
        paymentId == null || signature == null
            ? const PaymentFailed('The payment could not be confirmed.')
            : PaymentSucceeded(paymentId: paymentId, signature: signature),
      );
    });
    razorpay.on(Razorpay.EVENT_PAYMENT_ERROR, (PaymentFailureResponse r) {
      finish(
        r.code == Razorpay.PAYMENT_CANCELLED
            ? const PaymentCancelled()
            : PaymentFailed(
                r.code == Razorpay.NETWORK_ERROR
                    ? 'Payment failed: no internet connection.'
                    : 'The payment did not go through. You were not charged '
                          'for a failed payment.',
              ),
      );
    });
    razorpay.on(Razorpay.EVENT_EXTERNAL_WALLET, (ExternalWalletResponse r) {
      finish(
        PaymentFailed(
          'Paying with ${r.walletName ?? 'that wallet'} is not supported. '
          'Choose UPI, a card or netbanking.',
        ),
      );
    });
    try {
      razorpay.open({
        'key': order.keyId,
        'amount': order.amountPaise,
        'currency': order.currency,
        'order_id': order.providerOrderId,
        'name': order.name,
        'description': order.description,
        'prefill': {
          'email': ?order.prefillEmail,
          'contact': ?order.prefillContact,
        },
        'theme': {'color': _themeColor},
      });
      return await done.future;
    } finally {
      razorpay.clear();
    }
  }
}

final paymentLauncherProvider = Provider<PaymentLauncher>(
  (ref) => const RazorpayPaymentLauncher(),
);
