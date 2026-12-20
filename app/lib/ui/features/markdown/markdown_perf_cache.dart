/// Compatibility re-export of shared Aerospace UI primitives hosted in
/// `package:polyglot_ui_kit` (ADR 0011 Stage 1 Wave 2).
library;

export 'package:polyglot_ui_kit/polyglot_ui_kit.dart'
    show
        LruCache,
        DetailsBlockInfo,
        CachedMarkdownSegment,
        CachedHtmlSegment,
        CachedGptMarkdownSegment,
        CachedMarkdownDocument,
        MarkdownPreprocessing,
        MarkdownDocumentCache,
        CodeHighlightSpanCache,
        LocalImageProbeResult,
        LocalImageProbeCache,
        DecodedDataUriImage,
        DataUriImageCache;
