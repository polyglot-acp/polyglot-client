import 'plugins/code_diff_preview_plugin.dart';
import 'plugins/image_media_preview_plugin.dart';
import 'plugins/markdown_preview_plugin.dart';
import 'preview_plugin.dart';

/// Default built-in presets registered in Polyglot's Preview Plugin Hub.
///
/// Additional MIME/format plugins (e.g. `extended_image` editor preset, PDF,
/// JSON tree, CSV table) can be registered at startup or runtime via
/// `DefaultPreviewPlugins.instance.register(...)`.
abstract final class DefaultPreviewPlugins {
  static final PreviewPluginRegistry instance = PreviewPluginRegistry(
    const <FilePreviewPlugin>[
      MarkdownPreviewPlugin(),
      ImageMediaPreviewPlugin(),
      CodeDiffPreviewPlugin(),
    ],
  );
}
