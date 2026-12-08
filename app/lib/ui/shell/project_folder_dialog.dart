import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../infra/git_worktree_inspector.dart';
import '../../l10n/l10n.dart';
import '../../services/app_settings.dart';
import '../../services/workspace_service.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../features/settings/settings_primitives.dart';

enum _PathProbeState {
  empty,
  invalid,
  existsDir,
  existsGitRepo,
  existsFile,
  missing,
  registered,
  worktreeOfExisting,
}

/// Calm Aerospace tonal modal for adding/creating or renaming persistent
/// sidebar `Projects` folders, matching [CustomAgentDialog] and
/// [SettingsPrimitives].
final class ProjectFolderDialog extends StatefulWidget {
  const ProjectFolderDialog._({
    required this.workspaceService,
    this.existingFolder,
  });

  final WorkspaceService workspaceService;
  final ProjectFolder? existingFolder;

  bool get _isEdit => existingFolder != null;

  /// Opens the tonal `Add Project Folder` modal. Returns the added/updated
  /// [ProjectFolder], or `null` if cancelled.
  static Future<ProjectFolder?> showAdd(
    BuildContext context, {
    required WorkspaceService workspaceService,
  }) => _show(
    context,
    barrierLabel: context.l10n.commonClose,
    dialog: ProjectFolderDialog._(workspaceService: workspaceService),
  );

  /// Opens the tonal `Edit Project Folder` modal to update display name and/or
  /// rebind the project's root folder on disk. Returns the updated
  /// [ProjectFolder], or `null` if cancelled.
  static Future<ProjectFolder?> showEdit(
    BuildContext context, {
    required WorkspaceService workspaceService,
    required ProjectFolder folder,
  }) => _show(
    context,
    barrierLabel: context.l10n.commonClose,
    dialog: ProjectFolderDialog._(
      workspaceService: workspaceService,
      existingFolder: folder,
    ),
  );

  /// Alias for [showEdit] retained for existing callers.
  static Future<ProjectFolder?> showRename(
    BuildContext context, {
    required WorkspaceService workspaceService,
    required ProjectFolder folder,
  }) => showEdit(
    context,
    workspaceService: workspaceService,
    folder: folder,
  );

  static Future<ProjectFolder?> _show(
    BuildContext context, {
    required String barrierLabel,
    required ProjectFolderDialog dialog,
  }) => showGeneralDialog<ProjectFolder>(
    context: context,
    barrierDismissible: true,
    barrierLabel: barrierLabel,
    barrierColor: Colors.black.withValues(alpha: 0.38),
    transitionDuration: PolyglotMotion.fast(context),
    pageBuilder: (_, _, _) => dialog,
    transitionBuilder: (_, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: PolyglotMotion.easeOut,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );

  @override
  State<ProjectFolderDialog> createState() => _ProjectFolderDialogState();
}

final class _ProjectFolderDialogState extends State<ProjectFolderDialog> {
  late final TextEditingController _pathCtrl;
  late final TextEditingController _nameCtrl;
  final FocusNode _pathFocus = FocusNode();
  final FocusNode _nameFocus = FocusNode();

  bool _createIfMissing = true;
  bool _pinned = false;
  bool _submitting = false;
  String? _errorText;
  _PathProbeState _probeState = _PathProbeState.empty;
  String? _matchedParentProjectName;

  @override
  void initState() {
    super.initState();
    final existing = widget.existingFolder;
    if (existing != null) {
      _pathCtrl = TextEditingController(text: existing.path);
      _nameCtrl = TextEditingController(text: existing.name ?? '');
      _pinned = existing.pinned;
      _createIfMissing = false;
      _probePathSync(existing.path);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          if (_probeState == _PathProbeState.missing) {
            _pathFocus.requestFocus();
          } else {
            _nameFocus.requestFocus();
          }
        }
      });
    } else {
      final initialWs = widget.workspaceService.activeWorkspacePath ?? '';
      _pathCtrl = TextEditingController(text: initialWs);
      _nameCtrl = TextEditingController();
      _probePathSync(initialWs);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _pathFocus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _pathCtrl.dispose();
    _nameCtrl.dispose();
    _pathFocus.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  bool get _pathChangedInEdit {
    final existing = widget.existingFolder;
    if (existing == null) return false;
    final normalized = WorkspaceService.normalizePath(_pathCtrl.text);
    return normalized.isNotEmpty &&
        !WorkspaceService.samePath(normalized, existing.path);
  }

  void _probePathSync(String raw) {
    _matchedParentProjectName = null;
    final normalized = WorkspaceService.normalizePath(raw);
    if (normalized.isEmpty) {
      _probeState = _PathProbeState.empty;
      return;
    }
    if (!p.isAbsolute(normalized)) {
      _probeState = _PathProbeState.invalid;
      return;
    }
    final existing = widget.existingFolder;
    final exactMatch = widget.workspaceService.findProjectByPath(normalized);
    if (exactMatch != null &&
        (existing == null || exactMatch.id != existing.id)) {
      _probeState = _PathProbeState.registered;
      return;
    }
    if (existing == null) {
      final owningProject = widget.workspaceService.resolveProjectForWorkspace(
        normalized,
      );
      if (owningProject != null) {
        _matchedParentProjectName = owningProject.displayName;
        _probeState = _PathProbeState.worktreeOfExisting;
        return;
      }
    }
    try {
      final type = FileSystemEntity.typeSync(normalized);
      if (type == FileSystemEntityType.directory) {
        final isGit =
            GitWorktreeInspector.resolveGitCommonDirSync(normalized) != null;
        _probeState = isGit
            ? _PathProbeState.existsGitRepo
            : _PathProbeState.existsDir;
      } else if (type == FileSystemEntityType.notFound) {
        _probeState = _PathProbeState.missing;
      } else {
        _probeState = _PathProbeState.existsFile;
      }
    } catch (_) {
      _probeState = _PathProbeState.invalid;
    }
  }

  String _derivedBasenameHint(AppLocalizations l10n) {
    final raw = _pathCtrl.text.trim().isNotEmpty
        ? _pathCtrl.text
        : (widget.existingFolder?.path ?? '');
    final normalized = WorkspaceService.normalizePath(raw);
    if (normalized.isEmpty) return l10n.projectFolderDefaultNameHint;
    final base = p.basename(normalized);
    return base.isNotEmpty ? base : l10n.projectFolderDefaultNameHint;
  }

  List<WorkspaceEntry> get _unregisteredRecents {
    if (widget._isEdit) return const <WorkspaceEntry>[];
    final registered = widget.workspaceService.projectFolders;
    final all = widget.workspaceService.recentWorkspaces(limit: 8);
    return all
        .where(
          (entry) => !registered.any(
            (folder) => WorkspaceService.samePath(folder.path, entry.path),
          ),
        )
        .take(4)
        .toList(growable: false);
  }

  bool get _canSubmit {
    if (_submitting) return false;
    final trimmed = _pathCtrl.text.trim();
    if (trimmed.isEmpty) return false;
    if (_probeState == _PathProbeState.invalid ||
        _probeState == _PathProbeState.existsFile) {
      return false;
    }
    if (widget._isEdit) {
      if (_pathChangedInEdit && _probeState == _PathProbeState.registered) {
        return false;
      }
      if (_pathChangedInEdit &&
          _probeState == _PathProbeState.missing &&
          !_createIfMissing) {
        return false;
      }
      return true;
    }
    if (_probeState == _PathProbeState.missing && !_createIfMissing) {
      return false;
    }
    return true;
  }

  Future<void> _browseFolder() async {
    final current = WorkspaceService.normalizePath(_pathCtrl.text);
    final initialDir =
        current.isNotEmpty && Directory(current).existsSync()
        ? current
        : widget.workspaceService.activeWorkspacePath;
    final picked = await getDirectoryPath(
      initialDirectory: initialDir,
      confirmButtonText: context.l10n.commonSelectFolder,
    );
    if (picked == null || picked.trim().isEmpty || !mounted) return;
    setState(() {
      _pathCtrl.text = picked.trim();
      _errorText = null;
      _probePathSync(_pathCtrl.text);
    });
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      final rawName = _nameCtrl.text.trim();
      ProjectFolder? result;
      if (widget._isEdit) {
        result = await widget.workspaceService.updateProjectFolder(
          widget.existingFolder!.id,
          rootPath: _pathChangedInEdit ? _pathCtrl.text.trim() : null,
          createIfMissing: _createIfMissing,
          name: rawName,
          clearName: rawName.isEmpty,
        );
      } else {
        final added = await widget.workspaceService.addProjectFolder(
          _pathCtrl.text.trim(),
          name: rawName.isEmpty ? null : rawName,
          createIfMissing: _createIfMissing,
          selectActive: true,
          pinned: _pinned,
        );
        result = added.folder;
      }
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } on WorkspaceFolderException catch (err) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorText = err.message;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorText = err.toString();
      });
    }
  }

  Widget? _buildPathStatusBadge(AppLocalizations l10n) => switch (_probeState) {
    _PathProbeState.empty => null,
    _PathProbeState.existsGitRepo => SettingsStatusBadge(
      label: l10n.projectFolderBadgeGitRepo,
      tone: SettingsTone.success,
      showDot: true,
    ),
    _PathProbeState.existsDir => SettingsStatusBadge(
      label: l10n.projectFolderBadgeExists,
      tone: SettingsTone.success,
      showDot: true,
    ),
    _PathProbeState.registered => widget._isEdit
        ? SettingsStatusBadge(
            label: l10n.projectFolderBadgeUsedByOther,
            tone: SettingsTone.danger,
          )
        : SettingsStatusBadge(
            label: l10n.projectFolderBadgeInProjects,
            tone: SettingsTone.neutral,
            icon: PolyglotIcons.check,
          ),
    _PathProbeState.worktreeOfExisting => SettingsStatusBadge(
      label: l10n.projectFolderBadgeWorktreeOf(
        _matchedParentProjectName ?? l10n.sidebarProjectsHeading,
      ),
      tone: SettingsTone.accent,
      showDot: true,
    ),
    _PathProbeState.missing => _createIfMissing
        ? SettingsStatusBadge(
            label: l10n.projectFolderBadgeWillCreate,
            tone: SettingsTone.accent,
            showDot: true,
          )
        : SettingsStatusBadge(
            label: l10n.projectFolderBadgeNotFound,
            tone: SettingsTone.warning,
          ),
    _PathProbeState.existsFile => SettingsStatusBadge(
      label: l10n.projectFolderBadgeNotAFolder,
      tone: SettingsTone.danger,
    ),
    _PathProbeState.invalid => SettingsStatusBadge(
      label: l10n.projectFolderBadgeUseAbsolute,
      tone: SettingsTone.warning,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isEdit = widget._isEdit;
    final recents = _unregisteredRecents;
    final statusBadge = _buildPathStatusBadge(l10n);

    final submitLabel = isEdit
        ? (_pathChangedInEdit
              ? l10n.projectFolderRelocateAndSave
              : l10n.commonSaveChanges)
        : (_probeState == _PathProbeState.missing && _createIfMissing
              ? l10n.projectFolderCreateAndAdd
              : (_probeState == _PathProbeState.worktreeOfExisting
                    ? l10n.projectFolderLinkWorktree
                    : (_probeState == _PathProbeState.registered
                          ? l10n.projectFolderUpdateProject
                          : l10n.projectFolderAddProject)));

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        shadowColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 496),
          child: Container(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
            decoration: BoxDecoration(
              color: colors.bgElevated,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: colors.borderSubtle.withValues(alpha: 0.75),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: context.isDark ? 0.45 : 0.14,
                  ),
                  offset: const Offset(0, 14),
                  blurRadius: 32,
                  spreadRadius: -4,
                ),
              ],
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: colors.bgSubtle,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Center(
                          child: Icon(
                            isEdit
                                ? PolyglotIcons.edit
                                : PolyglotIcons.folderOpen,
                            size: 16,
                            color: colors.accentSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isEdit
                                  ? l10n.projectFolderEditTitle
                                  : l10n.projectFolderAddTitle,
                              style: PolyglotTypography.uiLabel(
                                colors.textPrimary,
                                size: 14,
                                weight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isEdit
                                  ? l10n.projectFolderEditSubtitle
                                  : l10n.projectFolderAddSubtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                colors.textMuted,
                                size: 11,
                                weight: FontWeight.w400,
                              ),
                            ),
                          ],
                        ),
                      ),
                      SettingsIconButton(
                        icon: PolyglotIcons.close,
                        compact: true,
                        iconSize: 14,
                        tooltip: l10n.commonClose,
                        onTap: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (!isEdit && recents.isNotEmpty) ...[
                    Text(
                      l10n.composerRecentWorkspaces,
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 10,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final ws in recents)
                          _RecentWorkspaceChip(
                            entry: ws,
                            selected: WorkspaceService.samePath(
                              ws.path,
                              WorkspaceService.normalizePath(_pathCtrl.text),
                            ),
                            onTap: () {
                              setState(() {
                                _pathCtrl.text = ws.path;
                                _errorText = null;
                                _probePathSync(ws.path);
                              });
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                  ],
                  Row(
                    children: [
                      Text(
                        l10n.projectFolderPathLabel,
                        style: PolyglotTypography.uiLabel(
                          colors.textSecondary,
                          size: 11.5,
                          weight: FontWeight.w500,
                        ),
                      ),
                      const Spacer(),
                      ?statusBadge,
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: SettingsTextField(
                          controller: _pathCtrl,
                          focusNode: _pathFocus,
                          hintText: '~/projects/my-project',
                          leadingIcon: PolyglotIcons.folder,
                          mono: true,
                          showClear: true,
                          onChanged: (value) {
                            setState(() {
                              _errorText = null;
                              _probePathSync(value);
                            });
                          },
                          onSubmitted: (_) => unawaited(_submit()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SettingsButton(
                        label: l10n.commonBrowse,
                        icon: PolyglotIcons.folderOpen,
                        variant: SettingsButtonVariant.secondary,
                        onTap: _submitting ? null : () => unawaited(_browseFolder()),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SettingsTextField(
                    controller: _nameCtrl,
                    focusNode: _nameFocus,
                    label: isEdit
                        ? l10n.projectFolderDisplayNameLabel
                        : l10n.projectFolderDisplayNameOptional,
                    hintText: _derivedBasenameHint(l10n),
                    showClear: true,
                    onChanged: (_) => setState(() => _errorText = null),
                    onSubmitted: (_) => unawaited(_submit()),
                  ),
                  if (!isEdit ||
                      (_pathChangedInEdit &&
                          _probeState == _PathProbeState.missing)) ...[
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgSubtle,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: colors.borderSubtle.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SettingsToggleRow(
                            title: l10n.projectFolderCreateIfMissingTitle,
                            subtitle: l10n.projectFolderCreateIfMissingSubtitle,
                            value: _createIfMissing,
                            onChanged: (v) => setState(() {
                              _createIfMissing = v;
                              _errorText = null;
                            }),
                          ),
                          if (!isEdit) ...[
                            const SettingsCardDivider(verticalMargin: 10),
                            SettingsToggleRow(
                              title: l10n.projectFolderPinTitle,
                              subtitle: l10n.projectFolderPinSubtitle,
                              value: _pinned,
                              onChanged: (v) => setState(() => _pinned = v),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  if (_errorText != null) ...[
                    const SizedBox(height: 12),
                    SettingsNoticeBanner(
                      message: _errorText!,
                      tone: SettingsTone.danger,
                      onDismiss: () => setState(() => _errorText = null),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      if (!isEdit)
                        Expanded(
                          child: Text(
                            l10n.projectFolderRemoveSafeNote,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textMuted,
                              size: 10.5,
                              weight: FontWeight.w400,
                            ),
                          ),
                        )
                      else
                        const Spacer(),
                      const SizedBox(width: 12),
                      SettingsButton(
                        label: l10n.commonCancel,
                        variant: SettingsButtonVariant.quiet,
                        onTap: () => Navigator.of(context).pop(),
                      ),
                      const SizedBox(width: 8),
                      SettingsButton(
                        label: submitLabel,
                        icon: isEdit
                            ? PolyglotIcons.check
                            : PolyglotIcons.newSession,
                        variant: SettingsButtonVariant.primary,
                        loading: _submitting,
                        onTap: _canSubmit ? () => unawaited(_submit()) : null,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _RecentWorkspaceChip extends StatefulWidget {
  const _RecentWorkspaceChip({
    required this.entry,
    required this.selected,
    required this.onTap,
  });

  final WorkspaceEntry entry;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_RecentWorkspaceChip> createState() => _RecentWorkspaceChipState();
}

final class _RecentWorkspaceChipState extends State<_RecentWorkspaceChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(7);
    return Tooltip(
      message: widget.entry.path,
      waitDuration: const Duration(milliseconds: 500),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: widget.selected
                        ? colors.bgAccentSubtle
                        : colors.bgSubtle,
                    borderRadius: radius,
                    border: Border.all(
                      color: widget.selected
                          ? colors.accentPrimary.withValues(alpha: 0.45)
                          : colors.borderSubtle.withValues(alpha: 0.6),
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: AnimatedOpacity(
                  opacity: _hovered ? 1.0 : 0.0,
                  duration: PolyglotMotion.fast(context),
                  curve: PolyglotMotion.easeOut,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.bgHover.withValues(alpha: 0.55),
                      borderRadius: radius,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 5,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      PolyglotIcons.folder,
                      size: 12,
                      color: widget.selected
                          ? colors.accentPrimary
                          : colors.textMuted,
                    ),
                    const SizedBox(width: 5),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 180),
                      child: Text(
                        widget.entry.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          widget.selected
                              ? colors.textPrimary
                              : colors.textSecondary,
                          size: 11.5,
                          weight: widget.selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
