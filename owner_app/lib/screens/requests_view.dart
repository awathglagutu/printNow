import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../app_state.dart';
import '../theme.dart';
import '../utils/format.dart';
import '../widgets/triage_card.dart';
import '../widgets/url_sheet.dart';

/// Tab 1: pending_approval requests, oldest first (first come, first served).
class RequestsView extends StatelessWidget {
  const RequestsView({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final pending = state.pendingJobs;
    final batches = state.pendingBatches;
    final tones = Tones.of(context);
    final theme = Theme.of(context);

    final header = <Widget>[
      if (state.hostStatus == HostStatus.dryRun && state.dryRunReminders)
        _Banner(
          icon: Icons.science_outlined,
          color: tones.amber,
          text: 'Dry run is on — approved jobs are simulated, nothing prints.',
        ),
      if (state.serverOutdated)
        _Banner(
          icon: Icons.system_update_alt,
          color: tones.rose,
          text: 'Your PC is running an older PrintNow server (${state.health?.version ?? '?'}), so requests with '
              'several files won\'t work. Close the old “Remote Print Server” window and run start.bat again.',
        ),
      if (state.hostStatus == HostStatus.offline)
        _Banner(
          icon: Icons.cloud_off,
          color: tones.rose,
          text: state.loadError ?? 'Host offline.',
          actionLabel: 'Change URL',
          onAction: () => showUrlEditSheet(context),
        ),
      if (pending.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
          child: Text(
            '${batches.length} request${batches.length == 1 ? '' : 's'} · ${filesLabel(pending.length)} · '
            '${sheetsLabel(pending.fold<int>(0, (sum, j) => sum + j.totalSheets))} · '
            '${formatRm(batches.fold<int>(0, (sum, b) => sum + b.totalCents))}',
            style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
    ];

    return RefreshIndicator(
      onRefresh: state.refresh,
      child: !state.hasLoadedOnce && state.loadError == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                for (final w in header) Padding(padding: const EdgeInsets.only(bottom: 10), child: w),
                if (pending.isEmpty)
                  _EmptyState(offline: state.hostStatus == HostStatus.offline)
                else
                  for (final batch in batches)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: BatchCard(key: ValueKey(batch.code), batch: batch),
                    ),
              ],
            ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.color, required this.text, this.actionLabel, this.onAction});
  final IconData icon;
  final Color color;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final tones = Tones.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(color: tones.soft(color), borderRadius: BorderRadius.circular(14)),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(color: color, fontWeight: FontWeight.w600))),
          if (actionLabel != null)
            TextButton(onPressed: onAction, style: TextButton.styleFrom(foregroundColor: color), child: Text(actionLabel!)),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.offline});
  final bool offline;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 80),
      child: Column(
        children: [
          Icon(offline ? Icons.cloud_off_outlined : Icons.task_alt, size: 64, color: theme.colorScheme.outlineVariant),
          const SizedBox(height: 16),
          Text(offline ? 'Can\'t reach your PC' : 'All caught up',
              style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(
            offline ? 'Pull down to retry once the PC and tunnel are running.' : 'New print requests will appear here.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
