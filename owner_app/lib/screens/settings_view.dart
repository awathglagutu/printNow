import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../app_state.dart';
import '../theme.dart';
import '../widgets/url_sheet.dart';

/// Tab 3: host connection, printing preferences, security.
class SettingsView extends StatefulWidget {
  const SettingsView({super.key});

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  bool _loadingPrinters = false;
  String? _printerError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadPrinters());
  }

  Future<void> _loadPrinters() async {
    setState(() => _loadingPrinters = true);
    final error = await AppScope.read(context).loadPrinters();
    if (!mounted) return;
    setState(() {
      _loadingPrinters = false;
      _printerError = error;
    });
  }

  Future<void> _testConnection() async {
    final state = AppScope.read(context);
    final messenger = ScaffoldMessenger.of(context);
    await state.checkHealth();
    await state.refresh();
    final text = switch (state.hostStatus) {
      HostStatus.online => 'Host online — ready to print.',
      HostStatus.dryRun => 'Host online in dry-run mode.',
      _ => 'Host unreachable: ${state.loadError ?? 'no response'}',
    };
    messenger.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _changePin() async {
    final controller = TextEditingController();
    final state = AppScope.read(context);
    final messenger = ScaffoldMessenger.of(context);
    final pin = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Update saved PIN'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Change PRINT_PIN in the server\'s .env and restart it first, then enter the new PIN here.'),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              obscureText: true,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'New PIN'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('Verify & save')),
        ],
      ),
    );
    controller.dispose();
    if (pin == null || pin.trim().isEmpty) return;
    final error = await state.updatePin(pin);
    messenger.showSnackBar(SnackBar(content: Text(error ?? 'PIN verified and saved.')));
  }

  Future<void> _signOut() async {
    final state = AppScope.read(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Forget this server?'),
        content: const Text('The saved URL and PIN will be removed from this phone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Forget')),
        ],
      ),
    );
    if (confirmed == true) await state.signOut();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final tones = Tones.of(context);
    final theme = Theme.of(context);
    final printerOptions = {'default', ...state.printers, state.preferredPrinter}.toList();
    final statusText = switch (state.hostStatus) {
      HostStatus.online => ('Online', tones.emerald),
      HostStatus.dryRun => ('Online · dry run', tones.amber),
      HostStatus.offline => ('Offline', tones.rose),
      HostStatus.unknown => ('Checking…', tones.slate),
    };

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        const _SectionTitle('Host'),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.link),
                title: const Text('Server URL'),
                subtitle: Text(state.baseUrl ?? '—', maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: const Icon(Icons.edit_outlined),
                onTap: () => showUrlEditSheet(context),
              ),
              ListTile(
                leading: Icon(Icons.circle, size: 14, color: statusText.$2),
                title: Text(statusText.$1),
                subtitle: Text(state.health?.version != null ? 'Server v${state.health!.version}' : 'Status'),
                trailing: TextButton(onPressed: _testConnection, child: const Text('Test')),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        const _SectionTitle('Printing'),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.print_outlined),
                title: const Text('Print approved jobs to'),
                subtitle: _printerError != null
                    ? Text('Could not list printers: $_printerError', maxLines: 2)
                    : null,
                trailing: _loadingPrinters
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : DropdownButton<String>(
                        value: state.preferredPrinter,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final p in printerOptions)
                            DropdownMenuItem(value: p, child: Text(p == 'default' ? 'System default' : p)),
                        ],
                        onChanged: (v) {
                          if (v != null) state.setPreferredPrinter(v);
                        },
                      ),
              ),
              ListTile(
                leading: const Icon(Icons.warning_amber_rounded),
                title: const Text('Confirm large jobs'),
                subtitle: Text('Ask before approving more than ${state.approvalThreshold} sheets'),
              ),
              Slider(
                value: state.approvalThreshold.clamp(5, 200).toDouble(),
                min: 5,
                max: 200,
                divisions: 39,
                label: '${state.approvalThreshold}',
                onChanged: (v) => state.setApprovalThreshold(v.round()),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.science_outlined),
                title: const Text('Dry-run reminders'),
                subtitle: Text(state.isDryRun
                    ? 'Server is in DRY_RUN mode — show a banner on Requests'
                    : 'Warn me if the server switches to DRY_RUN'),
                value: state.dryRunReminders,
                onChanged: state.setDryRunReminders,
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        const _SectionTitle('Security'),
        Card(
          child: Column(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.fingerprint),
                title: const Text('Biometric unlock'),
                subtitle: Text(state.biometricsAvailable
                    ? 'Fingerprint, face or device lock. Re-locks after 5 min in the background.'
                    : 'Not available on this device'),
                value: state.biometricsEnabled,
                onChanged: state.biometricsAvailable ? state.setBiometricsEnabled : null,
              ),
              ListTile(
                leading: const Icon(Icons.password),
                title: const Text('Update saved PIN'),
                onTap: _changePin,
              ),
              ListTile(
                leading: const Icon(Icons.lock_outline),
                title: const Text('Lock now'),
                onTap: state.lock,
              ),
              ListTile(
                leading: Icon(Icons.logout, color: tones.rose),
                title: Text('Forget this server', style: TextStyle(color: tones.rose)),
                onTap: _signOut,
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
        Text(
          'PrintNow Owner · the URL and PIN are kept in the phone\'s secure storage.',
          textAlign: TextAlign.center,
          style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(text.toUpperCase(),
          style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant, fontWeight: FontWeight.w800, letterSpacing: 1.1)),
    );
  }
}
