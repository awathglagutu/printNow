import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../app_state.dart';
import '../theme.dart';
import 'url_sheet.dart';

/// Green = online, amber = dry run, red = offline (tap to change URL).
class HostStatusPill extends StatelessWidget {
  const HostStatusPill({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final tones = Tones.of(context);
    final (Color color, String label) = switch (state.hostStatus) {
      HostStatus.online => (tones.emerald, 'Online'),
      HostStatus.dryRun => (tones.amber, 'Dry run'),
      HostStatus.offline => (tones.rose, 'Offline'),
      HostStatus.unknown => (tones.slate, 'Checking'),
    };
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: Material(
        color: tones.soft(color),
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () => _onTap(context, state),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _Dot(color: color, pulse: state.hostStatus == HostStatus.offline),
                const SizedBox(width: 7),
                Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 13)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _onTap(BuildContext context, AppState state) {
    if (state.hostStatus == HostStatus.offline) {
      showUrlEditSheet(context);
      return;
    }
    final text = state.hostStatus == HostStatus.dryRun
        ? 'Dry run is on: approved jobs are simulated, nothing prints. Set DRY_RUN=false in the server\'s .env.'
        : 'Connected to ${state.baseUrl}';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(text),
        action: SnackBarAction(label: 'Change URL', onPressed: () => showUrlEditSheet(context)),
      ));
  }
}

class _Dot extends StatefulWidget {
  const _Dot({required this.color, required this.pulse});
  final Color color;
  final bool pulse;

  @override
  State<_Dot> createState() => _DotState();
}

class _DotState extends State<_Dot> with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  @override
  void initState() {
    super.initState();
    if (widget.pulse) _controller.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _Dot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pulse && !_controller.isAnimating) {
      _controller.repeat(reverse: true);
    } else if (!widget.pulse && _controller.isAnimating) {
      _controller.stop();
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: widget.pulse ? Tween<double>(begin: 0.35, end: 1).animate(_controller) : const AlwaysStoppedAnimation<double>(1.0),
      child: Container(width: 9, height: 9, decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle)),
    );
  }
}
