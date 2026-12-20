import 'package:material_ui/material_ui.dart';

import '../../../../session/transcript_models.dart';
import '../../../design/polyglot_theme.dart';

/// Top-of-thread pagination pill for loading older history chunks on demand.
final class TranscriptHistoryPaginationPill extends StatelessWidget {
  const TranscriptHistoryPaginationPill({
    super.key,
    required this.state,
    required this.onLoadOlder,
  });

  final SessionSnapshot state;
  final VoidCallback onLoadOlder;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final remaining =
        (state.totalEntryCount != null &&
            state.totalEntryCount! > state.entries.length)
        ? state.totalEntryCount! - state.entries.length
        : null;
    final isLoading = state.loadingMoreBefore;
    final hasError = state.loadMoreError != null;
    final label = isLoading
        ? 'Loading earlier messages…'
        : hasError
        ? 'Failed to load earlier messages · Tap to retry'
        : remaining != null
        ? 'Load earlier messages ($remaining more)'
        : 'Load earlier messages';

    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: isLoading ? null : onLoadOlder,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: colors.bgElevated.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: hasError
                ? colors.statusDanger.withValues(alpha: 0.45)
                : colors.borderSubtle.withValues(alpha: 0.7),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isLoading)
              SizedBox(
                width: 11,
                height: 11,
                child: CircularProgressIndicator(
                  strokeWidth: 1.6,
                  color: colors.textMuted,
                ),
              )
            else
              Icon(
                hasError ? Icons.refresh_rounded : Icons.history_rounded,
                size: 13,
                color: hasError ? colors.statusDanger : colors.textMuted,
              ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: hasError ? colors.statusDanger : colors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
