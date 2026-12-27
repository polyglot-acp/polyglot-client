import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/knowledge_service.dart';
import '../../session/session_controller.dart';
import '../design/polyglot_theme.dart';
import '../features/settings/settings_primitives.dart';
import 'knowledge_card_action_dialogs.dart';
import 'knowledge_shared_widgets.dart';
import 'knowledge_ui_models.dart';

/// Modal Knowledge Card & Graph Inspector (`ADR 0016 Stage 2`).
///
/// Displays:
/// - Title, kind badge (`Atomic` / `Auto-MOC`), `Isolated` scope badge,
///   environment scope, and `userPinned` lock
/// - Grounded summary text
/// - Verbatim `entities[]` tokens (monospaced, never normalized/lowercased)
/// - Canonical `topicTags`
/// - Incident typed graph `edges` (`part_of`, `supersedes`, `contradicts`,
///   `related_to`) with 1-click navigation to neighbor cards via
///   [KnowledgeService.readCardWithGraph] and strict `FolderScope.isolated`
///   enforcement
/// - Clickable [SourceAnchor] rows jumping directly to originating sessions
/// - Quick actions: **Crystallize Note**, **Distill Session → KB**, and
///   **Consolidate / Auto-MOC** (`dryRun` -> `apply` -> 1-tap `Undo`).
final class KnowledgeCardInspector extends StatefulWidget {
  const KnowledgeCardInspector._({
    required this.knowledgeService,
    required this.initialCardId,
    this.sessionManager,
    this.callerFolderId,
    this.activeSessionId,
    this.activeNodeId,
    this.onJumpToAnchor,
  });

  final KnowledgeService knowledgeService;
  final String initialCardId;
  final SessionManager? sessionManager;
  final String? callerFolderId;
  final String? activeSessionId;
  final String? activeNodeId;
  final void Function(SourceAnchor anchor, {String? sourceLabel})?
  onJumpToAnchor;

  /// Opens the Knowledge Card & Graph Inspector dialog.
  static Future<void> show(
    BuildContext context, {
    required KnowledgeService knowledgeService,
    required String cardId,
    SessionManager? sessionManager,
    String? callerFolderId,
    String? activeSessionId,
    String? activeNodeId,
    void Function(SourceAnchor anchor, {String? sourceLabel})? onJumpToAnchor,
  }) => showKnowledgeDialog<void>(
    context,
    builder: (_) => KnowledgeCardInspector._(
      knowledgeService: knowledgeService,
      initialCardId: cardId,
      sessionManager: sessionManager,
      callerFolderId: callerFolderId,
      activeSessionId: activeSessionId,
      activeNodeId: activeNodeId,
      onJumpToAnchor: onJumpToAnchor,
    ),
  );

  @override
  State<KnowledgeCardInspector> createState() => _KnowledgeCardInspectorState();
}

final class _KnowledgeCardInspectorState extends State<KnowledgeCardInspector> {
  static const int _maxNavHistory = 32;

  late String _currentCardId;
  final List<String> _navHistory = <String>[];
  String? _statusMessage;
  bool _statusIsError = false;
  bool _distilling = false;

  @override
  void initState() {
    super.initState();
    _currentCardId = widget.initialCardId;
  }

  void _navigateToNeighbor(String peerCardId, {required String? scopeFolderId}) {
    final trimmed = peerCardId.trim();
    if (trimmed.isEmpty || trimmed == _currentCardId) return;
    final graph = widget.knowledgeService.readCardWithGraph(
      trimmed,
      callerFolderId: scopeFolderId,
      enforceCallerIsolation: true,
    );
    if (graph == null || graph.blockedByIsolation || graph.card.isDeleted) {
      setState(() {
        _statusIsError = true;
        _statusMessage =
            'Linked card is protected by an isolated folder boundary or unavailable.';
      });
      return;
    }
    setState(() {
      _navHistory.add(_currentCardId);
      while (_navHistory.length > _maxNavHistory) {
        _navHistory.removeAt(0);
      }
      _currentCardId = trimmed;
      _statusMessage = null;
      _statusIsError = false;
    });
  }

  void _navigateBack() {
    if (_navHistory.isEmpty) return;
    setState(() {
      _currentCardId = _navHistory.removeLast();
      _statusMessage = null;
      _statusIsError = false;
    });
  }

  Future<void> _openCrystallize({String? defaultFolderId}) async {
    final created = await CrystallizeCardDialog.show(
      context,
      knowledgeService: widget.knowledgeService,
      initialFolderId: defaultFolderId,
      activeSessionId: widget.activeSessionId,
      activeNodeId: widget.activeNodeId,
    );
    if (created != null && mounted) {
      setState(() {
        _navHistory.add(_currentCardId);
        while (_navHistory.length > _maxNavHistory) {
          _navHistory.removeAt(0);
        }
        _currentCardId = created.id;
        _statusIsError = false;
        _statusMessage = 'Crystallized "${created.title}".';
      });
    }
  }

  Future<void> _runDistillSession({String? folderId}) async {
    final sessionId =
        widget.activeSessionId?.trim() ??
        widget.sessionManager?.activeSessionId?.trim() ??
        '';
    setState(() {
      _distilling = true;
      _statusMessage = null;
      _statusIsError = false;
    });
    try {
      final result = await runDistillSessionOrCrystallize(
        context,
        knowledgeService: widget.knowledgeService,
        activeSessionId: sessionId.isEmpty ? null : sessionId,
        activeNodeId: widget.activeNodeId,
        folderId: folderId,
      );
      if (!mounted) return;
      setState(() {
        if (result.createdCard != null) {
          _navHistory.add(_currentCardId);
          while (_navHistory.length > _maxNavHistory) {
            _navHistory.removeAt(0);
          }
          _currentCardId = result.createdCard!.id;
        }
        _statusIsError = result.isError;
        _statusMessage = result.message;
      });
    } finally {
      if (mounted) {
        setState(() => _distilling = false);
      }
    }
  }

  Future<void> _openConsolidate({String? folderId}) async {
    await KnowledgeConsolidateDialog.show(
      context,
      knowledgeService: widget.knowledgeService,
      folderId: folderId,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return ListenableBuilder(
      listenable: widget.knowledgeService,
      builder: (context, _) {
        final store = widget.knowledgeService.store;
        final foldersById = <String, TopicFolder>{
          for (final f in store.listFolders(includeArchived: true)) f.id: f,
        };
        final graph = widget.knowledgeService.readCardWithGraph(
          _currentCardId,
          callerFolderId: widget.callerFolderId,
          enforceCallerIsolation: true,
        );

        if (graph == null || graph.blockedByIsolation) {
          return KnowledgeDialogShell(
            icon: Icons.lock_outline_rounded,
            title: 'Knowledge Card Unavailable',
            maxWidth: 480,
            body: Text(
              graph?.blockedByIsolation == true
                  ? 'This card belongs to an isolated folder and cannot be viewed from the current scope.'
                  : 'This Knowledge Card no longer exists or was reverted.',
              style: PolyglotTypography.uiLabel(
                colors.textSecondary,
                size: 12,
                weight: FontWeight.w400,
              ),
            ),
          );
        }

        final card = graph.card;
        final folder = card.folderId != null ? foldersById[card.folderId!] : null;
        final isIsolated = isCardInIsolatedFolder(card, foldersById);
        final tagsById = widget.knowledgeService.tagsById;

        // readCardWithGraph(includeDeletedEdges: false) already strips deleted
        // edges and cross-isolation peer cards; resolve live peers only.
        final visibleEdges =
            <({KnowledgeEdge edge, KnowledgeCard peer, bool outgoing})>[];
        for (final edge in graph.edges) {
          final outgoing = edge.fromId == card.id;
          final peerId = outgoing ? edge.toId : edge.fromId;
          final peer = store.getCard(peerId);
          if (peer == null || peer.isDeleted) continue;
          visibleEdges.add((edge: edge, peer: peer, outgoing: outgoing));
        }

        return KnowledgeDialogShell(
          icon: card.isMoc ? Icons.hub_outlined : Icons.style_outlined,
          title: card.title,
          maxWidth: 560,
          maxHeight: 680,
          bodyPadding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
          body: Column(
            key: ValueKey<String>('kb-inspector-card-${card.id}'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Navigation + Badges Row
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_navHistory.isNotEmpty)
                    SettingsButton(
                      key: const ValueKey<String>('kb-inspector-back-btn'),
                      label: 'Back',
                      icon: Icons.arrow_back_rounded,
                      compact: true,
                      variant: SettingsButtonVariant.quiet,
                      onTap: _navigateBack,
                    ),
                  KnowledgeInspectorBadge(
                    key: const ValueKey<String>('kb-inspector-kind-badge'),
                    label: card.isMoc ? 'Auto-MOC' : 'Atomic',
                    accent: card.isMoc
                        ? colors.accentPrimary
                        : colors.textSecondary,
                    filled: card.isMoc,
                  ),
                  if (folder != null)
                    KnowledgeInspectorBadge(
                      label: folder.name,
                      accent: isIsolated
                          ? colors.accentSecondary
                          : colors.accentPrimary,
                    ),
                  if (isIsolated)
                    KnowledgeInspectorBadge(
                      key: const ValueKey<String>(
                        'kb-inspector-isolated-badge',
                      ),
                      label: 'Isolated',
                      icon: Icons.lock_outline_rounded,
                      accent: colors.accentSecondary,
                      filled: true,
                    ),
                  if (card.scope != defaultKnowledgeScope)
                    KnowledgeInspectorBadge(
                      label: 'scope:${card.scope}',
                      accent: colors.textMuted,
                    ),
                  if (card.userPinned)
                    KnowledgeInspectorBadge(
                      label: 'Pinned',
                      icon: Icons.lock_rounded,
                      accent: colors.accentSecondary,
                    ),
                ],
              ),
              const SizedBox(height: 12),

              // Summary Section
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: colors.borderSubtle.withValues(alpha: 0.5),
                  ),
                ),
                child: SelectableText(
                  card.summary,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12.5,
                    weight: FontWeight.w400,
                  ).copyWith(height: 1.48),
                ),
              ),

              // Verbatim Entities[]
              if (card.entities.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(
                  'VERBATIM ENTITIES',
                  style: PolyglotTypography.monoBadge(
                    colors.textMuted,
                    size: 9.5,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: [
                    for (final entity in card.entities)
                      Container(
                        key: ValueKey<String>('kb-entity-chip-$entity'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7.5,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: colors.bgCanvas,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: colors.borderSubtle.withValues(alpha: 0.65),
                          ),
                        ),
                        child: Text(
                          entity,
                          style: PolyglotTypography.monoBadge(
                            colors.textPrimary,
                            size: 10.5,
                          ),
                        ),
                      ),
                  ],
                ),
              ],

              // Canonical Topic Tags
              if (card.topicTags.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(
                  'CANONICAL TAGS',
                  style: PolyglotTypography.monoBadge(
                    colors.textMuted,
                    size: 9.5,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: [
                    for (final tagId in card.topicTags)
                      KnowledgeTagChip(
                        label: '#${displayTagLabel(tagId, tagsById)}',
                        selected: true,
                      ),
                  ],
                ),
              ],

              // Incident Typed Graph Edges
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'GRAPH LINKS (${visibleEdges.length})',
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 9.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              if (visibleEdges.isEmpty)
                Text(
                  'No linked cards in this scope yet.',
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                    weight: FontWeight.w400,
                  ),
                )
              else
                for (final entry in visibleEdges)
                  _GraphEdgeRow(
                    edge: entry.edge,
                    peer: entry.peer,
                    outgoing: entry.outgoing,
                    onTap: () => _navigateToNeighbor(
                      entry.peer.id,
                      scopeFolderId: widget.callerFolderId,
                    ),
                  ),

              // Clickable SourceAnchors
              if (card.anchors.isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(
                  'SOURCE ANCHORS (${card.anchors.length})',
                  style: PolyglotTypography.monoBadge(
                    colors.textMuted,
                    size: 9.5,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                for (var i = 0; i < card.anchors.length; i++)
                  _SourceAnchorRow(
                    index: i,
                    anchor: card.anchors[i],
                    title: resolveSourceAnchorTitle(
                      card.anchors[i],
                      knowledgeService: widget.knowledgeService,
                      sessionManager: widget.sessionManager,
                    ),
                    onTap:
                        widget.onJumpToAnchor == null ||
                            card.anchors[i].sessionId.trim() == 'manual-note'
                        ? null
                        : () {
                            final anchor = card.anchors[i];
                            final title = card.title;
                            Navigator.of(context).pop();
                            widget.onJumpToAnchor!(anchor, sourceLabel: title);
                          },
                  ),
              ],

              // Status Banner
              if (_statusMessage != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: (_statusIsError
                            ? colors.statusDanger
                            : colors.accentPrimary)
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _statusMessage!,
                    style: PolyglotTypography.uiLabel(
                      _statusIsError ? colors.statusDanger : colors.textPrimary,
                      size: 11.5,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ],
          ),
          footer: Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.end,
            children: [
              SettingsButton(
                key: const ValueKey<String>('kb-inspector-crystallize-btn'),
                label: 'Crystallize Note',
                icon: Icons.add_card_outlined,
                compact: true,
                onTap: () => unawaited(
                  _openCrystallize(defaultFolderId: card.folderId),
                ),
              ),
              SettingsButton(
                key: const ValueKey<String>('kb-inspector-distill-btn'),
                label: _distilling ? 'Distilling…' : 'Distill Session → KB',
                icon: Icons.auto_awesome_outlined,
                compact: true,
                onTap: _distilling
                    ? null
                    : () => unawaited(
                        _runDistillSession(folderId: card.folderId),
                      ),
              ),
              SettingsButton(
                key: const ValueKey<String>('kb-inspector-consolidate-btn'),
                label: 'Consolidate / Auto-MOC',
                icon: Icons.hub_outlined,
                variant: SettingsButtonVariant.primary,
                compact: true,
                onTap: () => unawaited(
                  _openConsolidate(folderId: card.folderId),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

final class _GraphEdgeRow extends StatefulWidget {
  const _GraphEdgeRow({
    required this.edge,
    required this.peer,
    required this.outgoing,
    required this.onTap,
  });

  final KnowledgeEdge edge;
  final KnowledgeCard peer;
  final bool outgoing;
  final VoidCallback onTap;

  @override
  State<_GraphEdgeRow> createState() => _GraphEdgeRowState();
}

final class _GraphEdgeRowState extends State<_GraphEdgeRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final relationLabel = edgeKindDisplayLabel(
      widget.edge.kind,
      outgoing: widget.outgoing,
    );
    final edgeColor = switch (widget.edge.kind) {
      KnowledgeEdgeKind.belongsToMoc => colors.accentPrimary,
      KnowledgeEdgeKind.supersedes => colors.accentSecondary,
      KnowledgeEdgeKind.contradicts => colors.statusDanger,
      KnowledgeEdgeKind.relatedTo => colors.textSecondary,
    };

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: ValueKey<String>('kb-edge-nav-${widget.peer.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          margin: const EdgeInsets.only(bottom: 5),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7.5),
          decoration: BoxDecoration(
            color: _hovered ? colors.bgHover : colors.bgElevated,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.5),
            ),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: edgeColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  '${widget.outgoing ? '→' : '←'} $relationLabel',
                  style: PolyglotTypography.monoBadge(edgeColor, size: 9.5),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.peer.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                widget.peer.isMoc ? 'Auto-MOC' : 'Atomic',
                style: PolyglotTypography.monoBadge(
                  colors.textMuted,
                  size: 9,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                size: 14,
                color: colors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _SourceAnchorRow extends StatefulWidget {
  const _SourceAnchorRow({
    required this.index,
    required this.anchor,
    required this.title,
    this.onTap,
  });

  final int index;
  final SourceAnchor anchor;
  final String title;
  final VoidCallback? onTap;

  @override
  State<_SourceAnchorRow> createState() => _SourceAnchorRowState();
}

final class _SourceAnchorRowState extends State<_SourceAnchorRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final entryId = widget.anchor.entryId?.trim() ?? '';
    final clickable = widget.onTap != null;

    return MouseRegion(
      cursor: clickable ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: ValueKey<String>(
          'kb-anchor-row-${widget.anchor.sessionId}-${widget.index}',
        ),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          margin: const EdgeInsets.only(bottom: 5),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: _hovered && clickable ? colors.bgHover : colors.bgElevated,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: colors.borderSubtle.withValues(alpha: 0.48),
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.link_rounded,
                size: 13.5,
                color: clickable ? colors.accentPrimary : colors.textMuted,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              if (entryId.isNotEmpty) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: colors.bgCanvas,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    '#$entryId',
                    style: PolyglotTypography.monoBadge(
                      colors.textSecondary,
                      size: 9.5,
                    ),
                  ),
                ),
              ],
              if (clickable) ...[
                const SizedBox(width: 5),
                Icon(
                  Icons.open_in_new_rounded,
                  size: 12.5,
                  color: colors.accentPrimary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

