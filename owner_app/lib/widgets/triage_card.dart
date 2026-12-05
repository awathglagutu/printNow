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

/// A pending request with Preview / Reject / Approve & Print.
class TriageCard extends StatelessWidget {
  const TriageCard({super.key, required this.job});
  final PrintJob job;

  void _openPreview(BuildContext context) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PdfPreviewScreen(jobId: job.id, initialJob: job)));
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final tones = Tones.of(context);
    final busy = state.busyIds.contains(job.id);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: job.fileAvailable ? () => _openPreview(context) : null,
        child: Container(
          decoration: BoxDecoration(border: Border(left: BorderSide(color: tones.amber, width: 4))),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              JobHeader(job: job),
              const SizedBox(height: 12),
              SpecChips(job: job),
              if (job.customerNote.isNotEmpty) ...[const SizedBox(height: 10), NoteCallout(note: job.customerNote)],
              if (job.adjustments.isNotEmpty || job.ownerMessage.isNotEmpty) ...[
                const SizedBox(height: 8),
                AdjustmentsCallout(job: job),
              ],
              if (!job.fileAvailable) ...[
                const SizedBox(height: 10),
                Text('Staged file is missing — this request can only be rejected.',
                    style: TextStyle(color: tones.rose, fontWeight: FontWeight.w600)),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  IconButton.outlined(
                    tooltip: 'Preview PDF',
                    onPressed: job.fileAvailable ? () => _openPreview(context) : null,
                    icon: const Icon(Icons.visibility_outlined),
                  ),
                  const SizedBox(width: 4),
                  IconButton.outlined(
                    tooltip: 'Edit settings',
                    onPressed: busy ? null : () => showEditJobSheet(context, job),
                    icon: const Icon(Icons.tune),
                  ),
                  const SizedBox(width: 4),
                  TextButton(
                    style: TextButton.styleFrom(foregroundColor: tones.rose),
                    onPressed: busy ? null : () => JobActions.reject(context, job),
                    child: const Text('Reject'),
                  ),
                  const Spacer(),
                  FilledButton.icon(
                    onPressed: busy || !job.fileAvailable ? null : () => JobActions.approve(context, job),
                    icon: busy
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.print),
                    label: Text(busy ? 'Working…' : 'Approve & Print'),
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
