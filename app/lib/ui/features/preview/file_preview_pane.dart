import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../infra/desktop_window.dart';
import '../../../infra/file_preview_loader.dart';
import '../../../services/app_settings.dart';
import '../../design/file_icon_theme.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import 'default_preview_plugins.dart';
import 'plugins/code_diff_preview_plugin.dart';
import 'preview_plugin.dart';

/// Host container for Polyglot's **Preview Plugin Hub** inside the Right
/// Context Panel (`ContextPanelTab.preview`).
///
/// Loads any [FilePreviewRequest], resolves all matching [FilePreviewPlugin]s
/// from [PreviewPluginRegistry], renders a stable canonical multi-plugin
/// switcher whenever >1 preset matches (e.g. `Rendered | Code & Diff`,
/// `Visual | Code & Diff`), watches disk-backed files for external agent
/// edits/deletions, and wires `Copy`, configured External Editor launch
/// (`VS Code`/`Cursor`/`Zed`), and `Reveal`.
final class FilePreviewPane extends StatefulWidget {
  const FilePreviewPane({
    super.key,
    required this.request,
    required this.onOpenFileLink,
    required this.onOpenImageLightbox,
    this.settings,
    this.registry,
    this.remoteFileReader,
    this.remoteFileWriter,
    this.externalRefreshToken = 0,
  });

  final FilePreviewRequest? request;
  final ValueChanged<FileLinkTarget> onOpenFileLink;
  final void Function(String pathOrUrl, {Uint8List? bytes, String? displayName})
  onOpenImageLightbox;
  final AppSettings? settings;
  final PreviewPluginRegistry? registry;
  final RemoteFilePreviewReader? remoteFileReader;
  final RemoteFilePreviewWriter? remoteFileWriter;

  /// Monotonically increasing token bumped by the host whenever an agent edits
  /// or deletes workspace files, prompting an incremental background disk check.
  final int externalRefreshToken;

  @override
  State<FilePreviewPane> createState() => _FilePreviewPaneState();
}

final class _FilePreviewPaneState extends State<FilePreviewPane> {
  FilePreviewPayload? _payload;
  String? _loadedPath;
  bool _loading = false;
  String? _selectedPluginId;
  bool _dirty = false;
  bool _copied = false;
  bool _restoring = false;
  int _loadEpoch = 0;

  // Live filesystem & external agent edit/delete sync state.
  StreamSubscription<FileSystemEvent>? _dirWatchSub;
  String? _watchedResolvedPath;
  Timer? _watchDebounce;
  Timer? _noticeTimer;
  String? _externalNotice;
  bool _hasExternalConflict = false;
  bool _externallyDeleted = false;
  DateTime? _lastSavedAt;
  String? _lastSavedContent;
  String? _lastKnownText;
  DateTime? _dismissedDiskMtime;
  bool _dismissedDeleted = false;
  bool _checkingDisk = false;

  PreviewPluginRegistry get _registry =>
      widget.registry ?? DefaultPreviewPlugins.instance;

  static bool _isSyntheticOrRemotePath(String rawPath) {
    final lower = rawPath.trim().toLowerCase();
    return lower.startsWith('data:') ||
        lower.startsWith('http://') ||
        lower.startsWith('https://');
  }

  static bool _isDiskBacked(FilePreviewRequest req) =>
      !req.isRemoteNode &&
      req.inlineText == null &&
      req.inlineBytes == null &&
      !_isSyntheticOrRemotePath(req.path);

  @override
  void initState() {
    super.initState();
    _selectedPluginId = widget.request?.preferredPluginId;
    unawaited(_loadCurrent(fromInit: true));
    _syncDirectoryWatcher();
  }

  @override
  void didUpdateWidget(covariant FilePreviewPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    final a = oldWidget.request;
    final b = widget.request;
    final pathChanged =
        a?.path != b?.path || a?.remoteNodeId != b?.remoteNodeId;
    final payloadInputChanged =
        pathChanged ||
        a?.inlineText != b?.inlineText ||
        a?.diffOldText != b?.diffOldText ||
        a?.inlineBytes != b?.inlineBytes ||
        a?.mimeType != b?.mimeType;

    if (payloadInputChanged || a?.preferredPluginId != b?.preferredPluginId) {
      _selectedPluginId = b?.preferredPluginId;
      if (pathChanged) {
        _payload = null;
        _loadedPath = null;
        _dirty = false;
        _lastKnownText = null;
        _lastSavedAt = null;
        _lastSavedContent = null;
        _clearExternalSyncFlags();
      } else if (payloadInputChanged) {
        _dirty = false;
        _clearExternalSyncFlags();
      }
      if (payloadInputChanged) {
        unawaited(_loadCurrent());
        _syncDirectoryWatcher();
      }
    } else if (b?.startLine != null &&
        b!.startLine! > 0 &&
        (a?.startLine != b.startLine || a?.endLine != b.endLine) &&
        b.preferredPluginId == null) {
      _selectedPluginId = null;
    }

    if (!payloadInputChanged &&
        oldWidget.externalRefreshToken != widget.externalRefreshToken &&
        b != null &&
        _isDiskBacked(b)) {
      unawaited(_checkExternalDiskChange());
    }
  }

  @override
  void dispose() {
    _cancelDirectoryWatcher();
    _noticeTimer?.cancel();
    super.dispose();
  }

  void _clearExternalSyncFlags() {
    _noticeTimer?.cancel();
    _externalNotice = null;
    _hasExternalConflict = false;
    _externallyDeleted = false;
    _dismissedDiskMtime = null;
    _dismissedDeleted = false;
  }

  void _cancelDirectoryWatcher() {
    _watchDebounce?.cancel();
    _watchDebounce = null;
    unawaited(_dirWatchSub?.cancel());
    _dirWatchSub = null;
    _watchedResolvedPath = null;
  }

  void _syncDirectoryWatcher() {
    final req = widget.request;
    if (req == null || !_isDiskBacked(req)) {
      _cancelDirectoryWatcher();
      return;
    }
    try {
      final resolved = DesktopWindow.resolveLocalPath(
        req.path,
        workspacePath: req.workspacePath,
      );
      if (_watchedResolvedPath == resolved && _dirWatchSub != null) {
        return;
      }
      _cancelDirectoryWatcher();
      _watchedResolvedPath = resolved;

      final dirPath = p.dirname(resolved);
      final targetName = p.basename(resolved);
      final dir = Directory(dirPath);
      if (!dir.existsSync()) return;

      _dirWatchSub = dir
          .watch(recursive: false)
          .listen(
            (event) {
              if (!mounted) return;
              if (!_matchesTargetEvent(event, targetName)) return;
              _scheduleDiskCheck();
            },
            onError: (_) {},
            cancelOnError: false,
          );
    } catch (_) {
      // Synthetic/inaccessible paths never break Preview Hub.
    }
  }

  bool _matchesTargetEvent(FileSystemEvent event, String targetName) {
    bool namesMatch(String candidatePath) {
      final base = p.basename(candidatePath);
      if (Platform.isWindows) {
        return base.toLowerCase() == targetName.toLowerCase();
      }
      return base == targetName;
    }

    if (namesMatch(event.path)) return true;
    if (event is FileSystemMoveEvent && event.destination != null) {
      return namesMatch(event.destination!);
    }
    return false;
  }

  void _scheduleDiskCheck() {
    _watchDebounce?.cancel();
    _watchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (mounted) unawaited(_checkExternalDiskChange());
    });
  }

  void _showExternalNotice(String message) {
    _noticeTimer?.cancel();
    if (!mounted) return;
    setState(() => _externalNotice = message);
    _noticeTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) setState(() => _externalNotice = null);
    });
  }

  Future<FilePreviewPayload> _loadRemotePayload(
    FilePreviewRequest req, {
    bool forceRefresh = false,
  }) async {
    final reader = widget.remoteFileReader;
    final nodeId = req.remoteNodeId!;
    if (reader == null) {
      return FilePreviewPayload(
        descriptor: FilePreviewDescriptor.fromPath(
          req.path,
          mimeTypeOverride: req.mimeType,
        ),
        error: 'Not connected to Relay Hub to preview remote file.',
      );
    }
    return reader(
      nodeId,
      req.path,
      workspacePath: req.workspacePath,
      mimeTypeOverride: req.mimeType,
      diffOldTextOverride: req.diffOldText,
      forceRefresh: forceRefresh,
    );
  }

  Future<void> _loadCurrent({
    bool fromInit = false,
    bool forceRefresh = false,
  }) async {
    final req = widget.request;
    if (req == null) {
      if (fromInit) {
        _payload = null;
        _loadedPath = null;
        _loading = false;
        _dirty = false;
        _lastKnownText = null;
        _clearExternalSyncFlags();
      } else if (mounted) {
        setState(() {
          _payload = null;
          _loadedPath = null;
          _loading = false;
          _dirty = false;
          _lastKnownText = null;
          _clearExternalSyncFlags();
        });
      }
      return;
    }
    final epoch = ++_loadEpoch;
    final reqCacheKey = '${req.remoteNodeId ?? 'local'}::${req.path}';
    if (fromInit) {
      _loading = true;
      if (_loadedPath != reqCacheKey) {
        _payload = null;
        _loadedPath = null;
      }
    } else {
      setState(() {
        _loading = true;
        if (_loadedPath != reqCacheKey) {
          _payload = null;
          _loadedPath = null;
        }
      });
    }
    final FilePreviewPayload payload;
    if (req.isRemoteNode &&
        req.inlineText == null &&
        req.inlineBytes == null &&
        !_isSyntheticOrRemotePath(req.path)) {
      payload = await _loadRemotePayload(req, forceRefresh: forceRefresh);
    } else {
      payload = await FilePreviewLoader.load(
        req.path,
        workspacePath: req.workspacePath,
        inlineTextOverride: req.inlineText,
        diffOldTextOverride: req.diffOldText,
        inlineBytesOverride: req.inlineBytes,
        mimeTypeOverride: req.mimeType,
      );
    }
    if (!mounted || epoch != _loadEpoch) return;
    if (payload.text != null) {
      _lastKnownText = payload.text;
    }
    setState(() {
      _payload = payload;
      _loadedPath = reqCacheKey;
      _loading = false;
      _hasExternalConflict = false;
      _externallyDeleted = false;
      _dismissedDiskMtime = null;
      _dismissedDeleted = false;
    });
  }

  Future<void> _checkExternalDiskChange() async {
    final req = widget.request;
    if (_checkingDisk || !mounted || req == null || !_isDiskBacked(req)) {
      return;
    }
    final epoch = _loadEpoch;
    final currentPayload = _payload;
    _checkingDisk = true;
    try {
      final resolvedPath = DesktopWindow.resolveLocalPath(
        req.path,
        workspacePath: req.workspacePath,
      );
      final file = File(resolvedPath);
      final exists = await file.exists();
      if (!mounted || epoch != _loadEpoch) return;

      if (!exists) {
        if (_dirty) {
          if (!_dismissedDeleted && !_externallyDeleted) {
            setState(() {
              _externallyDeleted = true;
              _hasExternalConflict = false;
            });
          }
          return;
        }
        if (currentPayload?.isDeleted == true) return;
        if (currentPayload != null &&
            currentPayload.descriptor.isImage &&
            !currentPayload.descriptor.isSvg) {
          unawaited(FileImage(file).evict());
        }
        final deletedPayload = FilePreviewPayload(
          descriptor:
              currentPayload?.descriptor ??
              FilePreviewDescriptor.fromPath(
                resolvedPath,
                mimeTypeOverride: req.mimeType,
              ),
          isDeleted: true,
          error: 'File was deleted or not found on disk',
        );
        setState(() {
          _payload = deletedPayload;
          _loadedPath = req.path;
          _hasExternalConflict = false;
          _externallyDeleted = false;
        });
        return;
      }

      final fresh = await FilePreviewLoader.load(
        req.path,
        workspacePath: req.workspacePath,
        diffOldTextOverride: req.diffOldText,
        mimeTypeOverride: req.mimeType,
      );
      if (!mounted || epoch != _loadEpoch) return;

      // Ignore watcher echo immediately after our own Save.
      if (_lastSavedAt != null &&
          DateTime.now().difference(_lastSavedAt!) <
              const Duration(seconds: 3) &&
          _lastSavedContent != null &&
          fresh.text == _lastSavedContent) {
        if (currentPayload != null &&
            fresh.modifiedAt != currentPayload.modifiedAt) {
          setState(() => _payload = fresh);
        }
        return;
      }

      if (currentPayload != null && _sameDiskPayload(currentPayload, fresh)) {
        return;
      }

      if (_dirty) {
        if (_dismissedDiskMtime != null &&
            fresh.modifiedAt != null &&
            fresh.modifiedAt == _dismissedDiskMtime) {
          return;
        }
        setState(() {
          _hasExternalConflict = true;
          _externallyDeleted = false;
        });
        return;
      }

      if (fresh.descriptor.isImage && !fresh.descriptor.isSvg) {
        unawaited(FileImage(file).evict());
      }
      if (fresh.text != null) {
        _lastKnownText = fresh.text;
      }
      setState(() {
        _payload = fresh;
        _loadedPath = req.path;
        _hasExternalConflict = false;
        _externallyDeleted = false;
        _dismissedDiskMtime = null;
        _dismissedDeleted = false;
      });
      _showExternalNotice('Updated from disk');
    } catch (_) {
      // Transient filesystem race; next event or refresh will reconcile.
    } finally {
      _checkingDisk = false;
    }
  }

  static bool _sameDiskPayload(FilePreviewPayload a, FilePreviewPayload b) {
    if (a.isDeleted != b.isDeleted) return false;
    if (a.error != b.error) return false;
    if (a.text != null || b.text != null) {
      return a.text == b.text && a.diffBaselineText == b.diffBaselineText;
    }
    return a.modifiedAt == b.modifiedAt && listEquals(a.bytes, b.bytes);
  }

  Future<void> _reloadFromDisk() async {
    final req = widget.request;
    if (req == null) return;
    final epoch = ++_loadEpoch;
    final fresh = await FilePreviewLoader.load(
      req.path,
      workspacePath: req.workspacePath,
      inlineTextOverride: req.inlineText,
      diffOldTextOverride: req.diffOldText,
      inlineBytesOverride: req.inlineBytes,
      mimeTypeOverride: req.mimeType,
    );
    if (!mounted || epoch != _loadEpoch) return;
    if (_isDiskBacked(req) &&
        fresh.descriptor.isImage &&
        !fresh.descriptor.isSvg) {
      final resolved = DesktopWindow.resolveLocalPath(
        req.path,
        workspacePath: req.workspacePath,
      );
      unawaited(FileImage(File(resolved)).evict());
    }
    if (fresh.text != null) {
      _lastKnownText = fresh.text;
    }
    setState(() {
      _payload = fresh;
      _loadedPath = req.path;
      _dirty = false;
      _hasExternalConflict = false;
      _externallyDeleted = false;
      _dismissedDiskMtime = null;
      _dismissedDeleted = false;
    });
    if (!fresh.isDeleted) {
      _showExternalNotice('Reloaded from disk');
    }
  }

  Future<void> _keepLocalEdits() async {
    final req = widget.request;
    final wasDeleted = _externallyDeleted;
    DateTime? diskMtime;
    if (!wasDeleted && req != null && _isDiskBacked(req)) {
      try {
        final resolved = DesktopWindow.resolveLocalPath(
          req.path,
          workspacePath: req.workspacePath,
        );
        final f = File(resolved);
        if (await f.exists()) {
          diskMtime = (await f.stat()).modified;
        }
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _hasExternalConflict = false;
      _externallyDeleted = false;
      _dismissedDeleted = wasDeleted;
      _dismissedDiskMtime = diskMtime;
    });
  }

  Future<void> _restoreDeletedFile() async {
    final req = widget.request;
    final text = _lastKnownText;
    if (req == null || text == null || _restoring) return;
    setState(() => _restoring = true);
    try {
      await FilePreviewLoader.saveText(
        req.path,
        text,
        workspacePath: req.workspacePath,
      );
      _lastSavedAt = DateTime.now();
      _lastSavedContent = text;
      if (!mounted) return;
      setState(() => _restoring = false);
      await _loadCurrent();
      _showExternalNotice('Restored file');
    } catch (_) {
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _copyContent() async {
    final text = _payload?.text ?? widget.request?.path;
    if (text == null) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final req = widget.request;
    if (req == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(PolyglotIcons.file, size: 22, color: colors.textMuted),
              const SizedBox(height: 10),
              Text(
                'No file open in Preview.',
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 12.5,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Click any file:// link, Changes row, or attachment to inspect it side-by-side.',
                textAlign: TextAlign.center,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11.5,
                  weight: FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final reqCacheKey = '${req.remoteNodeId ?? 'local'}::${req.path}';
    if (_loading && (_payload == null || _loadedPath != reqCacheKey)) {
      return Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: colors.accentPrimary,
          ),
        ),
      );
    }

    final payload = _loadedPath == reqCacheKey ? _payload : null;
    if (payload == null) return const SizedBox.shrink();

    final desc = payload.descriptor;
    final preferredId =
        _selectedPluginId ??
        req.preferredPluginId ??
        (desc.isMarkdown
            ? (req.startLine != null && req.startLine! > 0
                  ? CodeDiffPreviewPlugin.pluginId
                  : widget.settings?.defaultMarkdownPreviewPluginId)
            : null);

    // Resolve plugins WITHOUT preferredPluginId so switcher options NEVER swap
    // positions when toggling; pick activePlugin separately from canonical list.
    final matchedPlugins = _registry.resolvePlugins(desc);
    FilePreviewPlugin? activePlugin;
    if (matchedPlugins.isNotEmpty) {
      if (preferredId != null) {
        for (final plugin in matchedPlugins) {
          if (plugin.id == preferredId) {
            activePlugin = plugin;
            break;
          }
        }
      }
      activePlugin ??= matchedPlugins.first;
    }

    final showDirtyDot = _dirty && (activePlugin?.supportsEdit ?? false);
    final relDir = _relativeDirLabel(req.path, req.workspacePath);
    final lineRangeLabel = req.lineRangeLabel;
    final editorLabel = widget.settings?.externalEditorLabel ?? 'VS Code';
    final titleName =
        (req.displayNameOverride != null &&
            req.displayNameOverride!.trim().isNotEmpty)
        ? req.displayNameOverride!.trim()
        : desc.displayName;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // File header + stable multi-plugin switcher + evenly spaced actions
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 10, 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  PolyglotFileIcon(
                    filePath: _isSyntheticOrRemotePath(req.path)
                        ? desc.displayName
                        : req.path,
                    size: 15,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            titleName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.monoBadge(
                              colors.textPrimary,
                              size: 12,
                            ),
                          ),
                        ),
                        if (showDirtyDot) ...[
                          const SizedBox(width: 6),
                          StatusDot(color: colors.accentPrimary, size: 6),
                        ],
                      ],
                    ),
                  ),
                  if (req.isPendingReview) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: colors.accentSecondary.withValues(
                          alpha: context.isDark ? 0.14 : 0.13,
                        ),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          StatusDot(color: colors.accentSecondary, size: 5),
                          const SizedBox(width: 4),
                          Text(
                            'Pending',
                            style: PolyglotTypography.monoBadge(
                              colors.accentSecondary,
                              size: 9.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (req.addedLines > 0) ...[
                    const SizedBox(width: 6),
                    Text(
                      '+${req.addedLines}',
                      style: PolyglotTypography.monoBadge(
                        colors.statusOk,
                        size: 10.5,
                      ),
                    ),
                  ],
                  if (req.removedLines > 0) ...[
                    const SizedBox(width: 4),
                    Text(
                      '-${req.removedLines}',
                      style: PolyglotTypography.monoBadge(
                        colors.statusDanger,
                        size: 10.5,
                      ),
                    ),
                  ],
                  if (lineRangeLabel != null) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgAccentSubtle,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        lineRangeLabel,
                        style: PolyglotTypography.monoBadge(
                          colors.accentPrimary,
                          size: 10.5,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 7),
              LayoutBuilder(
                builder: (context, constraints) {
                  final compactActions = constraints.maxWidth < 360;
                  final stackDirAbove = matchedPlugins.length > 1
                      ? constraints.maxWidth < 520
                      : constraints.maxWidth < 360;
                  final Widget? pluginSwitcher = matchedPlugins.length > 1
                      ? Container(
                          height: 26,
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            color: colors.bgCanvas,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: colors.borderSubtle.withValues(alpha: 0.7),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              for (final plugin in matchedPlugins)
                                _PluginTabChip(
                                  label: plugin.displayName,
                                  selected: plugin.id == activePlugin?.id,
                                  onTap: () {
                                    if (plugin.id == activePlugin?.id) return;
                                    setState(() {
                                      _selectedPluginId = plugin.id;
                                      _dirty = false;
                                    });
                                  },
                                ),
                            ],
                          ),
                        )
                      : null;

                  final actionsRow = Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      PolyglotIconButton(
                        icon: _copied
                            ? PolyglotIcons.check
                            : PolyglotIcons.copy,
                        tooltip: _copied ? 'Copied' : 'Copy contents',
                        size: 13.5,
                        padding: const EdgeInsets.all(5.5),
                        color: _copied ? colors.statusOk : null,
                        onPressed: _copyContent,
                      ),
                      if (req.isRemoteNode) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3.5,
                          ),
                          decoration: BoxDecoration(
                            color: colors.bgElevated,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: colors.borderSubtle.withValues(alpha: 0.7),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.satellite_alt_rounded,
                                size: 11.5,
                                color: colors.textSecondary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                req.remoteNodeName?.isNotEmpty == true
                                    ? req.remoteNodeName!
                                    : req.remoteNodeId!,
                                style: PolyglotTypography.monoBadge(
                                  colors.textSecondary,
                                  size: 10,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 4),
                        PolyglotIconButton(
                          icon: PolyglotIcons.refresh,
                          tooltip: 'Refresh remote file',
                          size: 13.5,
                          padding: const EdgeInsets.all(5.5),
                          onPressed: () => unawaited(
                            _loadCurrent(forceRefresh: true),
                          ),
                        ),
                      ] else ...[
                        const SizedBox(width: 6),
                        if (compactActions)
                          PolyglotIconButton(
                            icon: PolyglotIcons.openInNew,
                            tooltip: 'Open in $editorLabel',
                            size: 13.5,
                            padding: const EdgeInsets.all(5.5),
                            onPressed: () => unawaited(
                              DesktopWindow.openInExternalEditor(
                                req.path,
                                workspacePath: req.workspacePath,
                                line: req.startLine,
                                editorCommandTemplate: widget.settings?.effectiveExternalEditorCommand,
                              ),
                            ),
                          )
                        else
                          ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 26),
                            child: PolyglotChip(
                              onTap: () => unawaited(
                                DesktopWindow.openInExternalEditor(
                                  req.path,
                                  workspacePath: req.workspacePath,
                                  line: req.startLine,
                                  editorCommandTemplate: widget.settings?.effectiveExternalEditorCommand,
                                ),
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 4.5,
                              ),
                              borderRadius: 6,
                              backgroundColor: colors.bgHover,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    PolyglotIcons.openInNew,
                                    size: 12,
                                    color: colors.textSecondary,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    editorLabel,
                                    style: PolyglotTypography.uiLabel(
                                      colors.textSecondary,
                                      size: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        const SizedBox(width: 6),
                        PolyglotIconButton(
                          icon: PolyglotIcons.folderOpen,
                          tooltip: 'Reveal in folder',
                          size: 13.5,
                          padding: const EdgeInsets.all(5.5),
                          onPressed: () => unawaited(
                            DesktopWindow.revealInFileManager(
                              req.path,
                              workspacePath: req.workspacePath,
                            ),
                          ),
                        ),
                      ],
                    ],
                  );

                  if (stackDirAbove) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (relDir != null) ...[
                          Text(
                            relDir,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 10.5,
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        SizedBox(
                          width: constraints.maxWidth,
                          child: Wrap(
                            alignment: pluginSwitcher != null
                                ? WrapAlignment.spaceBetween
                                : WrapAlignment.end,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 10,
                            runSpacing: 6,
                            children: [
                              ?pluginSwitcher,
                              actionsRow,
                            ],
                          ),
                        ),
                      ],
                    );
                  }

                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (relDir != null)
                        Expanded(
                          child: Text(
                            relDir,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 10.5,
                            ),
                          ),
                        )
                      else
                        const Spacer(),
                      if (pluginSwitcher != null) ...[
                        const SizedBox(width: 10),
                        pluginSwitcher,
                        const SizedBox(width: 10),
                        Container(
                          width: 1,
                          height: 14,
                          color: colors.borderSubtle.withValues(alpha: 0.55),
                        ),
                        const SizedBox(width: 10),
                      ] else
                        const SizedBox(width: 10),
                      actionsRow,
                    ],
                  );
                },
              ),
            ],
          ),
        ),
        Divider(
          height: 1,
          thickness: 1,
          color: colors.borderSubtle.withValues(alpha: 0.35),
        ),
        // Active plugin body
        Expanded(
          child: payload.isDeleted
              ? _buildDeletedState(colors, payload, req)
              : payload.error != null
              ? _buildErrorState(colors, payload.error!, req)
              : (activePlugin != null
                    ? activePlugin.buildView(
                        context,
                        PreviewPluginContext(
                          request: req,
                          payload: payload,
                          showDiffMode: req.initialDiffMode,
                          externalNotice: _externalNotice,
                          hasExternalConflict: _hasExternalConflict,
                          externallyDeleted: _externallyDeleted,
                          onReloadFromDisk: () => unawaited(
                            req.isRemoteNode
                                ? _loadCurrent(forceRefresh: true)
                                : _reloadFromDisk(),
                          ),
                          onKeepLocalEdits: () => unawaited(_keepLocalEdits()),
                          remoteFileLoader:
                              req.isRemoteNode &&
                                  widget.remoteFileReader != null
                              ? (path, {workspacePath}) =>
                                    widget.remoteFileReader!(
                                      req.remoteNodeId!,
                                      path,
                                      workspacePath:
                                          workspacePath ?? req.workspacePath,
                                    )
                              : null,
                          onRemoteSave:
                              req.isRemoteNode &&
                                  widget.remoteFileWriter != null
                              ? (text) => widget.remoteFileWriter!(
                                  req.remoteNodeId!,
                                  req.path,
                                  text,
                                  workspacePath: req.workspacePath,
                                )
                              : null,
                          onOpenFileLink: (rawLink) {
                            final parsed = FileLinkTarget.parse(
                              rawLink,
                              workspacePath: req.workspacePath,
                            );
                            if (parsed != null) widget.onOpenFileLink(parsed);
                          },
                          onOpenImageLightbox: widget.onOpenImageLightbox,
                          onDirtyChanged: (dirty) {
                            if (mounted && _dirty != dirty) {
                              setState(() => _dirty = dirty);
                            }
                          },
                          onSaved: (savedText) {
                            if (!mounted) return;
                            final now = DateTime.now();
                            _lastSavedAt = now;
                            _lastSavedContent = savedText;
                            _lastKnownText = savedText;
                            setState(() {
                              _hasExternalConflict = false;
                              _externallyDeleted = false;
                              _dismissedDiskMtime = null;
                              _dismissedDeleted = false;
                              _payload = FilePreviewPayload(
                                descriptor: payload.descriptor,
                                text: savedText,
                                bytes: payload.bytes,
                                diffBaselineText: payload.diffBaselineText,
                                diffBaselineLabel: payload.diffBaselineLabel,
                                lineCount: savedText.isEmpty
                                    ? 0
                                    : '\n'.allMatches(savedText).length + 1,
                                modifiedAt: now,
                              );
                            });
                          },
                        ),
                      )
                    : _buildErrorState(
                        colors,
                        'No preview plugin registered for ${desc.mimeType}.',
                        req,
                      )),
        ),
        // Calm metadata footer bar
        Divider(
          height: 1,
          thickness: 1,
          color: colors.borderSubtle.withValues(alpha: 0.35),
        ),
        Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          color: colors.bgSubtle,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  _externalNotice != null &&
                          activePlugin?.id != CodeDiffPreviewPlugin.pluginId
                      ? _externalNotice!
                      : _leftStatusText(payload),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.mono(
                    _externalNotice != null &&
                            activePlugin?.id != CodeDiffPreviewPlugin.pluginId
                        ? colors.statusOk
                        : colors.textMuted,
                    size: 10.5,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  '${payload.formattedSize}'
                  '${activePlugin != null ? ' · ${activePlugin.displayName}' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: PolyglotTypography.mono(colors.textMuted, size: 10.5),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _leftStatusText(FilePreviewPayload payload) {
    final ext = payload.descriptor.extension.toUpperCase();
    final kind = ext.isNotEmpty ? ext : payload.descriptor.mimeType;
    if (payload.lineCount > 0) {
      return '$kind · UTF-8 · ${payload.lineCount} lines';
    }
    if (ext.isEmpty) {
      return payload.descriptor.mimeType;
    }
    return '$kind · ${payload.descriptor.mimeType}';
  }

  String? _relativeDirLabel(String filePath, String? workspacePath) {
    final trimmed = filePath.trim();
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('data:')) return null;
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      final host = Uri.tryParse(trimmed)?.host;
      return (host != null && host.isNotEmpty) ? host : null;
    }
    final pathCtx = DesktopWindow.pathContextFor(
      trimmed,
      workspacePath: workspacePath,
    );
    final dir = pathCtx.dirname(trimmed);
    if (workspacePath != null && workspacePath.isNotEmpty) {
      try {
        final rel = pathCtx.relative(dir, from: workspacePath);
        if (!rel.startsWith('..') && !pathCtx.isAbsolute(rel)) {
          final posix = rel.replaceAll('\\', '/');
          return posix == '.' ? './' : '$posix/';
        }
      } catch (_) {
        // Fall back to full directory path for cross-root/cross-drive paths.
      }
    }
    return '${dir.replaceAll('\\', '/')}/';
  }

  Widget _buildDeletedState(
    PolyglotColors colors,
    FilePreviewPayload payload,
    FilePreviewRequest req,
  ) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(PolyglotIcons.folderOff, size: 22, color: colors.textMuted),
          const SizedBox(height: 10),
          Text(
            payload.error ?? 'File was deleted or not found on disk',
            textAlign: TextAlign.center,
            style: PolyglotTypography.uiLabel(
              colors.textSecondary,
              size: 12,
              weight: FontWeight.w400,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              if (_lastKnownText != null)
                PolyglotChip(
                  onTap: _restoring
                      ? null
                      : () => unawaited(_restoreDeletedFile()),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  borderRadius: 6,
                  backgroundColor: colors.accentPrimary,
                  child: Text(
                    _restoring ? 'Restoring…' : 'Restore file',
                    style: PolyglotTypography.uiLabel(
                      Colors.white,
                      size: 11.5,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
              PolyglotChip(
                onTap: () => unawaited(_loadCurrent()),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                borderRadius: 6,
                backgroundColor: colors.bgHover,
                child: Text(
                  'Retry',
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11.5,
                  ),
                ),
              ),
              PolyglotChip(
                onTap: () => unawaited(
                  DesktopWindow.revealInFileManager(
                    req.path,
                    workspacePath: req.workspacePath,
                  ),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                borderRadius: 6,
                backgroundColor: colors.bgHover,
                child: Text(
                  'Reveal folder',
                  style: PolyglotTypography.uiLabel(
                    colors.accentPrimary,
                    size: 11.5,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _buildErrorState(
    PolyglotColors colors,
    String message,
    FilePreviewRequest req,
  ) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(PolyglotIcons.file, size: 22, color: colors.textMuted),
          const SizedBox(height: 10),
          Text(
            message,
            textAlign: TextAlign.center,
            style: PolyglotTypography.uiLabel(
              colors.textSecondary,
              size: 12,
              weight: FontWeight.w400,
            ),
          ),
          const SizedBox(height: 12),
          PolyglotChip(
            onTap: () => unawaited(
              DesktopWindow.openInExternalEditor(
                req.path,
                workspacePath: req.workspacePath,
                line: req.startLine,
                editorCommandTemplate: widget.settings?.effectiveExternalEditorCommand,
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            borderRadius: 6,
            backgroundColor: colors.bgHover,
            child: Text(
              'Open externally',
              style: PolyglotTypography.uiLabel(
                colors.accentPrimary,
                size: 11.5,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

final class _PluginTabChip extends StatelessWidget {
  const _PluginTabChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          curve: PolyglotMotion.easeOut,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(
            color: selected
                ? colors.bgAccentSubtle
                : colors.bgAccentSubtle.withValues(alpha: 0.0),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: PolyglotTypography.uiLabel(
              selected ? colors.accentPrimary : colors.textMuted,
              size: 10.5,
              weight: selected ? FontWeight.w600 : FontWeight.w500,
            ).copyWith(height: 1.15),
          ),
        ),
      ),
    );
  }
}
