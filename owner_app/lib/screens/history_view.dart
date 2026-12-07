import 'package:flutter/material.dart';

import '../api/print_api.dart';
import '../app_scope.dart';
import '../app_state.dart';
import '../models/print_job.dart';
import '../widgets/history_card.dart';

/// Tab 2: Active (queued, printing) · Done · Issues (failed, rejected).
///
/// Active comes from the live job list. Done and Issues can grow to hundreds of
/// jobs, so they are loaded from the server 10 at a time with a pager.
class HistoryView extends StatefulWidget {
  const HistoryView({super.key});

  @override
  State<HistoryView> createState() => _HistoryViewState();
}

class _HistoryViewState extends State<HistoryView> {
  static const _pageSize = 10;

  HistoryFilter _filter = HistoryFilter.active;
  final Map<HistoryFilter, int> _page = {HistoryFilter.done: 1, HistoryFilter.issues: 1};
  final ScrollController _scroll = ScrollController();

  HistoryPage? _data;
  HistoryFilter? _dataFilter;
  bool _loading = false;
  String? _error;

  /// What the shown page was loaded for; a different key means reload.
  String? _requestedKey;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  int _countFor(AppState state, HistoryFilter filter) => switch (filter) {
        HistoryFilter.active => state.history(HistoryFilter.active).length,
        HistoryFilter.done => state.doneCount,
        HistoryFilter.issues => state.issuesCount,
      };

  /// Changes when the page should be fetched again: another tab or page, or
  /// the number of done / failed / rejected jobs moved (new job, retry, delete).
  String _keyFor(AppState state) => '${_filter.name}|${_page[_filter]}|${_countFor(state, _filter)}|${state.baseUrl}';

  Future<void> _load(String key) async {
    final state = AppScope.read(context);
    final filter = _filter;
    final page = _page[filter] ?? 1;
    _requestedKey = key;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await state.fetchHistory(filter, page);
      if (!mounted || _requestedKey != key) return;
      setState(() {
        _data = result;
        _dataFilter = filter;
        _loading = false;
        // The server moves us back if the page no longer exists (e.g. after deleting).
        if (result.page != page) {
          _page[filter] = result.page;
          _requestedKey = _keyFor(state);
        }
      });
    } on ApiException catch (e) {
      if (!mounted || _requestedKey != key) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    }
  }

  void _goToPage(int page) {
    setState(() => _page[_filter] = page);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _refresh() async {
    final state = AppScope.read(context);
    await state.refresh();
    if (_filter != HistoryFilter.active && mounted) await _load(_keyFor(state));
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final theme = Theme.of(context);
    final paged = _filter != HistoryFilter.active;

    if (paged) {
      final key = _keyFor(state);
      if (key != _requestedKey && state.phase == AppPhase.unlocked) {
        _requestedKey = key;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _requestedKey == key) _load(key);
        });
      }
    }

    final showingData = paged && _data != null && _dataFilter == _filter;
    final items = paged ? (showingData ? _data!.jobs : const <PrintJob>[]) : state.history(HistoryFilter.active);
    final emptyText = switch (_filter) {
      HistoryFilter.active => 'Nothing printing right now.',
      HistoryFilter.done => 'No finished prints yet.',
      HistoryFilter.issues => 'No failed or rejected jobs.',
    };

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<HistoryFilter>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: HistoryFilter.active, label: Text('Active (${_countFor(state, HistoryFilter.active)})')),
                ButtonSegment(value: HistoryFilter.done, label: Text('Done (${_countFor(state, HistoryFilter.done)})')),
                ButtonSegment(value: HistoryFilter.issues, label: Text('Issues (${_countFor(state, HistoryFilter.issues)})')),
              ],
              selected: {_filter},
              onSelectionChanged: (selection) {
                setState(() => _filter = selection.first);
                if (_scroll.hasClients) _scroll.jumpTo(0);
              },
            ),
          ),
        ),
        SizedBox(height: 2, child: paged && _loading && showingData ? const LinearProgressIndicator() : null),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                if (paged && !showingData && _error == null)
                  const Padding(padding: EdgeInsets.only(top: 80), child: Center(child: CircularProgressIndicator()))
                else if (paged && _error != null && !showingData)
                  _Message(icon: Icons.cloud_off_outlined, text: _error!, actionLabel: 'Try again', onAction: _refresh)
                else if (items.isEmpty)
                  _Message(icon: Icons.inventory_2_outlined, text: emptyText)
                else ...[
                  for (final job in items)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: HistoryCard(key: ValueKey(job.id), job: job),
                    ),
                  if (showingData && _data!.pages > 1)
                    _Pager(
                      page: _data!.page,
                      pages: _data!.pages,
                      total: _data!.total,
                      pageSize: _pageSize,
                      enabled: !_loading,
                      onPage: _goToPage,
                    ),
                ],
                if (state.lastUpdated != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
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

/// ‹  Page 2 of 5  ›  with "11–20 of 47" underneath.
class _Pager extends StatelessWidget {
  const _Pager({
    required this.page,
    required this.pages,
    required this.total,
    required this.pageSize,
    required this.enabled,
    required this.onPage,
  });

  final int page;
  final int pages;
  final int total;
  final int pageSize;
  final bool enabled;
  final ValueChanged<int> onPage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final from = (page - 1) * pageSize + 1;
    final to = (page * pageSize) > total ? total : page * pageSize;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton.outlined(
            tooltip: 'Previous page',
            onPressed: enabled && page > 1 ? () => onPage(page - 1) : null,
            icon: const Icon(Icons.chevron_left),
          ),
          const SizedBox(width: 16),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Page $page of $pages', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
              Text('$from–$to of $total',
                  style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
          const SizedBox(width: 16),
          IconButton.outlined(
            tooltip: 'Next page',
            onPressed: enabled && page < pages ? () => onPage(page + 1) : null,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text, this.actionLabel, this.onAction});
  final IconData icon;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 80),
      child: Column(
        children: [
          Icon(icon, size: 56, color: theme.colorScheme.outlineVariant),
          const SizedBox(height: 12),
          Text(text,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          if (actionLabel != null) ...[
            const SizedBox(height: 8),
            TextButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ],
      ),
    );
  }
}
