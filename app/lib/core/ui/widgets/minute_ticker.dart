import 'dart:async';

import 'package:flutter/widgets.dart';

/// Rebuilds [builder] with the current time every [every] (default 30 s), so
/// "Delayed · 7 min" keeps counting between server messages.
class MinuteTicker extends StatefulWidget {
  const MinuteTicker({
    super.key,
    required this.builder,
    this.every = const Duration(seconds: 30),
    this.now,
  });

  final Widget Function(BuildContext context, DateTime now) builder;
  final Duration every;

  /// Clock override for tests.
  final DateTime Function()? now;

  @override
  State<MinuteTicker> createState() => _MinuteTickerState();
}

class _MinuteTickerState extends State<MinuteTicker> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(widget.every, (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, (widget.now ?? DateTime.now)());
}
