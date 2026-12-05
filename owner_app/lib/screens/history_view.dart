import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../app_state.dart';
import '../widgets/history_card.dart';

/// Tab 2: Active (queued, printing) · Done · Issues (failed, rejected).
class HistoryView extends StatefulWidget {
  const HistoryView({super.key});

  @override
  State<HistoryView> createState() => _HistoryViewState();
}

class _HistoryViewState extends State<HistoryView> {
  HistoryFilter _filter = HistoryFilter.active;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final theme = Theme.of(context);
    final items = state.history(_filter);
    int count(HistoryFilter f) => state.history(f).length;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<HistoryFilter>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: HistoryFilter.active, label: Text('Active (${count(HistoryFilter.active)})')),
                ButtonSegment(value: HistoryFilter.done, label: Text('Done (${count(HistoryFilter.done)})')),
                ButtonSegment(value: HistoryFilter.issues, label: Text('Issues (${count(HistoryFilter.issues)})')),
              ],
              selected: {_filter},
              onSelectionChanged: (selection) => setState(() => _filter = selection.first),
            ),
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: state.refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                if (items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 80),
                    child: Column(
                      children: [
                        Icon(Icons.inventory_2_outlined, size: 56, color: theme.colorScheme.outlineVariant),
                        const SizedBox(height: 12),
                        Text(
                          switch (_filter) {
                            HistoryFilter.active => 'Nothing printing right now.',
                            HistoryFilter.done => 'No finished prints yet.',
                            HistoryFilter.issues => 'No failed or rejected jobs.',
                          },
                          style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  )
                else
                  for (final job in items)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: HistoryCard(key: ValueKey(job.id), job: job),
                    ),
                if (state.lastUpdated != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Updated ${TimeOfDay.fromDateTime(state.lastUpdated!).format(context)}',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
