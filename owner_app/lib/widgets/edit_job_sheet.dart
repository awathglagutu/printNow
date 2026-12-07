import 'package:flutter/material.dart';

import '../api/print_api.dart';
import '../app_scope.dart';
import '../models/print_job.dart';
import '../theme.dart';
import '../utils/format.dart';
import 'job_actions.dart';
import 'sheet_padding.dart';

final _rangePattern = RegExp(r'^\d+(-\d+)?(,\d+(-\d+)?)*$');

/// Change a pending request's print settings before approving it.
/// The customer sees what changed, plus the optional message.
Future<void> showEditJobSheet(BuildContext context, PrintJob job) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => _EditJobSheet(job: job, host: context),
  );
}

class _EditJobSheet extends StatefulWidget {
  const _EditJobSheet({required this.job, required this.host});
  final PrintJob job;

  /// The page that opened the sheet; approval dialogs and SnackBars use it
  /// because the sheet itself closes first.
  final BuildContext host;

  @override
  State<_EditJobSheet> createState() => _EditJobSheetState();
}

class _EditJobSheetState extends State<_EditJobSheet> {
  late int _copies = widget.job.copies;
  late String _color = widget.job.isColor ? 'color' : 'monochrome';
  late Duplex _duplex = widget.job.duplex;
  late String _paper = widget.job.paperSize;
  late int _perSheet = widget.job.pagesPerSheet;
  late final TextEditingController _range = TextEditingController(text: widget.job.pageRange);
  late final TextEditingController _message = TextEditingController(text: widget.job.ownerMessage);
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _range.dispose();
    _message.dispose();
    super.dispose();
  }

  String get _normalizedRange {
    final value = _range.text.replaceAll(RegExp(r'\s+'), '').toLowerCase();
    return value.isEmpty ? 'all' : value;
  }

  bool get _rangeValid => _normalizedRange == 'all' || _rangePattern.hasMatch(_normalizedRange);

  int get _sheets => sheetCount(
        pageCount: widget.job.pageCount,
        pageRange: _rangeValid ? _normalizedRange : 'all',
        copies: _copies,
        duplex: _duplex.isDouble,
        pagesPerSheet: _perSheet,
      );

  Future<void> _save({required bool approve}) async {
    if (!_rangeValid) {
      setState(() => _error = 'Pages should be "all" or like 1-3,5');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final state = AppScope.read(context);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final updated = await state.edit(widget.job, {
        'copies': _copies,
        'color_mode': _color,
        'duplex': _duplex.wire,
        'pages_per_sheet': _perSheet,
        'paper_size': _paper,
        'page_range': _normalizedRange,
        'owner_message': _message.text.trim(),
      });
      if (!mounted) return;
      navigator.pop();
      if (approve) {
        final host = widget.host;
        if (host.mounted) await JobActions.approve(host, updated);
      } else {
        messenger.showSnackBar(const SnackBar(content: Text('Changes saved. The customer will see them.')));
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tones = Tones.of(context);
    final job = widget.job;
    final requested = job.adjustments.map((a) => '${a.label.split(':').first} ${Adjustment.valueLabel(a.requested)}');

    Widget label(String text) => Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 8),
          child: Text(text, style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
        );

    return Padding(
      padding: sheetPadding(context),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Edit ${job.customerName}\'s request',
                style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text('${job.originalFilename} · ${job.pageCount} page${job.pageCount == 1 ? '' : 's'}',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            if (requested.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('Customer asked for: ${requested.join(', ')}',
                  style: TextStyle(color: tones.violet, fontWeight: FontWeight.w600, fontSize: 12)),
            ],
            label('Copies'),
            Row(
              children: [
                IconButton.outlined(
                  onPressed: _copies > 1 ? () => setState(() => _copies--) : null,
                  icon: const Icon(Icons.remove),
                ),
                SizedBox(
                  width: 56,
                  child: Text('$_copies', textAlign: TextAlign.center, style: theme.textTheme.titleLarge),
                ),
                IconButton.outlined(
                  onPressed: _copies < 50 ? () => setState(() => _copies++) : null,
                  icon: const Icon(Icons.add),
                ),
                const Spacer(),
                Text('$_sheets sheet${_sheets == 1 ? '' : 's'}',
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
              ],
            ),
            label('Color'),
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'color', label: Text('Color'), icon: Icon(Icons.palette_outlined)),
                ButtonSegment(value: 'monochrome', label: Text('B&W'), icon: Icon(Icons.contrast)),
              ],
              selected: {_color},
              onSelectionChanged: (v) => setState(() => _color = v.first),
            ),
            label('Sides'),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'Double-sided flips on the paper\'s long or short edge. With 2 per sheet or slides, '
                'a book-style flip is the short edge.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
            SegmentedButton<Duplex>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: Duplex.simplex, label: Text('Single')),
                ButtonSegment(value: Duplex.long, label: Text('Long edge')),
                ButtonSegment(value: Duplex.short, label: Text('Short edge')),
              ],
              selected: {_duplex},
              onSelectionChanged: (v) => setState(() => _duplex = v.first),
            ),
            label('Pages per sheet'),
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 1, label: Text('1'), icon: Icon(Icons.crop_portrait)),
                ButtonSegment(value: 2, label: Text('2'), icon: Icon(Icons.view_column_outlined)),
                ButtonSegment(value: 4, label: Text('4'), icon: Icon(Icons.grid_view)),
              ],
              selected: {_perSheet},
              onSelectionChanged: (v) => setState(() => _perSheet = v.first),
            ),
            label('Paper'),
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'A4', label: Text('A4')),
                ButtonSegment(value: 'Letter', label: Text('Letter')),
              ],
              selected: {_paper},
              onSelectionChanged: (v) => setState(() => _paper = v.first),
            ),
            label('Pages'),
            TextField(
              controller: _range,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'all or 1-3,5',
                errorText: _rangeValid ? null : 'Use "all" or ranges like 1-3,5',
              ),
            ),
            label('Message to customer (optional)'),
            TextField(
              controller: _message,
              maxLength: 200,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'e.g. Printed single-sided, double-sided unavailable today'),
            ),
            if (_error != null) Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                    onPressed: _saving ? null : () => _save(approve: false),
                    child: const Text('Save'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                    onPressed: _saving || !job.fileAvailable ? null : () => _save(approve: true),
                    icon: _saving
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.print),
                    label: const Text('Save & Approve'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
