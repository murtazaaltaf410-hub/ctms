import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/ui/widgets/state_views.dart';
import '../../core/util/money.dart';
import 'admin_models.dart';
import 'admin_providers.dart';
import 'fee_admin_widgets.dart';

/// The boarding log (`GET /admin/card-scans`), newest first, filtered by bus
/// and start day. With [studentId] it shows one student's scans.
class CardScansScreen extends ConsumerStatefulWidget {
  const CardScansScreen({super.key, this.studentId, this.title = 'Card scans'});

  final String? studentId;
  final String title;

  @override
  ConsumerState<CardScansScreen> createState() => _CardScansScreenState();
}

class _CardScansScreenState extends ConsumerState<CardScansScreen> {
  final _items = <CardScanEntry>[];
  String? _cursor;
  bool _loading = true;
  Object? _error;
  String? _busId;
  DateTime? _from;

  /// Ignores a page that answers after the filters changed.
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _load({required bool more}) async {
    final generation = more ? _generation : ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      if (!more) {
        _items.clear();
        _cursor = null;
      }
    });
    try {
      final page = await ref
          .read(adminRepositoryProvider)
          .cardScans(
            studentId: widget.studentId,
            busId: _busId,
            from: _from,
            cursor: more ? _cursor : null,
          );
      if (!mounted || generation != _generation) return;
      setState(() {
        _items.addAll(page.items);
        _cursor = page.nextCursor;
      });
    } on ApiException catch (e) {
      if (mounted && generation == _generation) setState(() => _error = e);
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _reload() => _load(more: false);

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final day = await showDatePicker(
      context: context,
      initialDate: _from ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: now,
    );
    if (day == null) return;
    _from = DateTime(day.year, day.month, day.day);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final buses = ref.watch(adminBusesProvider).asData?.value ?? const [];
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.studentId == null)
                  DropdownButton<String?>(
                    key: const Key('scans-bus'),
                    value: buses.any((b) => b.id == _busId) ? _busId : null,
                    hint: const Text('All buses'),
                    items: [
                      const DropdownMenuItem(child: Text('All buses')),
                      for (final bus in buses)
                        DropdownMenuItem(value: bus.id, child: Text(bus.label)),
                    ],
                    onChanged: (id) {
                      _busId = id;
                      _reload();
                    },
                  ),
                InputChip(
                  key: const Key('scans-from'),
                  avatar: const Icon(Icons.event, size: 18),
                  label: Text(
                    _from == null ? 'Any day' : 'Since ${dayLabel(_from!)}',
                  ),
                  onPressed: _pickDay,
                  onDeleted: _from == null
                      ? null
                      : () {
                          _from = null;
                          _reload();
                        },
                ),
              ],
            ),
          ),
          Expanded(child: _list()),
        ],
      ),
    );
  }

  Widget _list() {
    if (_items.isEmpty) {
      if (_loading) return const Center(child: CircularProgressIndicator());
      if (_error != null) return ErrorView(error: _error, onRetry: _reload);
      return const EmptyView(title: 'No card scans');
    }
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        children: [
          for (final scan in _items)
            CardScanTile(scan: scan, showStudent: widget.studentId == null),
          if (_cursor != null)
            Center(
              child: TextButton(
                key: const Key('scans-more'),
                onPressed: _loading ? null : () => _load(more: true),
                child: const Text('Load more'),
              ),
            ),
        ],
      ),
    );
  }
}
