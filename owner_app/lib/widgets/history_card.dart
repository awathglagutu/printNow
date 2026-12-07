import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models/print_job.dart';
import '../theme.dart';
import '../utils/format.dart';
import 'job_actions.dart';
import 'spec_chips.dart';
import 'triage_card.dart';

class HistoryCard extends StatelessWidget {
  const HistoryCard({super.key, required this.job});
  final PrintJob job;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final tones = Tones.of(context);
    final theme = Theme.of(context);
    final busy = state.busyIds.contains(job.id);
    final color = job.isColor ? 'COLOR' : 'B&W';
    final printer = job.printerName == 'default' ? 'default printer' : job.printerName;
    final sides = (job.isDouble ? 'double-sided' : 'single-sided') +
        (job.pagesPerSheet > 1 ? ' · ${job.pagesPerSheet}/sheet' : '');
    final problem = switch (job.status) {
      JobStatus.failed => '${job.errorMessage ?? 'Printing failed'}'
          '${job.canDownload ? '\nDownload the file to print it by hand, then tap “Printed by hand”.' : ''}',
      JobStatus.rejected => job.rejectionReason?.isNotEmpty == true ? 'Rejected: ${job.rejectionReason}' : 'Rejected (no reason given)',
      _ => null,
    };

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (job.status.isPrinting) LinearProgressIndicator(minHeight: 3, color: tones.blue),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                JobHeader(job: job, trailing: StatusChip(status: job.status)),
                const SizedBox(height: 10),
                Text(
                  '${job.pagesPerCopyCount} pg × ${job.copies} = ${sheetsLabel(job.totalSheets)} · $color · $sides · ${job.paperSize}'
                  '${job.hasCustomRange ? ' · pages ${job.pageRange}' : ''} · $printer',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 4),
                Text(
                  job.status == JobStatus.rejected ? '${formatRm(job.priceCents)} · not charged' : formatRm(job.priceCents),
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    color: job.status == JobStatus.rejected ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.primary,
                  ),
                ),
                if (problem != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: tones.soft(tones.rose), borderRadius: BorderRadius.circular(10)),
                    child: Text(problem, style: TextStyle(color: tones.rose, fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
                ],
                if (job.adjustments.isNotEmpty || job.ownerMessage.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  AdjustmentsCallout(job: job, prefix: 'Changed'),
                ],
                if (job.printNote.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(job.printNote, style: TextStyle(color: tones.amber, fontWeight: FontWeight.w600, fontSize: 12)),
                ],
                if (job.status == JobStatus.finalCheck) ...[
                  const SizedBox(height: 10),
                  Text('Printed. Check the pages, then mark it checked so the customer knows it\'s on its way.',
                      style: TextStyle(color: tones.violet, fontWeight: FontWeight.w600, fontSize: 12)),
                ],
                if (job.canComplete) ...[
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                      backgroundColor: job.status == JobStatus.finalCheck ? tones.violet : null,
                    ),
                    onPressed: busy ? null : () => JobActions.complete(context, job),
                    icon: busy
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.task_alt),
                    label: Text(job.status == JobStatus.failed ? 'Printed by hand · Mark done' : 'Mark checked'),
                  ),
                ],
                const SizedBox(height: 6),
                Row(
                  children: [
                    if (!job.fileAvailable && job.status != JobStatus.queued)
                      SpecChip(
                        label: 'File purged',
                        icon: Icons.auto_delete_outlined,
                        foreground: theme.colorScheme.onSurfaceVariant,
                        background: theme.colorScheme.surfaceContainerHighest,
                      ),
                    if (job.status == JobStatus.queued)
                      Flexible(
                        child: Text(state.flipJob != null ? 'Waiting for the flip to finish…' : 'Waiting for printer…',
                            style: TextStyle(color: tones.amber, fontWeight: FontWeight.w600)),
                      ),
                    if (job.status == JobStatus.awaitingFlip)
                      Flexible(
                        child: Text('Flip the stack, then tap Backs ready',
                            style: TextStyle(color: tones.amber, fontWeight: FontWeight.w600, fontSize: 12)),
                      ),
                    const Spacer(),
                    if (job.canDownload)
                      IconButton(
                        tooltip: 'Download PDF',
                        onPressed: () => JobActions.download(context, job),
                        icon: const Icon(Icons.download_outlined),
                      ),
                    if (job.canReprintBacks)
                      TextButton(
                        onPressed: busy ? null : () => JobActions.reprintBacks(context, job),
                        child: const Text('Backs only'),
                      ),
                    if (job.canRetry)
                      TextButton.icon(
                        onPressed: busy ? null : () => JobActions.retry(context, job),
                        icon: const Icon(Icons.replay, size: 18),
                        label: Text(job.isDouble ? 'All' : 'Reprint'),
                      ),
                    IconButton(
                      tooltip: 'Delete',
                      onPressed: busy || job.status.isPrinting ? null : () => JobActions.delete(context, job),
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
