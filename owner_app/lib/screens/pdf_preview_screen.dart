import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../app_scope.dart';
import '../models/print_job.dart';
import '../theme.dart';
import '../widgets/edit_job_sheet.dart';
import '../widgets/job_actions.dart';
import '../widgets/spec_chips.dart';

/// Full-screen PDF check with a sticky Reject / Approve & Print bar.
class PdfPreviewScreen extends StatefulWidget {
  const PdfPreviewScreen({super.key, required this.jobId, required this.initialJob});
  final int jobId;
  final PrintJob initialJob;

  @override
  State<PdfPreviewScreen> createState() => _PdfPreviewScreenState();
}

class _PdfPreviewScreenState extends State<PdfPreviewScreen> {
  late Future<Uint8List> _bytes;
  Widget? _viewer; // built once so 3 s polling rebuilds never reload the PDF

  @override
  void initState() {
    super.initState();
    _bytes = AppScope.read(context).fetchPreview(widget.initialJob);
  }

  void _reload() => setState(() {
        _viewer = null;
        _bytes = AppScope.read(context).fetchPreview(widget.initialJob);
      });

  Future<void> _approve(PrintJob job) async {
    final ok = await JobActions.approve(context, job);
    if (ok && mounted) Navigator.of(context).pop();
  }

  Future<void> _reject(PrintJob job) async {
    final ok = await JobActions.reject(context, job);
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final job = state.jobById(widget.jobId) ?? widget.initialJob;
    final theme = Theme.of(context);
    final tones = Tones.of(context);
    final busy = state.busyIds.contains(job.id);
    final pending = job.status == JobStatus.pendingApproval;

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
          if (pending)
            IconButton(
              tooltip: 'Edit settings',
              onPressed: busy ? null : () => showEditJobSheet(context, job),
              icon: const Icon(Icons.tune),
            ),
          Padding(padding: const EdgeInsets.only(right: 12), child: CodePill(code: job.displayCode)),
        ],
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
          return ColoredBox(
            color: theme.colorScheme.surfaceContainerHighest,
            child: _viewer ??= PdfViewer.data(snapshot.data!, sourceName: 'printnow-job-${job.id}.pdf'),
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
                          label: const Text('Reject'),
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
                          label: Text(busy ? 'Working…' : 'Approve & Print'),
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
