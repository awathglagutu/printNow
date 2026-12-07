import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_scope.dart';
import '../models/print_job.dart';
import '../widgets/flip_banner.dart';
import '../widgets/host_status_pill.dart';
import 'history_view.dart';
import 'requests_view.dart';
import 'settings_view.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  StreamSubscription<int>? _newRequests;
  StreamSubscription<PrintJob>? _flips;
  bool _flipSheetOpen = false;

  static const _titles = ['Requests', 'Queue & History', 'Host & Settings'];

  @override
  void initState() {
    super.initState();
    final state = AppScope.read(context);
    _newRequests = state.newRequests.listen((count) {
      if (!mounted) return;
      HapticFeedback.heavyImpact();
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(count == 1 ? 'New print request waiting' : '$count new print requests waiting'),
          action: _index == 0 ? null : SnackBarAction(label: 'View', onPressed: () => setState(() => _index = 0)),
        ));
    });
    _flips = state.flipNeeded.listen(_onFlipNeeded);
    WidgetsBinding.instance.addPostFrameCallback((_) => _offerBiometrics());
  }

  Future<void> _onFlipNeeded(PrintJob job) async {
    // The calibration screen shows its own flip step.
    if (!mounted || _flipSheetOpen || job.customerName == 'Calibration test') return;
    HapticFeedback.heavyImpact();
    _flipSheetOpen = true;
    await showFlipSheet(context, job);
    _flipSheetOpen = false;
  }

  /// After the first PIN unlock, offer fingerprint / face unlock once.
  Future<void> _offerBiometrics() async {
    final state = AppScope.read(context);
    if (!state.biometricsAvailable || state.biometricsEnabled || state.biometricPrompted) return;
    await state.markBiometricPrompted();
    if (!mounted) return;
    final enable = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.fingerprint, size: 36),
        title: const Text('Unlock faster next time?'),
        content: const Text('Use fingerprint, face or your device lock instead of typing the PIN.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Enable')),
        ],
      ),
    );
    if (enable == true) await state.setBiometricsEnabled(true);
  }

  @override
  void dispose() {
    _newRequests?.cancel();
    _flips?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final pending = state.pendingJobs.length;
    final checking = state.finalCheckCount;
    return Scaffold(
      appBar: AppBar(
        title: Text(_titles[_index]),
        actions: const [HostStatusPill()],
      ),
      body: Column(
        children: [
          const FlipBanner(),
          Expanded(
            child: IndexedStack(
              index: _index,
              children: const [RequestsView(), HistoryView(), SettingsView()],
            ),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: [
          NavigationDestination(
            icon: Badge(isLabelVisible: pending > 0, label: Text('$pending'), child: const Icon(Icons.inbox_outlined)),
            selectedIcon: Badge(isLabelVisible: pending > 0, label: Text('$pending'), child: const Icon(Icons.inbox)),
            label: 'Requests',
          ),
          NavigationDestination(
            icon: Badge(isLabelVisible: checking > 0, label: Text('$checking'), child: const Icon(Icons.print_outlined)),
            selectedIcon: Badge(isLabelVisible: checking > 0, label: Text('$checking'), child: const Icon(Icons.print)),
            label: 'Queue',
          ),
          const NavigationDestination(icon: Icon(Icons.tune_outlined), selectedIcon: Icon(Icons.tune), label: 'Settings'),
        ],
      ),
    );
  }
}
