import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/models/trip.dart';
import 'admin_models.dart';
import 'admin_providers.dart';

/// `HH:MM`, zero padded, as the server's `departure_time` expects.
String scheduleTime(TimeOfDay time) =>
    '${time.hour.toString().padLeft(2, '0')}:'
    '${time.minute.toString().padLeft(2, '0')}';

/// "Add timetable slot". Stays open until `POST /admin/schedules` succeeds,
/// showing validation and server errors inline; pops `true` once created.
class ScheduleFormDialog extends ConsumerStatefulWidget {
  const ScheduleFormDialog({super.key, required this.routes});

  /// Switched-on routes only (the server rejects removed ones).
  final List<AdminRoute> routes;

  @override
  ConsumerState<ScheduleFormDialog> createState() => _ScheduleFormDialogState();
}

class _ScheduleFormDialogState extends ConsumerState<ScheduleFormDialog> {
  static const _dayLetters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

  late String _routeId = widget.routes.first.id;
  var _direction = TripDirection.toCampus;
  var _time = const TimeOfDay(hour: 8, minute: 30);
  final _days = <int>{1, 2, 3, 4, 5, 6};
  bool _submitting = false;
  String? _error;

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _time,
      helpText: 'Departure time (campus time)',
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked != null) setState(() => _time = picked);
  }

  Future<void> _submit() async {
    if (_days.isEmpty) {
      setState(() => _error = 'Pick at least one day.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await ref
          .read(adminRepositoryProvider)
          .createSchedule(
            routeId: _routeId,
            time: scheduleTime(_time),
            days: _days.toList()..sort(),
            direction: _direction,
          );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = error is ApiException
            ? error.userMessage
            : 'Could not add the slot. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Add timetable slot'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DropdownButtonFormField<String>(
            key: const Key('schedule-route'),
            initialValue: _routeId,
            isExpanded: true,
            items: [
              for (final route in widget.routes)
                DropdownMenuItem(value: route.id, child: Text(route.name)),
            ],
            onChanged: _submitting
                ? null
                : (value) {
                    if (value != null) setState(() => _routeId = value);
                  },
            decoration: const InputDecoration(labelText: 'Route'),
          ),
          DropdownButtonFormField<TripDirection>(
            key: const Key('schedule-direction'),
            initialValue: _direction,
            items: [
              for (final d in TripDirection.values)
                DropdownMenuItem(value: d, child: Text(d.label)),
            ],
            onChanged: _submitting
                ? null
                : (value) {
                    if (value != null) setState(() => _direction = value);
                  },
            decoration: const InputDecoration(labelText: 'Leg'),
          ),
          const SizedBox(height: 8),
          ListTile(
            key: const Key('schedule-time'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Departure time'),
            subtitle: Text(scheduleTime(_time)),
            trailing: const Icon(Icons.schedule),
            onTap: _submitting ? null : _pickTime,
          ),
          Text('Days', style: theme.textTheme.labelLarge),
          Wrap(
            spacing: 4,
            children: [
              for (var day = 1; day <= 7; day++)
                FilterChip(
                  key: Key('schedule-day-$day'),
                  label: Text(_dayLetters[day - 1]),
                  selected: _days.contains(day),
                  onSelected: _submitting
                      ? null
                      : (on) => setState(() {
                          on ? _days.add(day) : _days.remove(day);
                          if (_days.isNotEmpty) _error = null;
                        }),
                ),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                key: const Key('schedule-error'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('schedule-add'),
          onPressed: _submitting ? null : _submit,
          child: _submitting
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Add'),
        ),
      ],
    );
  }
}
