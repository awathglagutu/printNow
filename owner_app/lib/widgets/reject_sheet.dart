import 'package:flutter/material.dart';

import '../models/print_job.dart';
import '../theme.dart';
import 'sheet_padding.dart';

const presetRejectReasons = <String>[
  'Payment not received',
  'Corrupted layout',
  'Duplicate request',
  'File content not accepted',
];

/// Returns the reason (possibly empty) when the owner confirms, or null on cancel.
Future<String?> showRejectSheet(BuildContext context, PrintJob job, {String? title, String? subtitle}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _RejectSheet(job: job, title: title, subtitle: subtitle),
  );
}

class _RejectSheet extends StatefulWidget {
  const _RejectSheet({required this.job, this.title, this.subtitle});
  final String? title;
  final String? subtitle;
  final PrintJob job;

  @override
  State<_RejectSheet> createState() => _RejectSheetState();
}

class _RejectSheetState extends State<_RejectSheet> {
  final _controller = TextEditingController();
  String? _preset;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _select(String reason, bool selected) {
    setState(() => _preset = selected ? reason : null);
    _controller.text = selected ? reason : '';
  }

  @override
  Widget build(BuildContext context) {
    final tones = Tones.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: sheetPadding(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.title ?? 'Reject ${widget.job.originalFilename}?',
              style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text('${widget.subtitle ?? widget.job.customerName} · the customer sees this reason on their tracking page.',
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final reason in presetRejectReasons)
                ChoiceChip(
                  label: Text(reason),
                  selected: _preset == reason,
                  selectedColor: tones.soft(tones.rose),
                  onSelected: (selected) => _select(reason, selected),
                ),
            ],
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _controller,
            maxLength: 200,
            textCapitalization: TextCapitalization.sentences,
            onChanged: (value) {
              if (_preset != null && value != _preset) setState(() => _preset = null);
            },
            decoration: const InputDecoration(labelText: 'Reason (optional)', hintText: 'Short note for the customer'),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Keep request')),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: tones.rose, foregroundColor: Colors.white),
                  onPressed: () => Navigator.pop(context, _controller.text.trim()),
                  icon: const Icon(Icons.block),
                  label: const Text('Reject'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
