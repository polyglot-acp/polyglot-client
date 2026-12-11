import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../../infra/desktop_window.dart';
import '../../../../infra/file_preview_loader.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../transcript/markdown_view.dart';
import '../preview_plugin.dart';
import 'image_media_preview_plugin.dart';

/// Rich Markdown preview plugin sharing Polyglot's unified
/// [PolyglotMarkdownView] engine (GFM, LaTeX, 28 Mermaid diagram types, HTML,
/// syntax-highlighted code fences, and clickable workspace links).
///
/// Because `.md` files also match [CodeDiffPreviewPlugin] (priority 50), the
/// Preview Plugin Hub automatically offers `Markdown | Code & Diff` switching.
final class MarkdownPreviewPlugin extends FilePreviewPlugin {
  const MarkdownPreviewPlugin();

  static const String pluginId = 'markdown';

  @override
  String get id => pluginId;

  @override
  String get displayName => 'Rendered';

  @override
  IconData get icon => PolyglotIcons.plan;

  @override
  int matchPriority(FilePreviewDescriptor file) {
    if (file.isBinary) return 0;
    return file.isMarkdown ? 100 : 0;
  }

  @override
  Widget buildView(BuildContext context, PreviewPluginContext pluginContext) {
    final colors = context.colors;
    final text = pluginContext.payload.text ?? '';
    final workspacePath = pluginContext.request.workspacePath;
    final isRemote = pluginContext.request.isRemoteNode;
    final rawDocPath = pluginContext.payload.descriptor.path.isNotEmpty
        ? pluginContext.payload.descriptor.path
        : pluginContext.request.path;
    final resolvedDocPath = isRemote
        ? rawDocPath
        : DesktopWindow.resolveLocalPath(
            pluginContext.request.path,
            workspacePath: workspacePath,
          );
    final docDir = isRemote
        ? _remoteDirname(resolvedDocPath)
        : p.dirname(resolvedDocPath);

    if (text.trim().isEmpty) {
      return Center(
        child: Text(
          'Empty Markdown document.',
          style: PolyglotTypography.uiLabel(colors.textMuted, size: 12),
        ),
      );
    }

    final displayMarkdown = isRemote
        ? text
        : _resolveWorkspaceImageFallbacks(
            text,
            docDir: docDir,
            workspacePath: workspacePath,
          );

    return ColoredBox(
      color: colors.bgCanvas,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
        child: PolyglotMarkdownView(
          data: displayMarkdown,
          workspacePath: docDir,
          remoteFileLoader: pluginContext.remoteFileLoader,
          onOpenFileLink: (target) {
            final resolvedPath = isRemote
                ? _remoteJoin(docDir, target.path)
                : _resolveDocThenWorkspace(
                    target.path,
                    docDir: docDir,
                    workspacePath: workspacePath,
                    allowDirectory: true,
                  );
            final lineFrag = target.startLine != null
                ? '#L${target.startLine}'
                    '${target.endLine != null && target.endLine != target.startLine ? '-L${target.endLine}' : ''}'
                : '';
            pluginContext.onOpenFileLink('$resolvedPath$lineFrag');
          },
          onOpenImage: (urlOrPath) {
            final trimmed = urlOrPath.trim();
            final lower = trimmed.toLowerCase();
            if (lower.startsWith('http://') ||
                lower.startsWith('https://') ||
                lower.startsWith('data:')) {
              pluginContext.onOpenImageLightbox(
                trimmed,
                displayName: lower.startsWith('data:')
                    ? PolyglotImageCodec.displayNameForDataUri(trimmed)
                    : null,
              );
              return;
            }
            if (isRemote) {
              pluginContext.onOpenImageLightbox(_remoteJoin(docDir, trimmed));
              return;
            }
            final docCandidate = DesktopWindow.resolveLocalPath(
              trimmed,
              workspacePath: docDir,
            );
            final resolvedImage = _resolveDocThenWorkspace(
              docCandidate,
              docDir: docDir,
              workspacePath: workspacePath,
            );
            pluginContext.onOpenImageLightbox(resolvedImage);
          },
        ),
      ),
    );
  }

  static String _remoteDirname(String raw) {
    final ctx = DesktopWindow.pathContextFor(raw);
    return ctx.dirname(raw);
  }

  static String _remoteJoin(String baseDir, String target) {
    final trimmed = target.trim();
    if (trimmed.isEmpty) return baseDir;
    final ctx = DesktopWindow.pathContextFor(trimmed, workspacePath: baseDir);
    if (ctx.isAbsolute(trimmed)) return ctx.normalize(trimmed);
    return ctx.normalize(ctx.join(baseDir, trimmed));
  }

  static bool _existsOnDisk(String path, {bool allowDirectory = false}) =>
      File(path).existsSync() ||
      (allowDirectory && Directory(path).existsSync());

  /// Given [docResolvedPath] (already resolved against [docDir]), falls back to
  /// resolving the relative path against [workspacePath] when the target does
  /// not exist relative to [docDir] but does exist under [workspacePath].
  static String _resolveDocThenWorkspace(
    String docResolvedPath, {
    required String docDir,
    required String? workspacePath,
    bool allowDirectory = false,
  }) {
    if (_existsOnDisk(docResolvedPath, allowDirectory: allowDirectory)) {
      return docResolvedPath;
    }
    if (workspacePath == null ||
        workspacePath.isEmpty ||
        p.equals(docDir, workspacePath)) {
      return docResolvedPath;
    }
    final relFromDoc = p.relative(docResolvedPath, from: docDir);
    if (relFromDoc.startsWith('..') || p.isAbsolute(relFromDoc)) {
      return docResolvedPath;
    }
    final wsCandidate = DesktopWindow.resolveLocalPath(
      relFromDoc,
      workspacePath: workspacePath,
    );
    if (_existsOnDisk(wsCandidate, allowDirectory: allowDirectory)) {
      return wsCandidate;
    }
    return docResolvedPath;
  }

  /// Rewrites relative Markdown inline image URLs outside fenced code blocks
  /// to their [workspacePath] location ONLY when they are absent under [docDir]
  /// and present under [workspacePath], so [PolyglotMarkdownView] renders both
  /// doc-relative (primary) and workspace-relative (fallback) inline images.
  static String _resolveWorkspaceImageFallbacks(
    String markdown, {
    required String docDir,
    required String? workspacePath,
  }) {
    if (workspacePath == null ||
        workspacePath.isEmpty ||
        p.equals(docDir, workspacePath) ||
        !markdown.contains('![')) {
      return markdown;
    }
    final imagePattern = RegExp(
      r'!\[([^\]]*)\]\(([^)\s]+)((?:\s+"[^"]*")?)\)',
    );
    final lines = markdown.split('\n');
    final out = StringBuffer();
    var inFence = false;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trimLeft();
      if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
        inFence = !inFence;
      }
      final rewritten = inFence
          ? line
          : line.replaceAllMapped(imagePattern, (match) {
              final alt = match.group(1)!;
              final rawTarget = match.group(2)!;
              final titleSuffix = match.group(3)!;
              final lower = rawTarget.toLowerCase();
              if (lower.startsWith('http://') ||
                  lower.startsWith('https://') ||
                  lower.startsWith('file://') ||
                  lower.startsWith('data:') ||
                  p.isAbsolute(rawTarget)) {
                return match.group(0)!;
              }
              final docCandidate = DesktopWindow.resolveLocalPath(
                rawTarget,
                workspacePath: docDir,
              );
              if (File(docCandidate).existsSync()) {
                return match.group(0)!;
              }
              final wsCandidate = DesktopWindow.resolveLocalPath(
                rawTarget,
                workspacePath: workspacePath,
              );
              if (File(wsCandidate).existsSync()) {
                final safeTarget = wsCandidate
                    .replaceAll('\\', '/')
                    .replaceAll(' ', '%20');
                return '![$alt]($safeTarget$titleSuffix)';
              }
              return match.group(0)!;
            });
      out.write(rewritten);
      if (i < lines.length - 1) out.write('\n');
    }
    return out.toString();
  }
}
