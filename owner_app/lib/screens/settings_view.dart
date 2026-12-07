import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../app_state.dart';
import '../api/print_api.dart';
import '../theme.dart';
import '../widgets/text_prompt_dialog.dart';
import '../widgets/url_sheet.dart';
import 'calibration_screen.dart';

/// Tab 3: host connection, printing preferences, security.
class SettingsView extends StatefulWidget {
  const SettingsView({super.key});

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  bool _loadingPrinters = false;
  String? _printerError;

  /// Slider position while dragging; saved once when the drag ends.
  double? _thresholdDraft;

  Future<void> _setNotifications(bool value) async {
    final ok = await AppScope.read(context).setNotificationsEnabled(value);
    if (!mounted || ok) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Notifications are blocked. Allow them for PrintNow Owner in your phone settings, then try again.'),
    ));
  }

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
    final state = AppScope.read(context);
    final messenger = ScaffoldMessenger.of(context);
    final pin = await showTextPrompt(
      context,
      title: 'Update saved PIN',
      message: 'Change PRINT_PIN in the server\'s .env and restart it first, then enter the new PIN here.',
      labelText: 'New PIN',
      obscureText: true,
      keyboardType: TextInputType.number,
      confirmLabel: 'Verify & save',
    );
    if (pin == null || pin.isEmpty) return;
    final error = await state.updatePin(pin);
    messenger.showSnackBar(SnackBar(content: Text(error ?? 'PIN verified and saved.')));
  }

  Future<void> _choosePrinter() async {
    final state = AppScope.read(context);
    final options = {'default', ...state.printers, state.preferredPrinter}.toList();
    final chosen = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Print approved jobs to'),
        children: [
          for (final printer in options)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(printer == 'default' ? 'System default printer' : printer),
              trailing: printer == state.preferredPrinter ? const Icon(Icons.check) : null,
              selected: printer == state.preferredPrinter,
              onTap: () => Navigator.pop(context, printer),
            ),
          if (_printerError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
              child: Text('Could not list printers: $_printerError', style: Theme.of(context).textTheme.bodySmall),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(right: 16, top: 8),
              child: TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
            ),
          ),
        ],
      ),
    );
    if (chosen != null) await state.setPreferredPrinter(chosen);
  }

  Future<void> _saveDuplex(Map<String, dynamic> values) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await AppScope.read(context).updateDuplexSettings(values);
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _editReloadHint() async {
    final hint = await showTextPrompt(
      context,
      title: 'How you reload the stack',
      message: 'Shown on every flip prompt, so you reload it the same way each time.',
      initialValue: AppScope.read(context).duplexSettings.reloadHint,
      hintText: 'e.g. Printed side down, top edge in first',
      maxLength: 120,
    );
    if (hint != null) await _saveDuplex({'reload_hint': hint});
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
    final threshold = _thresholdDraft?.round() ?? state.approvalThreshold;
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
                subtitle: Text(
                  _printerError != null && state.printers.isEmpty
                      ? 'Could not list printers: $_printerError'
                      : (state.preferredPrinter == 'default' ? 'System default printer' : state.preferredPrinter),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: _loadingPrinters
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.chevron_right),
                onTap: _loadingPrinters ? null : _choosePrinter,
              ),
              ListTile(
                leading: const Icon(Icons.warning_amber_rounded),
                title: const Text('Confirm large jobs'),
                subtitle: Text('Ask before approving more than $threshold sheets'),
              ),
              Slider(
                value: threshold.clamp(5, 200).toDouble(),
                min: 5,
                max: 200,
                divisions: 39,
                label: '$threshold',
                onChanged: (v) => setState(() => _thresholdDraft = v),
                onChangeEnd: (v) async {
                  await state.setApprovalThreshold(v.round());
                  if (mounted) setState(() => _thresholdDraft = null);
                },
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
        const _SectionTitle('Notifications'),
        Card(
          child: SwitchListTile(
            secondary: const Icon(Icons.notifications_active_outlined),
            title: const Text('New request notifications'),
            subtitle: Text(state.notificationsEnabled
                ? 'You get a phone notification when a customer sends files, even with the app in the background. '
                    'A silent "watching" notice stays while the app is running.'
                : 'Get a phone notification when a customer sends files.'),
            value: state.notificationsEnabled,
            onChanged: _setNotifications,
          ),
        ),
        const SizedBox(height: 20),
        const _SectionTitle('Double-sided'),
        Card(
          child: Column(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.flip),
                title: const Text('Offer double-sided to customers'),
                subtitle: Text(state.duplexSettings.enabled
                    ? 'Customers can choose single- or double-sided.'
                    : 'Off: customers see the option greyed out and files print on one side. '
                        'Requests already sent are not affected.'),
                value: state.duplexSettings.enabled,
                onChanged: (v) => _saveDuplex({'duplex_enabled': v}),
              ),
              ListTile(
                leading: const Icon(Icons.straighten),
                title: const Text('Calibrate printer'),
                subtitle: Text(state.duplexSettings.isCalibrated
                    ? 'Calibrated ${MaterialLocalizations.of(context).formatShortDate(state.duplexSettings.calibratedAt!)}'
                    : 'Not calibrated yet — do this once before the first double-sided job'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => const CalibrationScreen())),
              ),
              ListTile(
                leading: const Icon(Icons.move_down),
                title: const Text('Reload instructions'),
                subtitle: Text(state.duplexSettings.reloadHint.isEmpty
                    ? 'Shown on every flip prompt'
                    : state.duplexSettings.reloadHint),
                trailing: const Icon(Icons.edit_outlined),
                onTap: _editReloadHint,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.swap_vert),
                title: const Text('Reverse the order of backs'),
                subtitle: const Text('Set by calibration; change only if backs land on the wrong sheets'),
                value: state.duplexSettings.reverseBacks,
                onChanged: (v) => _saveDuplex({'reverse_backs': v}),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.screen_rotation_alt),
                title: const Text('Turn backs upside down'),
                subtitle: const Text('Set by calibration; change only if backs print upside down'),
                value: state.duplexSettings.rotateBacks,
                onChanged: (v) => _saveDuplex({'rotate_backs': v}),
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
