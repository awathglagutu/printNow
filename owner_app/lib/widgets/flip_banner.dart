import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../models/print_job.dart';
import '../theme.dart';
import '../utils/format.dart';
import 'job_actions.dart';

const defaultReloadHint =
    'Take the printed stack out without changing its order and reload it the way you did during calibration.';

String reloadHintFor(PrintJob job, String savedHint) {
  final hint = savedHint.isEmpty ? defaultReloadHint : savedHint;
  return job.duplex == Duplex.short ? '$hint (This job flips on the short edge.)' : hint;
}

/// Shown above every tab while a double-sided job is between its passes.
class FlipBanner extends StatelessWidget {
  const FlipBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final job = state.flipJob;
    if (job == null) return const SizedBox.shrink();
    final tones = Tones.of(context);
    final theme = Theme.of(context);
    final flipping = job.status == JobStatus.awaitingFlip;
    final color = flipping ? tones.amber : tones.blue;
    final busy = state.busyIds.contains(job.id);
    final waiting = state.queuedBehindFlip;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Material(
        color: tones.soft(color),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: color.withValues(alpha: 0.35)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!flipping) LinearProgressIndicator(minHeight: 3, color: color),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(flipping ? Icons.flip : Icons.print, color: color),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          flipping
                              ? 'Flip needed · ${job.customerName} · ${job.totalSheets} sheet${job.totalSheets == 1 ? '' : 's'}'
                              : 'Printing side 2 for ${job.customerName}…',
                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: color),
                        ),
                      ),
                    ],
                  ),
                  if (flipping) ...[
                    const SizedBox(height: 6),
                    Text(reloadHintFor(job, state.duplexSettings.reloadHint), style: theme.textTheme.bodySmall),
                  ],
                  if (waiting > 0) ...[
                    const SizedBox(height: 4),
                    Text('$waiting approved job${waiting == 1 ? '' : 's'} waiting until this finishes.',
                        style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  ],
                  if (flipping) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        TextButton(
                          onPressed: busy ? null : () => JobActions.flipCancel(context, job),
                          child: const Text('Cancel backs'),
                        ),
                        const Spacer(),
                        FilledButton.icon(
                          onPressed: busy ? null : () => JobActions.flipReady(context, job),
                          icon: busy
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.check),
                          label: const Text('Backs ready'),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Big prompt that pops up the moment side 1 finishes.
Future<void> showFlipSheet(BuildContext context, PrintJob job) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheetContext) {
      final state = AppScope.of(sheetContext);
      final current = state.jobById(job.id) ?? job;
      final theme = Theme.of(sheetContext);
      final tones = Tones.of(sheetContext);
      final stillWaiting = current.status == JobStatus.awaitingFlip;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(Icons.flip, size: 48, color: tones.amber),
              const SizedBox(height: 12),
              Text('Side 1 is done', textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text('${current.customerName} · ${current.originalFilename} · ${sheetsLabel(current.totalSheets)}',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: tones.soft(tones.amber), borderRadius: BorderRadius.circular(14)),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline, color: tones.amber),
                    const SizedBox(width: 10),
                    Expanded(child: Text(reloadHintFor(current, state.duplexSettings.reloadHint))),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54)),
                onPressed: !stillWaiting
                    ? null
                    : () async {
                        final ok = await JobActions.flipReady(sheetContext, current);
                        if (ok && sheetContext.mounted) Navigator.pop(sheetContext);
                      },
                icon: const Icon(Icons.print),
                label: Text(stillWaiting ? 'Backs ready → print side 2' : current.status.label),
              ),
              const SizedBox(height: 8),
              TextButton(onPressed: () => Navigator.pop(sheetContext), child: const Text('Later')),
            ],
          ),
        ),
      );
    },
  );
}
