import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_scope.dart';

/// URL text field with a one-tap clipboard paste button.
class UrlField extends StatelessWidget {
  const UrlField({super.key, required this.controller, this.onSubmitted, this.autofocus = false});
  final TextEditingController controller;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text != null && text.isNotEmpty) {
      controller.text = text;
      controller.selection = TextSelection.collapsed(offset: text.length);
    }
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      autofocus: autofocus,
      keyboardType: TextInputType.url,
      autocorrect: false,
      textInputAction: TextInputAction.next,
      onSubmitted: onSubmitted,
      decoration: InputDecoration(
        labelText: 'Server URL',
        hintText: 'https://name.trycloudflare.com',
        prefixIcon: const Icon(Icons.link),
        suffixIcon: IconButton(tooltip: 'Paste', icon: const Icon(Icons.content_paste), onPressed: _paste),
      ),
    );
  }
}

/// Bottom sheet to swap the tunnel URL quickly (keeps the saved PIN).
Future<void> showUrlEditSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const _UrlEditSheet(),
  );
}

class _UrlEditSheet extends StatefulWidget {
  const _UrlEditSheet();

  @override
  State<_UrlEditSheet> createState() => _UrlEditSheetState();
}

class _UrlEditSheetState extends State<_UrlEditSheet> {
  late final TextEditingController _controller;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: AppScope.read(context).baseUrl ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await AppScope.read(context).updateBaseUrl(_controller.text);
    if (!mounted) return;
    if (error == null) {
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop();
      messenger.showSnackBar(const SnackBar(content: Text('Connected to the new URL.')));
    } else {
      setState(() {
        _saving = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Change server URL', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(
            'Quick tunnels get a new address each time cloudflared restarts. Paste the new link here.',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          UrlField(controller: _controller, autofocus: true, onSubmitted: (_) => _save()),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Save & reconnect'),
          ),
        ],
      ),
    );
  }
}
