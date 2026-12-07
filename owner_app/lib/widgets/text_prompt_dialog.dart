import 'package:flutter/material.dart';

/// Shows a dialog with one text field. Returns the text, or null on cancel.
///
/// The dialog owns its TextEditingController and disposes it only when the
/// dialog itself is gone. Disposing it right after showDialog() returns (while
/// the closing animation still draws the field) made Flutter show a red error.
Future<String?> showTextPrompt(
  BuildContext context, {
  required String title,
  String? message,
  String initialValue = '',
  String? labelText,
  String? hintText,
  int? maxLength,
  bool obscureText = false,
  TextInputType? keyboardType,
  String confirmLabel = 'Save',
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _TextPromptDialog(
      title: title,
      message: message,
      initialValue: initialValue,
      labelText: labelText,
      hintText: hintText,
      maxLength: maxLength,
      obscureText: obscureText,
      keyboardType: keyboardType,
      confirmLabel: confirmLabel,
    ),
  );
}

class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    required this.title,
    required this.initialValue,
    required this.obscureText,
    required this.confirmLabel,
    this.message,
    this.labelText,
    this.hintText,
    this.maxLength,
    this.keyboardType,
  });

  final String title;
  final String? message;
  final String initialValue;
  final String? labelText;
  final String? hintText;
  final int? maxLength;
  final bool obscureText;
  final TextInputType? keyboardType;
  final String confirmLabel;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _controller = TextEditingController(text: widget.initialValue);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _controller.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.message != null) ...[Text(widget.message!), const SizedBox(height: 12)],
          TextField(
            controller: _controller,
            autofocus: true,
            obscureText: widget.obscureText,
            keyboardType: widget.keyboardType,
            maxLength: widget.maxLength,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(labelText: widget.labelText, hintText: widget.hintText),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _submit, child: Text(widget.confirmLabel)),
      ],
    );
  }
}
