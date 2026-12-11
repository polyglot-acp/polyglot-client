import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../infra/file_preview_loader.dart';

/// Preferred presentation surface for a preview plugin.
enum PreviewSurface { sidePane, lightboxModal, both }

/// Request describing what to open inside Polyglot's Preview Plugin Hub.
@immutable
final class FilePreviewRequest {
  const FilePreviewRequest({
    required this.path,
    this.workspacePath,
    this.startLine,
    this.endLine,
    this.preferredPluginId,
    this.initialDiffMode = false,
    this.inlineText,
    this.diffOldText,
    this.inlineBytes,
    this.mimeType,
    this.isPendingReview = false,
    this.addedLines = 0,
    this.removedLines = 0,
    this.displayNameOverride,
    this.remoteNodeId,
    this.remoteNodeName,
  });

  final String path;
  final String? workspacePath;
  final int? startLine;
  final int? endLine;
  final String? preferredPluginId;
  final bool initialDiffMode;
  final String? inlineText;
  final String? diffOldText;
  final Uint8List? inlineBytes;
  final String? mimeType;
  final bool isPendingReview;
  final int addedLines;
  final int removedLines;
  final String? displayNameOverride;
  final String? remoteNodeId;
  final String? remoteNodeName;

  bool get isRemoteNode =>
      remoteNodeId != null && remoteNodeId!.trim().isNotEmpty;

  String? get lineRangeLabel {
    final s = startLine;
    if (s == null || s <= 0) return null;
    final e = endLine;
    if (e != null && e > s) return 'L$s–$e';
    return 'L$s';
  }
}

/// Callbacks and context supplied to every registered [FilePreviewPlugin].
final class PreviewPluginContext {
  const PreviewPluginContext({
    required this.request,
    required this.payload,
    required this.onOpenFileLink,
    required this.onOpenImageLightbox,
    required this.onDirtyChanged,
    required this.onSaved,
    this.showDiffMode = false,
    this.externalNotice,
    this.hasExternalConflict = false,
    this.externallyDeleted = false,
    this.onReloadFromDisk,
    this.onKeepLocalEdits,
    this.remoteFileLoader,
    this.onRemoteSave,
  });

  final FilePreviewRequest request;
  final FilePreviewPayload payload;
  final ValueChanged<String> onOpenFileLink;
  final void Function(String pathOrUrl, {Uint8List? bytes, String? displayName})
  onOpenImageLightbox;
  final ValueChanged<bool> onDirtyChanged;
  final ValueChanged<String> onSaved;
  final bool showDiffMode;
  final String? externalNotice;
  final bool hasExternalConflict;
  final bool externallyDeleted;
  final VoidCallback? onReloadFromDisk;
  final VoidCallback? onKeepLocalEdits;
  final RemoteAssetPreviewLoader? remoteFileLoader;
  final Future<void> Function(String text)? onRemoteSave;
}

/// Extension contract for plugging file-type previewers / editors into
/// Polyglot's Preview Plugin Hub.
abstract class FilePreviewPlugin {
  const FilePreviewPlugin();

  /// Unique stable plugin ID (e.g. `code-editor`, `markdown`, `image-media`).
  String get id;

  /// Short label shown in the Preview header plugin switcher & Settings.
  String get displayName;

  /// Icon representing this plugin in switchers and badges.
  IconData get icon;

  /// Default surface when opened from links or attachments.
  PreviewSurface get defaultSurface => PreviewSurface.sidePane;

  /// Whether this plugin supports editing and saving file contents.
  bool get supportsEdit => false;

  /// Whether this plugin supports inline/side-by-side diffing.
  bool get supportsDiff => false;

  /// Returns `0` if unsupported, or `1..100` priority for matching [file].
  int matchPriority(FilePreviewDescriptor file);

  /// Builds the plugin's interactive view for [pluginContext].
  Widget buildView(BuildContext context, PreviewPluginContext pluginContext);
}

/// Central hub mapping MIME types and extensions to prioritized
/// [FilePreviewPlugin] presets.
final class PreviewPluginRegistry {
  PreviewPluginRegistry([Iterable<FilePreviewPlugin> initial = const []]) {
    for (final plugin in initial) {
      register(plugin);
    }
  }

  final List<FilePreviewPlugin> _plugins = <FilePreviewPlugin>[];

  List<FilePreviewPlugin> get plugins =>
      List<FilePreviewPlugin>.unmodifiable(_plugins);

  void register(FilePreviewPlugin plugin) {
    _plugins.removeWhere((p) => p.id == plugin.id);
    _plugins.add(plugin);
  }

  void unregister(String pluginId) {
    _plugins.removeWhere((p) => p.id == pluginId);
  }

  FilePreviewPlugin? byId(String id) {
    for (final p in _plugins) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Returns all plugins capable of previewing [file], ordered highest priority
  /// first. When [preferredPluginId] matches a capable plugin, it is promoted
  /// to index 0 so user preferences seamlessly take precedence.
  List<FilePreviewPlugin> resolvePlugins(
    FilePreviewDescriptor file, {
    String? preferredPluginId,
  }) {
    final scored = <({FilePreviewPlugin plugin, int score})>[];
    for (final plugin in _plugins) {
      final score = plugin.matchPriority(file);
      if (score > 0) {
        scored.add((plugin: plugin, score: score));
      }
    }
    scored.sort((a, b) {
      if (preferredPluginId != null) {
        final aPref = a.plugin.id == preferredPluginId;
        final bPref = b.plugin.id == preferredPluginId;
        if (aPref && !bPref) return -1;
        if (bPref && !aPref) return 1;
      }
      return b.score.compareTo(a.score);
    });
    return [for (final item in scored) item.plugin];
  }

  FilePreviewPlugin? primaryPlugin(
    FilePreviewDescriptor file, {
    String? preferredPluginId,
  }) {
    final matches = resolvePlugins(file, preferredPluginId: preferredPluginId);
    return matches.isEmpty ? null : matches.first;
  }
}
