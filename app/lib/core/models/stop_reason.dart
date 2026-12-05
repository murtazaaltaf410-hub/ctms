/// Why the bus stopped (`POST /trips/{id}/stop-reason`, `stop_report.reason`);
/// `wire` is the API value.
enum StopReason {
  waitingForStudent('waiting_for_student', 'Waiting for a student'),
  traffic('traffic', 'Stuck in traffic'),
  breakdown('breakdown', 'Breakdown'),
  fuel('fuel', 'Fuel'),
  policeCheck('police_check', 'Police check'),
  other('other', 'Other');

  const StopReason(this.wire, this.label);

  final String wire;
  final String label;

  static StopReason? parse(Object? value) {
    for (final reason in values) {
      if (reason.wire == value) return reason;
    }
    return null;
  }
}
