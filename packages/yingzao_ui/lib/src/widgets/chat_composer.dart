import 'package:material_ui/material_ui.dart';

/// Pure presentation composer bar; submit/cancel triggers and optional key
/// event handling are injected by the host thin shell.
class ChatComposer extends StatelessWidget {
  const ChatComposer({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.enabled,
    required this.canCancel,
    required this.onSend,
    required this.onCancel,
    this.hintText = 'Type a message...',
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool enabled;
  final bool canCancel;
  final VoidCallback onSend;
  final VoidCallback onCancel;
  final String hintText;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.35)),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              enabled: enabled,
              minLines: 1,
              maxLines: 6,
              decoration: InputDecoration(
                hintText: hintText,
                filled: true,
                fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          if (canCancel)
            FilledButton.tonal(
              onPressed: onCancel,
              child: const Text('Stop'),
            )
          else
            FilledButton(
              onPressed: enabled ? onSend : null,
              child: const Text('Send'),
            ),
        ],
      ),
    );
  }
}
