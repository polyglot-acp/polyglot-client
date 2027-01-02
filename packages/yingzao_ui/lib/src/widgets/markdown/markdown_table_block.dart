import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/yingzao_theme.dart';
import '../uniform_selection_text.dart';

/// Parsed table cell content represented as pre-built inline [TextSpan]s.
final class MarkdownTableData {
  const MarkdownTableData({
    required this.headers,
    required this.rows,
    required this.alignments,
    required this.columnWeights,
  });

  final List<InlineSpan> headers;
  final List<List<InlineSpan>> rows;
  final List<TextAlign> alignments;
  final List<double> columnWeights;
}

/// Border-diet modern magazine table (`T08`):
/// - Zero 2005 vertical gridlines; subtle hairline horizontal rules & tinted header.
/// - Smart heuristic column weights (`FlexColumnWidth`) filling the reading
///   column with automatic wrapping so normal tables never truncate on the right.
/// - Falls back to smooth horizontal scroll ONLY when column count or minimum
///   readable cell width genuinely overflows the available width.
class MarkdownTableBlock extends StatelessWidget {
  const MarkdownTableBlock({
    super.key,
    required this.data,
  });

  final MarkdownTableData data;

  static const double _kMinReadableColWidth = 112.0;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final colCount = data.headers.length;
    if (colCount == 0) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        final availWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 680.0;
        final needsScroll =
            colCount >= 6 || (colCount * _kMinReadableColWidth) > availWidth;

        final tableWidget = _buildTable(palette, colCount, needsScroll);

        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Container(
              decoration: BoxDecoration(
                color: palette.deck.withValues(alpha: 0.45),
                border: Border.all(color: palette.hairline),
                borderRadius: BorderRadius.circular(8),
              ),
              child: needsScroll
                  ? Scrollbar(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minWidth: math.max(
                              availWidth,
                              colCount * 140.0,
                            ),
                          ),
                          child: tableWidget,
                        ),
                      ),
                    )
                  : tableWidget,
            ),
          ),
        );
      },
    );
  }

  Widget _buildTable(YingzaoPalette palette, int colCount, bool needsScroll) {
    final columnWidths = <int, TableColumnWidth>{};
    for (var i = 0; i < colCount; i++) {
      if (needsScroll) {
        columnWidths[i] = const IntrinsicColumnWidth();
      } else {
        final weight =
            i < data.columnWeights.length ? data.columnWeights[i] : 1.0;
        columnWidths[i] = FlexColumnWidth(weight);
      }
    }

    return Table(
      columnWidths: columnWidths,
      defaultVerticalAlignment: TableCellVerticalAlignment.top,
      border: TableBorder(
        horizontalInside: BorderSide(color: palette.hairline, width: 0.8),
      ),
      children: <TableRow>[
        TableRow(
          decoration: BoxDecoration(color: palette.tableHeaderBg),
          children: List<Widget>.generate(colCount, (i) {
            final align =
                i < data.alignments.length ? data.alignments[i] : TextAlign.left;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: UniformSelectionRichText(
                TextSpan(
                  style: palette.proseStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                    height: 1.45,
                  ),
                  children: <InlineSpan>[data.headers[i]],
                ),
                textAlign: align,
                strutStyle: const StrutStyle(height: 1.45),
              ),
            );
          }),
        ),
        for (final row in data.rows)
          TableRow(
            children: List<Widget>.generate(colCount, (i) {
              final align = i < data.alignments.length
                  ? data.alignments[i]
                  : TextAlign.left;
              final span =
                  i < row.length ? row[i] : const TextSpan(text: '');
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                child: UniformSelectionRichText(
                  TextSpan(
                    style: palette.proseStyle(
                      fontSize: 13.5,
                      color: palette.textPrimary,
                      height: 1.5,
                    ),
                    children: <InlineSpan>[span],
                  ),
                  textAlign: align,
                  strutStyle: const StrutStyle(height: 1.5),
                ),
              );
            }),
          ),
      ],
    );
  }
}
