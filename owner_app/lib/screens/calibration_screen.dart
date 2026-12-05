import 'package:flutter/material.dart';

import '../api/print_api.dart';
import '../app_scope.dart';
import '../models/print_job.dart';
import '../theme.dart';
import '../widgets/job_actions.dart';

/// Prints a 4-page test double-sided and asks two questions, so the server
/// knows whether to reverse and/or rotate the backs for this printer.
class CalibrationScreen extends StatefulWidget {
  const CalibrationScreen({super.key});

  @override
  State<CalibrationScreen> createState() => _CalibrationScreenState();
}

class _CalibrationScreenState extends State<CalibrationScreen> {
  int? _jobId;
  bool _starting = false;
  bool _saving = false;
  bool? _orderCorrect;
  bool? _upright;
  late final TextEditingController _hint;

  @override
  void initState() {
    super.initState();
    _hint = TextEditingController(text: AppScope.read(context).duplexSettings.reloadHint);
  }

  @override
  void dispose() {
    _hint.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() => _starting = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final job = await AppScope.read(context).startCalibration();
      if (mounted) setState(() => _jobId = job.id);
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _save() async {
    final state = AppScope.read(context);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final current = state.duplexSettings;
    final orderWrong = _orderCorrect == false;
    final upsideDown = _upright == false;
    setState(() => _saving = true);
    try {
      await state.updateDuplexSettings({
        // A wrong answer flips the current setting, so re-calibrating works too.
        'reverse_backs': current.reverseBacks != orderWrong,
        'rotate_backs': current.rotateBacks != upsideDown,
        'reload_hint': _hint.text.trim(),
        'mark_calibrated': true,
      });
      messenger.showSnackBar(SnackBar(
        content: Text(orderWrong || upsideDown
            ? 'Saved and corrected. Run the test once more to confirm it comes out right.'
            : 'Calibration saved. Double-sided jobs will use it.'),
      ));
      navigator.pop();
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final theme = Theme.of(context);
    final tones = Tones.of(context);
    final job = _jobId == null ? null : state.jobById(_jobId!);
    final status = job?.status;
    final finished = status == JobStatus.done || status == JobStatus.failed;

    Widget step(int number, String title, Widget body, {bool active = false, bool complete = false}) {
      final color = complete ? tones.emerald : (active ? theme.colorScheme.primary : theme.colorScheme.outline);
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 14,
                backgroundColor: color,
                child: complete
                    ? const Icon(Icons.check, size: 16, color: Colors.white)
                    : Text('$number', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 6),
                    body,
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    Widget yesNo(String question, bool? value, ValueChanged<bool> onChanged) => Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(question),
              const SizedBox(height: 6),
              SegmentedButton<bool>(
                emptySelectionAllowed: true,
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: true, label: Text('Yes')),
                  ButtonSegment(value: false, label: Text('No')),
                ],
                selected: value == null ? <bool>{} : {value},
                onSelectionChanged: (v) {
                  if (v.isNotEmpty) onChanged(v.first);
                },
              ),
            ],
          ),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Calibrate double-sided')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          Text(
            'Your printer can\'t print both sides by itself, so PrintNow prints the fronts, '
            'you turn the stack over, then it prints the backs. This one-time test checks '
            'which order and direction the backs need for your printer.',
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          step(
            1,
            'Print the test',
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Load at least 2 blank sheets, then print a 4-page test.'),
                const SizedBox(height: 10),
                FilledButton.tonalIcon(
                  onPressed: _starting || (job != null && !finished) ? null : _start,
                  icon: const Icon(Icons.print),
                  label: Text(job == null ? 'Print calibration test' : 'Print it again'),
                ),
              ],
            ),
            active: job == null,
            complete: job != null,
          ),
          const SizedBox(height: 10),
          step(
            2,
            'Turn the stack over',
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (job == null)
                  const Text('Waiting for step 1.')
                else if (status == JobStatus.queued || status == JobStatus.printing) ...[
                  const Text('Printing side 1…'),
                  const SizedBox(height: 8),
                  const LinearProgressIndicator(),
                ] else if (status == JobStatus.awaitingFlip) ...[
                  const Text('Take the printed sheets out without changing their order. Put them back in the '
                      'tray so the printer prints on the blank side. Write down how you did it:'),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _hint,
                    maxLength: 120,
                    decoration: const InputDecoration(hintText: 'e.g. Printed side down, top edge in first'),
                  ),
                  FilledButton.icon(
                    onPressed: state.busyIds.contains(job.id) ? null : () => JobActions.flipReady(context, job),
                    icon: const Icon(Icons.check),
                    label: const Text('Backs ready → print side 2'),
                  ),
                ] else if (status == JobStatus.backsQueued || status == JobStatus.printingBack) ...[
                  const Text('Printing side 2…'),
                  const SizedBox(height: 8),
                  const LinearProgressIndicator(),
                ] else if (status == JobStatus.failed)
                  Text('The test failed: ${job.errorMessage ?? 'unknown error'}. Fix the printer and print it again.',
                      style: TextStyle(color: tones.rose))
                else
                  const Text('Both sides printed.'),
              ],
            ),
            active: job != null && !finished,
            complete: status == JobStatus.done,
          ),
          const SizedBox(height: 10),
          step(
            3,
            'Check the result',
            status != JobStatus.done
                ? const Text('Answer two questions once the test is printed.')
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      yesNo('Does the sheet with 1 have 2 on its back (and 3 has 4)?', _orderCorrect,
                          (v) => setState(() => _orderCorrect = v)),
                      yesNo('On each sheet, do both arrows point to the same edge?', _upright,
                          (v) => setState(() => _upright = v)),
                      const SizedBox(height: 14),
                      FilledButton(
                        onPressed: _saving || _orderCorrect == null || _upright == null ? null : _save,
                        child: const Text('Save calibration'),
                      ),
                    ],
                  ),
            active: status == JobStatus.done,
          ),
        ],
      ),
    );
  }
}
