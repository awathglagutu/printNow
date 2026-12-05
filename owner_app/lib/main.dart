import 'package:flutter/material.dart';

import 'app_scope.dart';
import 'app_state.dart';
import 'screens/connect_screen.dart';
import 'screens/home_shell.dart';
import 'theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final state = AppState();
  state.init();
  runApp(PrintNowOwnerApp(state: state));
}

class PrintNowOwnerApp extends StatefulWidget {
  const PrintNowOwnerApp({super.key, required this.state});
  final AppState state;

  @override
  State<PrintNowOwnerApp> createState() => _PrintNowOwnerAppState();
}

class _PrintNowOwnerAppState extends State<PrintNowOwnerApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  AppPhase? _lastPhase;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateChanged);
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    super.dispose();
  }

  /// When the app locks, close any pushed screen (e.g. a PDF preview) so
  /// nothing stays visible above the lock screen.
  void _onStateChanged() {
    final phase = widget.state.phase;
    if (phase != _lastPhase && phase != AppPhase.unlocked) {
      _navigatorKey.currentState?.popUntil((route) => route.isFirst);
    }
    _lastPhase = phase;
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: widget.state,
      child: MaterialApp(
        navigatorKey: _navigatorKey,
        title: 'PrintNow Owner',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        home: const _RootGate(),
      ),
    );
  }
}

class _RootGate extends StatelessWidget {
  const _RootGate();

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final Widget child = switch (state.phase) {
      AppPhase.loading => const Scaffold(body: Center(child: CircularProgressIndicator())),
      AppPhase.setup => const ConnectScreen(key: ValueKey('setup')),
      AppPhase.locked => const ConnectScreen(key: ValueKey('locked'), lockedMode: true),
      AppPhase.unlocked => const HomeShell(),
    };
    return AnimatedSwitcher(duration: const Duration(milliseconds: 250), child: child);
  }
}
