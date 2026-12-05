import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../widgets/url_sheet.dart';

/// First-run setup (URL + PIN) and the lock screen (PIN or biometrics).
class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key, this.lockedMode = false});
  final bool lockedMode;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final _urlController = TextEditingController();
  final _pinController = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  bool _editUrl = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final state = AppScope.read(context);
    _urlController.text = state.baseUrl ?? '';
    _error = state.lockMessage;
    _editUrl = !widget.lockedMode || state.baseUrl == null;
    if (widget.lockedMode && state.biometricsEnabled && state.biometricsAvailable && state.lockMessage == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _biometric());
    }
  }

  @override
  void dispose() {
    _urlController.dispose();
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await AppScope.read(context).connect(_urlController.text, _pinController.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  Future<void> _biometric() async {
    setState(() => _busy = true);
    final ok = await AppScope.read(context).unlockWithBiometrics();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (!ok) _error = 'Biometric unlock was cancelled. Use your PIN instead.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final canBiometric = widget.lockedMode && state.biometricsEnabled && state.biometricsAvailable;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(20)),
                      child: Icon(widget.lockedMode ? Icons.lock_outline : Icons.print, color: scheme.onPrimary, size: 30),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    widget.lockedMode ? 'Welcome back' : 'Connect your print station',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.5),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    widget.lockedMode
                        ? 'Unlock to review print requests.'
                        : 'Paste your tunnel link and enter the PRINT_PIN from the server\'s .env.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 28),
                  if (_editUrl)
                    UrlField(controller: _urlController)
                  else
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.link),
                        title: Text(state.baseUrl ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: TextButton(onPressed: () => setState(() => _editUrl = true), child: const Text('Change')),
                      ),
                    ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _pinController,
                    obscureText: _obscure,
                    keyboardType: TextInputType.number,
                    autofillHints: const [AutofillHints.password],
                    onSubmitted: (_) {
                      if (!_busy) _connect();
                    },
                    decoration: InputDecoration(
                      labelText: 'Print PIN',
                      prefixIcon: const Icon(Icons.pin_outlined),
                      suffixIcon: IconButton(
                        tooltip: _obscure ? 'Show PIN' : 'Hide PIN',
                        icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
                        onPressed: () => setState(() => _obscure = !_obscure),
                      ),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: scheme.error)),
                  ],
                  const SizedBox(height: 20),
                  FilledButton(
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: _busy ? null : _connect,
                    child: _busy
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : Text(widget.lockedMode ? 'Unlock' : 'Connect & Unlock'),
                  ),
                  if (canBiometric) ...[
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                      onPressed: _busy ? null : _biometric,
                      icon: const Icon(Icons.fingerprint),
                      label: const Text('Unlock with biometrics'),
                    ),
                  ],
                  if (widget.lockedMode) ...[
                    const SizedBox(height: 20),
                    TextButton(
                      onPressed: _busy ? null : () => state.signOut(),
                      child: const Text('Forget this server'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
