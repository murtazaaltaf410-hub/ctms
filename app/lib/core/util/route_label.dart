import '../models/route.dart';
import '../models/trip.dart';

/// A route's name as travelled: "First stop to Last stop" in travel order.
///
/// Stops are stored home -> campus (`to_campus`); a `from_campus` trip runs
/// them backwards, so "Handwara to Delina" reads "Delina to Handwara" on the
/// way back. Built from the stop names, never by splitting the stored name.
/// Falls back to [name] when fewer than two stops are known (e.g. before the
/// route detail has loaded).
String directionalRouteName({
  required String name,
  required TripDirection direction,
  List<Stop>? stops,
}) {
  if (stops == null || stops.length < 2) return name;
  final ordered = [...stops]..sort((a, b) => a.sequence.compareTo(b.sequence));
  final (from, to) = direction == TripDirection.toCampus
      ? (ordered.first, ordered.last)
      : (ordered.last, ordered.first);
  return '${from.name} to ${to.name}';
}
