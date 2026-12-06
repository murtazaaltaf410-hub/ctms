import 'package:flutter/material.dart';

/// Asks for a required note. Pops the trimmed note, or null on cancel. Used
/// for rejecting a registration or a deregistration request (a reason the
/// student will read) and for waiving or reopening a fee month.
class RejectNoteDialog extends StatefulWidget {
  const RejectNoteDialog({
    super.key,
    this.title = 'Reject registration',
    this.label = 'Reason (shown to the student)',
    this.confirmLabel = 'Reject',
    this.emptyError = 'Write a short reason for the student',
  });

  final String title;
  final String label;
  final String confirmLabel;
  final String emptyError;

  @override
  State<RejectNoteDialog> createState() => _RejectNoteDialogState();
}

class _RejectNoteDialogState extends State<RejectNoteDialog> {
  final _note = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _note.text.trim();
    if (text.isEmpty) {
      setState(() => _error = widget.emptyError);
      return;
    }
    Navigator.pop(context, text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      key: const Key('reject-note'),
      controller: _note,
      maxLength: 500,
      maxLines: 3,
      decoration: InputDecoration(labelText: widget.label, errorText: _error),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const Key('reject-confirm'),
        onPressed: _submit,
        child: Text(widget.confirmLabel),
      ),
    ],
  );
}
