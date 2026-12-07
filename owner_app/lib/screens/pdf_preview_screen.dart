import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../app_scope.dart';
import '../models/print_job.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../widgets/edit_job_sheet.dart';
import '../widgets/job_actions.dart';
import '../widgets/spec_chips.dart';

/// Greyscale colour matrix (Rec. 709 luma) for previewing B&W jobs.
const _greyscale = ColorFilter.matrix(<double>[
  0.2126, 0.7152, 0.0722, 0, 0, //
  0.2126, 0.7152, 0.0722, 0, 0, //
  0.2126, 0.7152, 0.0722, 0, 0, //
  0, 0, 0, 1, 0, //
]);

/// What decides the "as printed" layout; a change means the PDF must be reloaded.
String _layoutKey(PrintJob job) => '${job.pageRange}|${job.pagesPerSheet}|${job.paperSize}';

/// Full-screen PDF check with a sticky Reject / Approve & Print bar.
/// "As printed" shows each printed side (range and pages-per-sheet applied,
/// greyscale for B&W); "Original" shows the uploaded file.
class PdfPreviewScreen extends StatefulWidget {
  const PdfPreviewScreen({super.key, required this.jobId, required this.initialJob, this.siblingIds = const []});
  final int jobId;
  final PrintJob initialJob;

  /// Other files of the same request, for ‹ File 2 of 3 › paging (empty for one file).
  final List<int> siblingIds;

  @override
  State<PdfPreviewScreen> createState() => _PdfPreviewScreenState();
}

class _PdfPreviewScreenState extends State<PdfPreviewScreen> {
  late Future<Uint8List> _bytes;
  Widget? _viewer; // built once per load so 3 s polling rebuilds never reload the PDF
  bool _asPrinted = true;
  late String _loadedKey;

  @override
  void initState() {
    super.initState();
    _bytes = _fetch(widget.initialJob);
  }

  Future<Uint8List> _fetch(PrintJob job) {
    _loadedKey = _layoutKey(job);
    return AppScope.read(context).fetchPreview(job, asPrinted: _asPrinted);
  }

  PrintJob get _currentJob => AppScope.read(context).jobById(widget.jobId) ?? widget.initialJob;

  void _reload() => setState(() {
        _viewer = null;
        _bytes = _fetch(_currentJob);
      });

  void _setMode(bool asPrinted) {
    if (asPrinted == _asPrinted) return;
    _asPrinted = asPrinted;
    _reload();
  }

  int get _position => widget.siblingIds.indexOf(widget.jobId);

  void _goTo(int index) {
    if (index < 0 || index >= widget.siblingIds.length) return;
    final id = widget.siblingIds[index];
    final next = AppScope.read(context).jobById(id);
    if (next == null) return;
    Navigator.of(context).pushReplacement(PageRouteBuilder<void>(
      pageBuilder: (_, __, ___) => PdfPreviewScreen(jobId: id, initialJob: next, siblingIds: widget.siblingIds),
      transitionDuration: Duration.zero,
    ));
  }

  /// After handling one file, move on to the next file of the request that is
  /// still waiting, or close the preview when none is left.
  void _afterAction() {
    final state = AppScope.read(context);
    for (var i = 0; i < widget.siblingIds.length; i++) {
      final index = (_position + 1 + i) % widget.siblingIds.length;
      final candidate = state.jobById(widget.siblingIds[index]);
      if (candidate != null && candidate.id != widget.jobId && candidate.status == JobStatus.pendingApproval) {
        _goTo(index);
        return;
      }
    }
    Navigator.of(context).pop();
  }

  Future<void> _approve(PrintJob job) async {
    final ok = await JobActions.approve(context, job);
    if (ok && mounted) _afterAction();
  }

  Future<void> _reject(PrintJob job) async {
    final ok = await JobActions.reject(context, job);
    if (ok && mounted) _afterAction();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final job = state.jobById(widget.jobId) ?? widget.initialJob;
    final theme = Theme.of(context);
    final tones = Tones.of(context);
    final busy = state.busyIds.contains(job.id);
    final pending = job.status == JobStatus.pendingApproval;
    // The owner edited range / pages per sheet / paper: refresh the as-printed view.
    if (_asPrinted && _layoutKey(job) != _loadedKey) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _layoutKey(_currentJob) != _loadedKey) _reload();
      });
    }
    final sheets = job.totalSheets;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(job.customerName, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
            Text('${job.originalFilename} · ${job.pageCount} page${job.pageCount == 1 ? '' : 's'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
        ),
        actions: [
          if (widget.siblingIds.length > 1) ...[
            IconButton(
              tooltip: 'Previous file',
              onPressed: _position > 0 ? () => _goTo(_position - 1) : null,
              icon: const Icon(Icons.chevron_left),
            ),
            Text('${_position + 1}/${widget.siblingIds.length}',
                style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800)),
            IconButton(
              tooltip: 'Next file',
              onPressed: _position < widget.siblingIds.length - 1 ? () => _goTo(_position + 1) : null,
              icon: const Icon(Icons.chevron_right),
            ),
          ],
          if (job.canDownload)
            IconButton(
              tooltip: 'Download PDF',
              onPressed: () => JobActions.download(context, job),
              icon: const Icon(Icons.download_outlined),
            ),
          if (pending)
            IconButton(
              tooltip: 'Edit settings',
              onPressed: busy ? null : () => showEditJobSheet(context, job),
              icon: const Icon(Icons.tune),
            ),
          if (widget.siblingIds.length <= 1)
            Padding(padding: const EdgeInsets.only(right: 12), child: CodePill(code: job.displayCode)),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(56),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Total: ${sheetsLabel(sheets)} · ${formatRm(job.priceCents)}',
                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                      Text(
                        _asPrinted
                            ? 'Each page here is one printed side${job.copies > 1 ? ' · ×${job.copies} copies' : ''}'
                            : 'The file as uploaded',
                        style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: const [
                    ButtonSegment(value: true, label: Text('As printed')),
                    ButtonSegment(value: false, label: Text('Original')),
                  ],
                  selected: {_asPrinted},
                  onSelectionChanged: (v) => _setMode(v.first),
                ),
              ],
            ),
          ),
        ),
      ),
      body: FutureBuilder<Uint8List>(
        future: _bytes,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError || snapshot.data == null) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.broken_image_outlined, size: 56, color: theme.colorScheme.outlineVariant),
                    const SizedBox(height: 12),
                    Text('${snapshot.error ?? 'Could not load the PDF'}', textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(onPressed: _reload, icon: const Icon(Icons.refresh), label: const Text('Try again')),
                  ],
                ),
              ),
            );
          }
          final viewer = _viewer ??= PdfViewer.data(
            snapshot.data!,
            // A distinct name per load so pdfrx never reuses the other layout.
            sourceName: 'printnow-job-${job.id}-${_asPrinted ? 'printed' : 'original'}-$_loadedKey.pdf',
          );
          return ColoredBox(
            color: theme.colorScheme.surfaceContainerHighest,
            child: _asPrinted && !job.isColor ? ColorFiltered(colorFilter: _greyscale, child: viewer) : viewer,
          );
        },
      ),
      bottomNavigationBar: Material(
        elevation: 8,
        color: theme.colorScheme.surfaceContainer,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SpecChips(job: job),
                if (job.customerNote.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text('Note: ${job.customerNote}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: tones.violet, fontWeight: FontWeight.w600)),
                ],
                const SizedBox(height: 12),
                if (pending)
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: tones.rose,
                            side: BorderSide(color: tones.rose.withValues(alpha: 0.5)),
                            minimumSize: const Size.fromHeight(50),
                          ),
                          onPressed: busy ? null : () => _reject(job),
                          icon: const Icon(Icons.block),
                          label: Text(widget.siblingIds.length > 1 ? 'Reject file' : 'Reject'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                          onPressed: busy || !job.fileAvailable ? null : () => _approve(job),
                          icon: busy
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.print),
                          label: Text(busy ? 'Working…' : (widget.siblingIds.length > 1 ? 'Approve file' : 'Approve & Print')),
                        ),
                      ),
                    ],
                  )
                else
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Text('This request is now '),
                      StatusChip(status: job.status),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
