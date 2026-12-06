import 'package:intl/intl.dart';

final _rupees = NumberFormat.currency(
  locale: 'en_IN',
  symbol: '₹',
  decimalDigits: 0,
);
final _rupeesPaise = NumberFormat.currency(
  locale: 'en_IN',
  symbol: '₹',
  decimalDigits: 2,
);

/// Integer paise as rupees for display: `123400` → `₹1,234`, `123450` →
/// `₹1,234.50`. Money is never stored or summed as a double.
String formatPaise(int paise) {
  final rupees = paise ~/ 100;
  if (paise % 100 == 0) return _rupees.format(rupees);
  return _rupeesPaise.format(paise / 100);
}

/// `Dec 2026`.
String monthLabel(DateTime period) => DateFormat('MMM y').format(period);

/// `6 Dec 2026`.
String dayLabel(DateTime day) => DateFormat('d MMM y').format(day);
