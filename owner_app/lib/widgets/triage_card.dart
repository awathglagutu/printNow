import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models/print_job.dart';
import '../screens/pdf_preview_screen.dart';
import '../theme.dart';
import '../utils/format.dart';
import 'edit_job_sheet.dart';
import 'job_actions.dart';
import 'spec_chips.dart';

/// Shared header: bold customer name + file on the left, time and code on the right.
class JobHeader extends StatelessWidget {
  const JobHeader({super.key, required this.job, this.trailing});
  final PrintJob job;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(job.customerName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              if (job.customerRoom.isNotEmpty) RoomLine(room: job.customerRoom),
              const SizedBox(height: 2),
              Row(
                children: [
                  Icon(Icons.description_outlined, size: 14, color: theme.colorScheme.onSurfaceVariant),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(job.originalFilename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (trailing != null) ...[trailing!, const SizedBox(height: 6)],
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(timeAgo(job.createdAt),
                    style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                const SizedBox(width: 6),
                CodePill(code: job.displayCode),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

/// Delivery location under the customer's name, e.g. "Block A 101".
class RoomLine extends StatelessWidget {
  const RoomLine({super.key, required this.room});
  final String room;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          Icon(Icons.location_on_outlined, size: 14, color: color),
          const SizedBox(width: 3),
          Flexible(
            child: Text(room,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }
}

/// "You changed: Color: Color → B&W" plus the message to the customer.
class AdjustmentsCallout extends StatelessWidget {
  const AdjustmentsCallout({super.key, required this.job, this.prefix = 'You changed'});
  final PrintJob job;
  final String prefix;

  @override
  Widget build(BuildContext context) {
    if (job.adjustments.isEmpty && job.ownerMessage.isEmpty) return const SizedBox.shrink();
    final tones = Tones.of(context);
    final style = TextStyle(color: tones.violet, fontSize: 12, fontWeight: FontWeight.w600);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tones.violet.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (job.adjustments.isNotEmpty)
            Text('$prefix: ${job.adjustments.map((a) => a.label).join(' · ')}', style: style),
          if (job.ownerMessage.isNotEmpty)
            Text('Message to customer: “${job.ownerMessage}”', style: style.copyWith(fontStyle: FontStyle.italic)),
        ],
      ),
    );
  }
}

class NoteCallout extends StatelessWidget {
  const NoteCallout({super.key, required this.note});
  final String note;

  @override
  Widget build(BuildContext context) {
    final tones = Tones.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: tones.soft(tones.violet), borderRadius: BorderRadius.circular(12)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.sticky_note_2_outlined, size: 16, color: tones.violet),
          const SizedBox(width: 8),
          Expanded(child: Text(note, style: TextStyle(color: tones.violet, fontWeight: FontWeight.w600))),
        ],
      ),
    );
  }
}

void openPreview(BuildContext context, PrintJob job, {List<PrintJob> siblings = const []}) {
  Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => PdfPreviewScreen(
      jobId: job.id,
      initialJob: job,
      siblingIds: siblings.length > 1 ? [for (final j in siblings) j.id] : const [],
    ),
  ));
}

/// One customer request (1-5 files). Each waiting file shows its own settings,
/// price and actions; the footer approves or rejects the whole request.
class BatchCard extends StatelessWidget {
  const BatchCard({super.key, required this.batch});
  final PrintBatch batch;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final tones = Tones.of(context);
    final theme = Theme.of(context);
    final first = batch.first;
    final busy = batch.files.any((j) => state.busyIds.contains(j.id));
    final many = batch.files.length > 1;
    final waitingText = batch.files.length == batch.fileCount
        ? filesLabel(batch.fileCount)
        : '${batch.files.length} of ${batch.fileCount} files waiting';

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(border: Border(left: BorderSide(color: tones.amber, width: 4))),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(first.customerName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                      if (first.customerRoom.isNotEmpty) RoomLine(room: first.customerRoom),
                      const SizedBox(height: 2),
                      Text(waitingText,
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    CodePill(code: batch.code),
                    const SizedBox(height: 4),
                    Text(timeAgo(first.createdAt),
                        style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  ],
                ),
              ],
            ),
            if (first.customerNote.isNotEmpty) ...[const SizedBox(height: 10), NoteCallout(note: first.customerNote)],
            const SizedBox(height: 10),
            for (final job in batch.files) ...[
              _BatchFileTile(job: job, siblings: batch.files, showApprove: many),
              const SizedBox(height: 8),
            ],
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${sheetsLabel(batch.totalSheets)} · customer pays (COD)',
                          style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                      Text(formatRm(batch.totalCents),
                          style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w800, color: theme.colorScheme.primary)),
                    ],
                  ),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: tones.rose),
                  onPressed: busy ? null : () => JobActions.rejectBatch(context, batch),
                  icon: const Icon(Icons.block, size: 18),
                  label: Text(many ? 'Reject all' : 'Reject'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            // Full width on its own row so it never gets clipped on narrow phones.
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              onPressed: busy || batch.files.every((j) => !j.fileAvailable)
                  ? null
                  : () => JobActions.approveBatch(context, batch),
              icon: busy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.print),
              label: Text(busy ? 'Working…' : (many ? 'Approve all & Print' : 'Approve & Print')),
            ),
          ],
        ),
      ),
    );
  }
}

class _BatchFileTile extends StatelessWidget {
  const _BatchFileTile({required this.job, required this.siblings, required this.showApprove});
  final PrintJob job;
  final List<PrintJob> siblings;
  final bool showApprove;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final tones = Tones.of(context);
    final theme = Theme.of(context);
    final busy = state.busyIds.contains(job.id);
    return Material(
      color: theme.colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: job.fileAvailable ? () => openPreview(context, job, siblings: siblings) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 22,
                    height: 22,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text('${job.batchIndex}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(job.originalFilename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(width: 8),
                  Text(formatRm(job.priceCents), style: const TextStyle(fontWeight: FontWeight.w800)),
                  const SizedBox(width: 4),
                ],
              ),
              const SizedBox(height: 8),
              SpecChips(job: job),
              if (job.adjustments.isNotEmpty || job.ownerMessage.isNotEmpty) ...[
                const SizedBox(height: 8),
                AdjustmentsCallout(job: job),
              ],
              if (!job.fileAvailable) ...[
                const SizedBox(height: 8),
                Text('Staged file is missing — this file can only be rejected.',
                    style: TextStyle(color: tones.rose, fontWeight: FontWeight.w600)),
              ],
              Row(
                children: [
                  IconButton(
                    tooltip: 'Preview PDF',
                    visualDensity: VisualDensity.compact,
                    onPressed: job.fileAvailable ? () => openPreview(context, job, siblings: siblings) : null,
                    icon: const Icon(Icons.visibility_outlined),
                  ),
                  IconButton(
                    tooltip: 'Edit settings',
                    visualDensity: VisualDensity.compact,
                    onPressed: busy ? null : () => showEditJobSheet(context, job),
                    icon: const Icon(Icons.tune),
                  ),
                  IconButton(
                    tooltip: 'Download PDF',
                    visualDensity: VisualDensity.compact,
                    onPressed: job.canDownload ? () => JobActions.download(context, job) : null,
                    icon: const Icon(Icons.download_outlined),
                  ),
                  // Takes the rest of the row and shrinks to fit on narrow phones
                  // or with large system font sizes, so the buttons never overflow.
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TextButton(
                              style: TextButton.styleFrom(
                                foregroundColor: tones.rose,
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                                visualDensity: VisualDensity.compact,
                              ),
                              onPressed: busy ? null : () => JobActions.reject(context, job),
                              child: const Text('Reject'),
                            ),
                            if (showApprove)
                              TextButton(
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 10),
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: busy || !job.fileAvailable ? null : () => JobActions.approve(context, job),
                                child: const Text('Approve'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
