import 'package:flutter/material.dart';

import 'admin_models.dart';

/// What the bus form returns.
class BusFormResult {
  const BusFormResult({
    required this.label,
    required this.plate,
    required this.capacity,
    this.routeId,
    this.driverId,
  });

  final String label, plate;
  final String? routeId;

  /// The bus's driver; null = none. Not part of [toPatch]: the server links a
  /// driver to a bus through `PATCH /admin/drivers/{id}` (`bus_id`).
  final String? driverId;

  /// Student seats; null = not set.
  final int? capacity;

  /// `PATCH /admin/buses/{id}` body. `capacity: null` clears the capacity.
  Map<String, dynamic> toPatch() => {
    'label': label,
    'plate': plate,
    'default_route_id': routeId,
    'capacity': capacity,
  };
}

/// Add or edit a bus. Owns its controllers and disposes them with the dialog.
class BusFormDialog extends StatefulWidget {
  const BusFormDialog({
    super.key,
    this.bus,
    this.routes = const [],
    this.drivers = const [],
  });

  /// Null = add a new bus.
  final AdminBus? bus;
  final List<AdminRoute> routes;
  final List<AdminDriver> drivers;

  @override
  State<BusFormDialog> createState() => _BusFormDialogState();
}

class _BusFormDialogState extends State<BusFormDialog> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _label;
  late final TextEditingController _plate;
  late final TextEditingController _capacity;
  String? _routeId;
  String? _driverId;

  @override
  void initState() {
    super.initState();
    _label = TextEditingController(text: widget.bus?.label ?? '');
    _plate = TextEditingController(text: widget.bus?.plate ?? '');
    _capacity = TextEditingController(
      text: widget.bus?.capacity?.toString() ?? '',
    );
    _routeId = widget.bus?.defaultRouteId;
    _driverId = widget.bus?.driverId;
  }

  /// The server links only active drivers to active buses.
  bool get _canAssign => widget.bus?.active ?? true;

  /// Active drivers, plus the current one so the dropdown holds its value.
  List<AdminDriver> get _driverChoices => [
    for (final driver in widget.drivers)
      if (driver.active || driver.id == widget.bus?.driverId) driver,
  ];

  String _driverOption(AdminDriver driver) {
    final other = driver.busId != null && driver.busId != widget.bus?.id;
    return '${driver.name}'
        '${other ? ' (moves from ${driver.busLabel ?? 'another bus'})' : ''}';
  }

  @override
  void dispose() {
    _label.dispose();
    _plate.dispose();
    _capacity.dispose();
    super.dispose();
  }

  static String? _capacityError(String? value) {
    final text = (value ?? '').trim();
    if (text.isEmpty) return null;
    final n = int.tryParse(text);
    return n == null || n < 0 || n > 500
        ? 'Enter a number from 0 to 500'
        : null;
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    final capacity = _capacity.text.trim();
    Navigator.pop(
      context,
      BusFormResult(
        label: _label.text.trim(),
        plate: _plate.text.trim(),
        routeId: _routeId,
        driverId: _driverId,
        capacity: capacity.isEmpty ? null : int.parse(capacity),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.bus == null ? 'Add bus' : 'Edit bus'),
      scrollable: true,
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              key: const Key('bus-label'),
              controller: _label,
              decoration: const InputDecoration(labelText: 'Label'),
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'Enter a label' : null,
            ),
            TextFormField(
              key: const Key('bus-plate'),
              controller: _plate,
              decoration: const InputDecoration(labelText: 'Plate'),
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'Enter the plate' : null,
            ),
            TextFormField(
              key: const Key('bus-capacity'),
              controller: _capacity,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Capacity (optional)',
                helperText: 'Seats for students. Needed before approving them.',
              ),
              validator: _capacityError,
            ),
            DropdownButtonFormField<String?>(
              key: const Key('bus-route'),
              initialValue: _routeId,
              decoration: const InputDecoration(
                labelText: 'Student route (optional)',
                helperText: 'Students can be approved only onto this route.',
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('No student route'),
                ),
                for (final route in widget.routes.where(
                  (route) => route.active,
                ))
                  DropdownMenuItem<String?>(
                    value: route.id,
                    child: Text(route.name),
                  ),
              ],
              onChanged: (routeId) => setState(() => _routeId = routeId),
            ),
            DropdownButtonFormField<String?>(
              key: const Key('bus-driver'),
              initialValue: _driverId,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'Driver (optional)',
                helperText: !_canAssign
                    ? 'Switch the bus on to change its driver.'
                    : _driverChoices.isEmpty
                    ? 'Add a driver first (Drivers tab).'
                    : 'One bus per driver.',
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('No driver'),
                ),
                // Driver list not loaded: keep the current driver selectable.
                if (widget.bus?.driverId != null &&
                    !_driverChoices.any((d) => d.id == widget.bus!.driverId))
                  DropdownMenuItem<String?>(
                    value: widget.bus!.driverId,
                    child: Text(widget.bus!.driverName ?? 'Current driver'),
                  ),
                for (final driver in _driverChoices)
                  DropdownMenuItem<String?>(
                    value: driver.id,
                    child: Text(
                      _driverOption(driver),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: _canAssign
                  ? (id) => setState(() => _driverId = id)
                  : null,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('bus-save'),
          onPressed: _save,
          child: Text(widget.bus == null ? 'Create' : 'Save'),
        ),
      ],
    );
  }
}
