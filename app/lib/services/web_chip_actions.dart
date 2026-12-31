import 'package:flutter/foundation.dart';

import '../infra/safe_uri.dart';

/// Execution kind for a site-contextual interactive chip quick action.
enum WebChipActionKind {
  /// Open a derived hot-path URL (e.g. PR `/files`, `/checks`, MR `/pipelines`,
  /// `docs.rs`, arXiv `/pdf`) in Polyglot's Built-in Browser (or system browser).
  openUrl,

  /// Copy a ready-to-use developer command, ticket ID, branch name, or citation.
  copyText,

  /// Insert a contextual prompt or citation into Polyglot's active Composer.
  askAgent,
}

/// Semantic icon key mapped by the UI layer (keeps Services layer UI-free).
enum WebChipActionIcon {
  open,
  diff,
  checks,
  pipelines,
  repo,
  issues,
  docs,
  pdf,
  copy,
  terminal,
  branch,
  play,
  sparkle,
  link,
  code,
  star,
  bolt,
}

/// Visual treatment for an interactive card action button (settable by YAML
/// Web Chip plugins for both the card's default buttons and individual buttons).
enum WebChipButtonVisualStyle {
  primary,
  secondary,
  filled,
  tonal,
  outlined,
  ghost,
  gradient,
}

/// Site-contextual hot-path action rendered in the single-row footer of an
/// interactive website chip card (`M4-I` Phase 2).
@immutable
final class WebChipQuickAction {
  const WebChipQuickAction({
    required this.id,
    required this.label,
    required this.kind,
    required this.icon,
    required this.payload,
    this.tooltip,
    this.buttonStyle,
    this.backgroundArgb,
    this.gradientArgbs,
    this.gradientAngleDeg,
    this.textArgb,
    this.borderArgb,
    this.borderWidth,
    this.borderRadius,
  });

  final String id;
  final String label;
  final WebChipActionKind kind;
  final WebChipActionIcon icon;

  /// Target URL for [WebChipActionKind.openUrl], text for [copyText], or
  /// composer prompt snippet for [askAgent].
  final String payload;
  final String? tooltip;

  /// Optional per-button visual overrides authored in a YAML Web Chip plugin.
  final WebChipButtonVisualStyle? buttonStyle;
  final int? backgroundArgb;
  final List<int>? gradientArgbs;
  final double? gradientAngleDeg;
  final int? textArgb;
  final int? borderArgb;
  final double? borderWidth;
  final double? borderRadius;
}

/// Pluggable contract providing site-specific hot-path actions for a URI.
abstract base class WebChipSiteActionProvider {
  const WebChipSiteActionProvider();

  String get id;
  int get priority => 50;

  /// When `true` and this provider returns non-empty actions for a URI, its
  /// buttons are prepended before the underlying built-in site actions instead
  /// of replacing them completely.
  bool get mergeWithFallbackActions => false;

  /// Optional list of host patterns (exact or `*.suffix`) used by
  /// [WebChipSiteActionsRegistry] for O(1) indexed YAML lookup at scale.
  List<String> get indexedDomains => const <String>[];

  /// Returns up to 3 concise contextual hot-path actions for [uri], or `null`
  /// if this provider does not handle [uri].
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title});

  /// Returns up to 3 concise contextual hot-path actions for [uri] assuming its
  /// host was already matched via a user-configured self-hosted preset alias.
  List<WebChipQuickAction>? actionsForAliased(Uri uri, {String? title}) => null;
}

/// Priority-ordered registry resolving per-site hot-path actions for
/// interactive website chip cards.
final class WebChipSiteActionsRegistry {
  WebChipSiteActionsRegistry({List<WebChipSiteActionProvider>? providers}) {
    _providers.addAll(
      providers ??
          const <WebChipSiteActionProvider>[
            GitHubSiteActions(),
            GitLabSiteActions(),
            BitbucketSiteActions(),
            CodebergSiteActions(),
            HuggingFaceSiteActions(),
            PubDevSiteActions(),
            NpmSiteActions(),
            PyPiSiteActions(),
            CratesSiteActions(),
            PkgGoDevSiteActions(),
            ArxivSiteActions(),
            LinearSiteActions(),
            JiraSiteActions(),
            FigmaSiteActions(),
            YouTubeSiteActions(),
            RfcSiteActions(),
            StackOverflowSiteActions(),
            WikipediaSiteActions(),
            HackerNewsSiteActions(),
            NotionSiteActions(),
            GoogleWorkspaceSiteActions(),
            MdnSiteActions(),
            FlutterDocsSiteActions(),
            RedditSiteActions(),
            XTwitterSiteActions(),
          ],
    );
    _sort();
  }

  static final WebChipSiteActionsRegistry shared = WebChipSiteActionsRegistry();

  final List<WebChipSiteActionProvider> _providers = [];
  final Map<String, List<WebChipSiteActionProvider>> _yamlExactHost = {};
  final Map<String, List<WebChipSiteActionProvider>> _yamlWildcardSuffix = {};
  final List<WebChipSiteActionProvider> _yamlGlobalProviders = [];

  List<WebChipSiteActionProvider> get providers =>
      List<WebChipSiteActionProvider>.unmodifiable(_providers);

  void register(WebChipSiteActionProvider provider) {
    _providers.removeWhere((p) => p.id == provider.id);
    _providers.add(provider);
    _sort();
    if (provider.id.startsWith('yaml:')) {
      _rebuildYamlHostIndex();
    }
  }

  void unregister(String id) {
    _providers.removeWhere((p) => p.id == id);
    if (id.startsWith('yaml:')) {
      _rebuildYamlHostIndex();
    }
  }

  void unregisterWhere(bool Function(WebChipSiteActionProvider) test) {
    _providers.removeWhere(test);
    _rebuildYamlHostIndex();
  }

  /// Atomically replaces all YAML action providers and builds an O(1) domain
  /// lookup index in one pass (avoids O(N^2) sorts when loading large suites).
  void syncYamlActionProviders(List<WebChipSiteActionProvider> yamlProviders) {
    _providers.removeWhere((p) => p.id.startsWith('yaml:'));
    _providers.addAll(yamlProviders);
    _sort();
    _rebuildYamlHostIndex();
  }

  void _rebuildYamlHostIndex() {
    _yamlExactHost.clear();
    _yamlWildcardSuffix.clear();
    _yamlGlobalProviders.clear();
    for (final provider in _providers) {
      if (!provider.id.startsWith('yaml:')) continue;
      final domains = provider.indexedDomains;
      if (domains.isEmpty) {
        _yamlGlobalProviders.add(provider);
        continue;
      }
      var addedGlobal = false;
      for (final raw in domains) {
        var norm = raw.trim().toLowerCase();
        if (norm.startsWith('www.')) norm = norm.substring(4);
        if (norm.isEmpty) continue;
        if (norm == '*') {
          if (!addedGlobal) {
            _yamlGlobalProviders.add(provider);
            addedGlobal = true;
          }
        } else if (norm.startsWith('*.')) {
          final suffix = norm.substring(2);
          if (suffix.isNotEmpty) {
            (_yamlWildcardSuffix[suffix] ??= <WebChipSiteActionProvider>[])
                .add(provider);
          }
        } else {
          (_yamlExactHost[norm] ??= <WebChipSiteActionProvider>[])
              .add(provider);
        }
      }
    }
  }

  List<WebChipSiteActionProvider> _yamlCandidatesFor(Uri uri) {
    if (_yamlExactHost.isEmpty &&
        _yamlWildcardSuffix.isEmpty &&
        _yamlGlobalProviders.isEmpty) {
      return const <WebChipSiteActionProvider>[];
    }
    final host = _normHost(uri);
    final exact = _yamlExactHost[host];
    List<WebChipSiteActionProvider>? single = exact;
    List<WebChipSiteActionProvider>? merged;

    void addBucket(List<WebChipSiteActionProvider>? bucket) {
      if (bucket == null || bucket.isEmpty) return;
      if (merged != null) {
        for (final p in bucket) {
          if (!merged!.contains(p)) merged!.add(p);
        }
        return;
      }
      if (single == null) {
        single = bucket;
      } else {
        merged = <WebChipSiteActionProvider>[...single!];
        for (final p in bucket) {
          if (!merged!.contains(p)) merged!.add(p);
        }
      }
    }

    if (host.isNotEmpty) {
      addBucket(_yamlWildcardSuffix[host]);
      var dot = host.indexOf('.');
      while (dot >= 0 && dot + 1 < host.length) {
        addBucket(_yamlWildcardSuffix[host.substring(dot + 1)]);
        dot = host.indexOf('.', dot + 1);
      }
    }
    addBucket(_yamlGlobalProviders);

    if (merged != null) {
      merged!.sort((a, b) {
        final byPrio = b.priority.compareTo(a.priority);
        return byPrio != 0 ? byPrio : a.id.compareTo(b.id);
      });
      return merged!;
    }
    return single ?? const <WebChipSiteActionProvider>[];
  }

  void _sort() {
    _providers.sort((a, b) {
      final byPrio = b.priority.compareTo(a.priority);
      return byPrio != 0 ? byPrio : a.id.compareTo(b.id);
    });
  }

  /// Resolves contextual hot-path actions for [uri].
  ///
  /// - High-priority YAML plugin providers (`id` starting with `yaml:`) are
  ///   indexed in O(1) by host/suffix and run first. When a plugin sets
  ///   `mergeWithFallbackActions == true`, its custom buttons are prepended
  ///   before the matched built-in/live actions (up to 5). Otherwise, its custom
  ///   buttons replace the defaults cleanly (up to 6).
  /// - When [presetId] matches a registered site action provider (e.g. from a
  ///   user-configured self-hosted GitLab/GitHub/Jira host alias), that provider
  ///   is tried before built-in domain matchers.
  List<WebChipQuickAction> resolve(
    Uri uri, {
    String? title,
    String? presetId,
    List<WebChipQuickAction>? liveActions,
  }) {
    final normalizedPreset = presetId?.trim().toLowerCase();

    // 1. Check O(1)-indexed YAML action providers first so user plugins can
    //    either augment or completely override both built-in and live actions.
    for (final provider in _yamlCandidatesFor(uri)) {
      List<WebChipQuickAction>? yamlMatched;
      try {
        yamlMatched = provider.actionsFor(uri, title: title);
      } on Object {
        continue;
      }
      if (yamlMatched == null || yamlMatched.isEmpty) continue;
      if (!provider.mergeWithFallbackActions) {
        return List<WebChipQuickAction>.unmodifiable(yamlMatched.take(6));
      }
      final fallback = (liveActions != null && liveActions.isNotEmpty)
          ? liveActions
          : _resolveBuiltIn(
              uri,
              title: title,
              normalizedPreset: normalizedPreset,
            );
      final seen = <String>{for (final a in yamlMatched) a.id};
      final merged = <WebChipQuickAction>[
        ...yamlMatched,
        for (final a in fallback)
          if (seen.add(a.id)) a,
      ];
      return List<WebChipQuickAction>.unmodifiable(merged.take(5));
    }

    if (liveActions != null && liveActions.isNotEmpty) {
      return List<WebChipQuickAction>.unmodifiable(liveActions.take(3));
    }

    return _resolveBuiltIn(
      uri,
      title: title,
      normalizedPreset: normalizedPreset,
    );
  }

  List<WebChipQuickAction> _resolveBuiltIn(
    Uri uri, {
    String? title,
    String? normalizedPreset,
  }) {
    if (normalizedPreset != null && normalizedPreset.isNotEmpty) {
      for (final provider in _providers) {
        if (provider.id.startsWith('yaml:')) continue;
        if (provider.id == normalizedPreset) {
          try {
            final matched = provider.actionsForAliased(uri, title: title);
            if (matched != null && matched.isNotEmpty) {
              return List<WebChipQuickAction>.unmodifiable(matched.take(3));
            }
          } on Object {
            // Fall through to generic actions on malformed URI segments.
          }
          break;
        }
      }
    }
    for (final provider in _providers) {
      if (provider.id.startsWith('yaml:')) continue;
      List<WebChipQuickAction>? matched;
      try {
        matched = provider.actionsFor(uri, title: title);
      } on Object {
        continue;
      }
      if (matched != null && matched.isNotEmpty) {
        return List<WebChipQuickAction>.unmodifiable(matched.take(3));
      }
    }
    final cleanTitle = (title != null && title.trim().isNotEmpty)
        ? title.trim()
        : uri.host;
    return List<WebChipQuickAction>.unmodifiable(<WebChipQuickAction>[
      WebChipQuickAction(
        id: 'copy_md',
        label: 'Copy MD',
        tooltip: 'Copy Markdown link',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: '[$cleanTitle]($uri)',
      ),
      WebChipQuickAction(
        id: 'ask_agent',
        label: 'Ask Agent',
        tooltip: 'Insert link into active composer',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: '[$cleanTitle]($uri) ',
      ),
    ]);
  }
}

String _normHost(Uri uri) =>
    uri.host.trim().toLowerCase().replaceFirst(RegExp(r'^www\.'), '');

String _originOf(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if ((scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty) {
    return uri.origin;
  }
  return '${uri.scheme}://${uri.host}';
}

List<String> _segs(Uri uri) =>
    safeUriPathSegments(uri).where((s) => s.isNotEmpty).toList(growable: false);

bool _isDigits(String s) => s.isNotEmpty && RegExp(r'^\d+$').hasMatch(s);

/// GitHub hot paths: PR Files/Checks/Checkout, Repo PRs/Actions/Issues,
/// Issue Repo/PRs/Ask, Blob Blame/History/Raw.
final class GitHubSiteActions extends WebChipSiteActionProvider {
  const GitHubSiteActions();

  @override
  String get id => 'github';
  @override
  int get priority => 80;

  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'github.com') return null;
    return _buildActions(uri, title: title);
  }

  @override
  List<WebChipQuickAction>? actionsForAliased(Uri uri, {String? title}) =>
      _buildActions(uri, title: title);

  List<WebChipQuickAction>? _buildActions(Uri uri, {String? title}) {
    final host = _normHost(uri);
    final segs = _segs(uri);
    if (segs.length < 2) return null;
    final isDotCom = host == 'github.com';
    final base = '${_originOf(uri)}/${segs[0]}/${segs[1]}';

    // Pull Request
    if (segs.length >= 4 && segs[2] == 'pull' && _isDigits(segs[3])) {
      final pr = segs[3];
      final checkoutCmd = isDotCom
          ? 'gh pr checkout $pr'
          : 'gh pr checkout $base/pull/$pr';
      return [
        WebChipQuickAction(
          id: 'gh_pr_files',
          label: 'Files',
          tooltip: 'Open PR #$pr changed files diff',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.diff,
          payload: '$base/pull/$pr/files',
        ),
        WebChipQuickAction(
          id: 'gh_pr_checks',
          label: 'Checks',
          tooltip: 'Open PR #$pr CI pipelines & checks',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.checks,
          payload: '$base/pull/$pr/checks',
        ),
        WebChipQuickAction(
          id: 'gh_pr_checkout',
          label: 'Checkout',
          tooltip: 'Copy `$checkoutCmd`',
          kind: WebChipActionKind.copyText,
          icon: WebChipActionIcon.terminal,
          payload: checkoutCmd,
        ),
      ];
    }

    // Issue
    if (segs.length >= 4 && segs[2] == 'issues' && _isDigits(segs[3])) {
      final num = segs[3];
      return [
        WebChipQuickAction(
          id: 'gh_issue_repo',
          label: 'Repo',
          tooltip: 'Open repository overview',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.repo,
          payload: base,
        ),
        WebChipQuickAction(
          id: 'gh_issue_prs',
          label: 'PRs',
          tooltip: 'View open pull requests',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.diff,
          payload: '$base/pulls',
        ),
        WebChipQuickAction(
          id: 'gh_issue_ask',
          label: 'Ask Agent',
          tooltip: 'Ask agent to analyze issue #$num',
          kind: WebChipActionKind.askAgent,
          icon: WebChipActionIcon.sparkle,
          payload: 'Investigate GitHub issue [${segs[0]}/${segs[1]}#$num]($uri) ',
        ),
      ];
    }

    // Blob file
    if (segs.length >= 5 && segs[2] == 'blob') {
      final rest = segs.sublist(3).join('/');
      return [
        WebChipQuickAction(
          id: 'gh_blob_blame',
          label: 'Blame',
          tooltip: 'Open git blame view',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.branch,
          payload: '$base/blame/$rest',
        ),
        WebChipQuickAction(
          id: 'gh_blob_history',
          label: 'History',
          tooltip: 'Open commit history for this file',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.checks,
          payload: '$base/commits/$rest',
        ),
        WebChipQuickAction(
          id: 'gh_blob_raw',
          label: 'Raw',
          tooltip: 'Open raw file contents',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.docs,
          payload: isDotCom
              ? 'https://raw.githubusercontent.com/${segs[0]}/${segs[1]}/$rest'
              : '$base/raw/$rest',
        ),
      ];
    }

    // Actions / Workflows
    if (segs.length >= 3 && segs[2] == 'actions') {
      return [
        WebChipQuickAction(
          id: 'gh_act_prs',
          label: 'PRs',
          tooltip: 'Open pull requests',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.diff,
          payload: '$base/pulls',
        ),
        WebChipQuickAction(
          id: 'gh_act_repo',
          label: 'Repo',
          tooltip: 'Open repository code',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.repo,
          payload: base,
        ),
        WebChipQuickAction(
          id: 'gh_act_ask',
          label: 'Debug CI',
          tooltip: 'Ask agent to investigate this CI run',
          kind: WebChipActionKind.askAgent,
          icon: WebChipActionIcon.sparkle,
          payload: 'Investigate CI failure in [$uri]($uri) ',
        ),
      ];
    }

    // Repo root or other sub-pages
    return [
      WebChipQuickAction(
        id: 'gh_repo_prs',
        label: 'PRs',
        tooltip: 'Open pull requests',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.diff,
        payload: '$base/pulls',
      ),
      WebChipQuickAction(
        id: 'gh_repo_actions',
        label: 'Actions',
        tooltip: 'Open GitHub Actions CI pipelines',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.pipelines,
        payload: '$base/actions',
      ),
      WebChipQuickAction(
        id: 'gh_repo_clone',
        label: 'Clone',
        tooltip: 'Copy `git clone $base.git`',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.terminal,
        payload: 'git clone $base.git',
      ),
    ];
  }
}

/// GitLab hot paths: MR Diffs/Pipelines/Project, Project MRs/Pipelines/Issues.
final class GitLabSiteActions extends WebChipSiteActionProvider {
  const GitLabSiteActions();

  @override
  String get id => 'gitlab';
  @override
  int get priority => 80;

  static const Set<String> _legacySections = <String>{
    'merge_requests',
    'issues',
    'commit',
    'blob',
    'tree',
    'pipelines',
  };

  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    if (host != 'gitlab.com' && !host.startsWith('gitlab.')) {
      return null;
    }
    return _buildActions(uri, title: title);
  }

  @override
  List<WebChipQuickAction>? actionsForAliased(Uri uri, {String? title}) =>
      _buildActions(uri, title: title);

  List<WebChipQuickAction>? _buildActions(Uri uri, {String? title}) {
    final segs = _segs(uri);
    if (segs.length < 2) return null;

    final dashIdx = segs.indexOf('-');
    late final List<String> projectSegs;
    String? section;
    String? target;
    if (dashIdx >= 2) {
      projectSegs = segs.sublist(0, dashIdx);
      if (dashIdx + 1 < segs.length) section = segs[dashIdx + 1];
      if (dashIdx + 2 < segs.length) target = segs[dashIdx + 2];
    } else {
      var legacyIdx = -1;
      for (var i = 2; i < segs.length; i++) {
        if (_legacySections.contains(segs[i])) {
          legacyIdx = i;
          break;
        }
      }
      if (legacyIdx >= 2) {
        projectSegs = segs.sublist(0, legacyIdx);
        section = segs[legacyIdx];
        if (legacyIdx + 1 < segs.length) target = segs[legacyIdx + 1];
      } else {
        projectSegs = segs;
      }
    }
    final base = '${_originOf(uri)}/${projectSegs.join('/')}';

    if (section == 'merge_requests' && target != null && _isDigits(target)) {
      final mr = target;
      return [
        WebChipQuickAction(
          id: 'gl_mr_diffs',
          label: 'Diffs',
          tooltip: 'Open MR !$mr changes diff',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.diff,
          payload: '$base/-/merge_requests/$mr/diffs',
        ),
        WebChipQuickAction(
          id: 'gl_mr_pipelines',
          label: 'Pipelines',
          tooltip: 'Open MR !$mr CI/CD pipelines',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.pipelines,
          payload: '$base/-/merge_requests/$mr/pipelines',
        ),
        WebChipQuickAction(
          id: 'gl_mr_project',
          label: 'Project',
          tooltip: 'Open GitLab project root',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.repo,
          payload: base,
        ),
      ];
    }

    return [
      WebChipQuickAction(
        id: 'gl_mrs',
        label: 'MRs',
        tooltip: 'Open Merge Requests',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.diff,
        payload: '$base/-/merge_requests',
      ),
      WebChipQuickAction(
        id: 'gl_pipelines',
        label: 'Pipelines',
        tooltip: 'Open CI/CD Pipelines',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.pipelines,
        payload: '$base/-/pipelines',
      ),
      WebChipQuickAction(
        id: 'gl_issues',
        label: 'Issues',
        tooltip: 'Open project issues',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.issues,
        payload: '$base/-/issues',
      ),
    ];
  }
}

final class BitbucketSiteActions extends WebChipSiteActionProvider {
  const BitbucketSiteActions();
  @override
  String get id => 'bitbucket';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'bitbucket.org') return null;
    return _buildActions(uri, title: title);
  }

  @override
  List<WebChipQuickAction>? actionsForAliased(Uri uri, {String? title}) =>
      _buildActions(uri, title: title);

  List<WebChipQuickAction>? _buildActions(Uri uri, {String? title}) {
    final segs = _segs(uri);
    if (segs.length < 2) return null;
    final origin = _originOf(uri);

    // Bitbucket Server / Data Center: /projects/<KEY>/repos/<slug>/...
    final isServer =
        segs.length >= 4 && segs[0] == 'projects' && segs[2] == 'repos';
    final base = isServer
        ? '$origin/projects/${segs[1]}/repos/${segs[3]}'
        : '$origin/${segs[0]}/${segs[1]}';
    final sectionIdx = isServer ? 4 : 2;
    if (segs.length >= sectionIdx + 2 &&
        segs[sectionIdx] == 'pull-requests' &&
        _isDigits(segs[sectionIdx + 1])) {
      return [
        WebChipQuickAction(
          id: 'bb_pr_diff',
          label: 'Diff',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.diff,
          payload: '$base/pull-requests/${segs[sectionIdx + 1]}/diff',
        ),
        WebChipQuickAction(
          id: 'bb_pipes',
          label: 'Pipelines',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.pipelines,
          payload: '$base/pipelines',
        ),
        WebChipQuickAction(
          id: 'bb_repo',
          label: 'Repo',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.repo,
          payload: base,
        ),
      ];
    }
    return [
      WebChipQuickAction(
        id: 'bb_prs',
        label: 'PRs',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.diff,
        payload: '$base/pull-requests',
      ),
      WebChipQuickAction(
        id: 'bb_pipes',
        label: 'Pipelines',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.pipelines,
        payload: '$base/pipelines',
      ),
      WebChipQuickAction(
        id: 'bb_commits',
        label: 'Commits',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.branch,
        payload: '$base/commits',
      ),
    ];
  }
}

final class CodebergSiteActions extends WebChipSiteActionProvider {
  const CodebergSiteActions();
  @override
  String get id => 'codeberg';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'codeberg.org') return null;
    return _buildActions(uri, title: title);
  }

  @override
  List<WebChipQuickAction>? actionsForAliased(Uri uri, {String? title}) =>
      _buildActions(uri, title: title);

  List<WebChipQuickAction>? _buildActions(Uri uri, {String? title}) {
    final segs = _segs(uri);
    if (segs.length < 2) return null;
    final base = '${_originOf(uri)}/${segs[0]}/${segs[1]}';
    return [
      WebChipQuickAction(
        id: 'cb_prs',
        label: 'PRs',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.diff,
        payload: '$base/pulls',
      ),
      WebChipQuickAction(
        id: 'cb_actions',
        label: 'Actions',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.pipelines,
        payload: '$base/actions',
      ),
      WebChipQuickAction(
        id: 'cb_issues',
        label: 'Issues',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.issues,
        payload: '$base/issues',
      ),
    ];
  }
}

final class HuggingFaceSiteActions extends WebChipSiteActionProvider {
  const HuggingFaceSiteActions();
  @override
  String get id => 'huggingface';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    if (host != 'huggingface.co' && host != 'hf.co') return null;
    final segs = _segs(uri);
    if (segs.length < 2) return null;
    final isTyped = segs[0] == 'datasets' || segs[0] == 'spaces';
    final repoId = isTyped && segs.length >= 3
        ? '${segs[1]}/${segs[2]}'
        : '${segs[0]}/${segs[1]}';
    final base = isTyped && segs.length >= 3
        ? 'https://huggingface.co/${segs[0]}/${segs[1]}/${segs[2]}'
        : 'https://huggingface.co/${segs[0]}/${segs[1]}';
    return [
      WebChipQuickAction(
        id: 'hf_files',
        label: 'Files',
        tooltip: 'Browse model/dataset files',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.docs,
        payload: '$base/tree/main',
      ),
      WebChipQuickAction(
        id: 'hf_copy_id',
        label: 'Copy ID',
        tooltip: 'Copy `$repoId`',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: repoId,
      ),
      WebChipQuickAction(
        id: 'hf_ask',
        label: 'Ask Agent',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Inspect Hugging Face [$repoId]($uri) ',
      ),
    ];
  }
}

final class PubDevSiteActions extends WebChipSiteActionProvider {
  const PubDevSiteActions();
  @override
  String get id => 'pub_dev';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'pub.dev') return null;
    final segs = _segs(uri);
    if (segs.length < 2 || segs[0] != 'packages') return null;
    final pkg = segs[1];
    return [
      WebChipQuickAction(
        id: 'pub_add',
        label: 'pub add',
        tooltip: 'Copy `flutter pub add $pkg`',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.terminal,
        payload: 'flutter pub add $pkg',
      ),
      WebChipQuickAction(
        id: 'pub_changelog',
        label: 'Changelog',
        tooltip: 'Open $pkg changelog',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.docs,
        payload: 'https://pub.dev/packages/$pkg/changelog',
      ),
      WebChipQuickAction(
        id: 'pub_docs',
        label: 'API Docs',
        tooltip: 'Open Dartdoc reference',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.repo,
        payload: 'https://pub.dev/documentation/$pkg/latest/',
      ),
    ];
  }
}

final class NpmSiteActions extends WebChipSiteActionProvider {
  const NpmSiteActions();
  @override
  String get id => 'npm';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'npmjs.com') return null;
    final segs = _segs(uri);
    if (segs.length < 2 || segs[0] != 'package') return null;
    final pkg = segs[1].startsWith('@') && segs.length >= 3
        ? '${segs[1]}/${segs[2]}'
        : segs[1];
    return [
      WebChipQuickAction(
        id: 'npm_install',
        label: 'npm i',
        tooltip: 'Copy `npm install $pkg`',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.terminal,
        payload: 'npm install $pkg',
      ),
      WebChipQuickAction(
        id: 'npm_versions',
        label: 'Versions',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.branch,
        payload: 'https://www.npmjs.com/package/$pkg?activeTab=versions',
      ),
      WebChipQuickAction(
        id: 'npm_deps',
        label: 'Deps',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.docs,
        payload: 'https://www.npmjs.com/package/$pkg?activeTab=dependencies',
      ),
    ];
  }
}

final class PyPiSiteActions extends WebChipSiteActionProvider {
  const PyPiSiteActions();
  @override
  String get id => 'pypi';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'pypi.org') return null;
    final segs = _segs(uri);
    if (segs.length < 2 || segs[0] != 'project') return null;
    final pkg = segs[1];
    return [
      WebChipQuickAction(
        id: 'pypi_pip',
        label: 'pip install',
        tooltip: 'Copy `pip install $pkg`',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.terminal,
        payload: 'pip install $pkg',
      ),
      WebChipQuickAction(
        id: 'pypi_history',
        label: 'Releases',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.branch,
        payload: 'https://pypi.org/project/$pkg/#history',
      ),
      WebChipQuickAction(
        id: 'pypi_files',
        label: 'Files',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.docs,
        payload: 'https://pypi.org/project/$pkg/#files',
      ),
    ];
  }
}

final class CratesSiteActions extends WebChipSiteActionProvider {
  const CratesSiteActions();
  @override
  String get id => 'crates';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    String? crate;
    if (host == 'crates.io') {
      final segs = _segs(uri);
      if (segs.length >= 2 && segs[0] == 'crates') crate = segs[1];
    } else if (host == 'docs.rs') {
      final segs = _segs(uri);
      if (segs.isNotEmpty) crate = segs[0];
    }
    if (crate == null) return null;
    return [
      WebChipQuickAction(
        id: 'cargo_add',
        label: 'cargo add',
        tooltip: 'Copy `cargo add $crate`',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.terminal,
        payload: 'cargo add $crate',
      ),
      WebChipQuickAction(
        id: 'crates_docs',
        label: 'docs.rs',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.docs,
        payload: 'https://docs.rs/$crate',
      ),
      WebChipQuickAction(
        id: 'crates_versions',
        label: 'Versions',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.branch,
        payload: 'https://crates.io/crates/$crate/versions',
      ),
    ];
  }
}

final class PkgGoDevSiteActions extends WebChipSiteActionProvider {
  const PkgGoDevSiteActions();
  @override
  String get id => 'pkg_go_dev';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'pkg.go.dev') return null;
    final mod = _segs(uri).join('/');
    if (mod.isEmpty) return null;
    return [
      WebChipQuickAction(
        id: 'go_get',
        label: 'go get',
        tooltip: 'Copy `go get $mod`',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.terminal,
        payload: 'go get $mod',
      ),
      WebChipQuickAction(
        id: 'go_versions',
        label: 'Versions',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.branch,
        payload: 'https://pkg.go.dev/$mod?tab=versions',
      ),
    ];
  }
}

final class ArxivSiteActions extends WebChipSiteActionProvider {
  const ArxivSiteActions();
  @override
  String get id => 'arxiv';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'arxiv.org') return null;
    final segs = _segs(uri);
    if (segs.length < 2) return null;
    final paperId = segs[1].replaceFirst(RegExp(r'\.pdf$'), '');
    return [
      WebChipQuickAction(
        id: 'arxiv_pdf',
        label: 'PDF',
        tooltip: 'Open arXiv PDF',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.pdf,
        payload: 'https://arxiv.org/pdf/$paperId',
      ),
      WebChipQuickAction(
        id: 'arxiv_html',
        label: 'HTML',
        tooltip: 'Open HTML reader version',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.docs,
        payload: 'https://arxiv.org/html/$paperId',
      ),
      WebChipQuickAction(
        id: 'arxiv_cite',
        label: 'Copy Cite',
        tooltip: 'Copy arXiv citation ID',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: 'arXiv:$paperId (${title ?? uri.toString()})',
      ),
    ];
  }
}

final class LinearSiteActions extends WebChipSiteActionProvider {
  const LinearSiteActions();
  @override
  String get id => 'linear';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'linear.app') return null;
    final segs = _segs(uri);
    final idx = segs.indexOf('issue');
    if (idx < 0 || idx + 1 >= segs.length) return null;
    final ticket = segs[idx + 1].toUpperCase();
    final slug = idx + 2 < segs.length ? segs[idx + 2] : '';
    final branch = slug.isNotEmpty
        ? 'feat/${ticket.toLowerCase()}-$slug'
        : 'feat/${ticket.toLowerCase()}';
    return [
      WebChipQuickAction(
        id: 'linear_copy_id',
        label: ticket,
        tooltip: 'Copy ticket ID `$ticket`',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: ticket,
      ),
      WebChipQuickAction(
        id: 'linear_branch',
        label: 'Branch',
        tooltip: 'Copy git branch `$branch`',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.branch,
        payload: branch,
      ),
      WebChipQuickAction(
        id: 'linear_ask',
        label: 'Ask Agent',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Implement Linear ticket [$ticket]($uri) ',
      ),
    ];
  }
}

final class JiraSiteActions extends WebChipSiteActionProvider {
  const JiraSiteActions();
  @override
  String get id => 'jira';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    if (!host.endsWith('.atlassian.net') && !host.startsWith('jira.')) {
      return null;
    }
    return _buildActions(uri, title: title);
  }

  @override
  List<WebChipQuickAction>? actionsForAliased(Uri uri, {String? title}) =>
      _buildActions(uri, title: title);

  List<WebChipQuickAction>? _buildActions(Uri uri, {String? title}) {
    final segs = _segs(uri);
    final idx = segs.indexOf('browse');
    String? key;
    if (idx >= 0 && idx + 1 < segs.length) {
      key = segs[idx + 1].toUpperCase();
    } else {
      key = safeUriQueryParameters(uri)['selectedIssue']?.toUpperCase();
    }
    if (key == null || !RegExp(r'^[A-Z][A-Z0-9]+-\d+$').hasMatch(key)) {
      return null;
    }
    return [
      WebChipQuickAction(
        id: 'jira_copy_key',
        label: key,
        tooltip: 'Copy Jira key `$key`',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: key,
      ),
      WebChipQuickAction(
        id: 'jira_branch',
        label: 'Branch',
        tooltip: 'Copy `feat/${key.toLowerCase()}`',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.branch,
        payload: 'feat/${key.toLowerCase()}',
      ),
      WebChipQuickAction(
        id: 'jira_ask',
        label: 'Ask Agent',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Work on Jira ticket [$key]($uri) ',
      ),
    ];
  }
}

final class FigmaSiteActions extends WebChipSiteActionProvider {
  const FigmaSiteActions();
  @override
  String get id => 'figma';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'figma.com') return null;
    final segs = _segs(uri);
    if (segs.length < 2) return null;
    final nodeId = safeUriQueryParameters(uri)['node-id'];
    final protoUrl = segs[0] == 'design' || segs[0] == 'file'
        ? uri.replace(pathSegments: ['proto', ...segs.skip(1)]).toString()
        : null;
    return [
      if (protoUrl != null)
        WebChipQuickAction(
          id: 'figma_proto',
          label: 'Present',
          tooltip: 'Open interactive prototype view',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.play,
          payload: protoUrl,
        ),
      if (nodeId != null && nodeId.isNotEmpty)
        WebChipQuickAction(
          id: 'figma_node',
          label: 'Node ID',
          tooltip: 'Copy Figma node-id `$nodeId`',
          kind: WebChipActionKind.copyText,
          icon: WebChipActionIcon.copy,
          payload: nodeId,
        ),
      WebChipQuickAction(
        id: 'figma_ask',
        label: 'Implement',
        tooltip: 'Ask agent to implement this Figma frame',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Implement this Figma design: [$uri]($uri) ',
      ),
    ];
  }
}

final class YouTubeSiteActions extends WebChipSiteActionProvider {
  const YouTubeSiteActions();
  @override
  String get id => 'youtube';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    if (host != 'youtube.com' && host != 'youtu.be') return null;
    return [
      WebChipQuickAction(
        id: 'yt_summarize',
        label: 'Summarize',
        tooltip: 'Ask agent to summarize this video',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Summarize this YouTube video: [$uri]($uri) ',
      ),
      WebChipQuickAction(
        id: 'yt_copy_md',
        label: 'Copy MD',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: '[${title ?? 'YouTube Video'}]($uri)',
      ),
    ];
  }
}

final class RfcSiteActions extends WebChipSiteActionProvider {
  const RfcSiteActions();
  @override
  String get id => 'rfc';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    if (host != 'datatracker.ietf.org' && host != 'rfc-editor.org') return null;
    final match = RegExp(r'rfc(\d+)', caseSensitive: false).firstMatch(uri.path);
    if (match == null) return null;
    final num = match.group(1)!;
    return [
      WebChipQuickAction(
        id: 'rfc_txt',
        label: 'Plain Text',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.docs,
        payload: 'https://www.rfc-editor.org/rfc/rfc$num.txt',
      ),
      WebChipQuickAction(
        id: 'rfc_copy',
        label: 'RFC $num',
        tooltip: 'Copy `RFC $num`',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: 'RFC $num',
      ),
    ];
  }
}

final class StackOverflowSiteActions extends WebChipSiteActionProvider {
  const StackOverflowSiteActions();
  @override
  String get id => 'stackoverflow';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    if (host != 'stackoverflow.com' && !host.endsWith('.stackexchange.com')) {
      return null;
    }
    final segs = _segs(uri);
    final qId = segs.length >= 2 && segs[0] == 'questions' && _isDigits(segs[1])
        ? segs[1]
        : null;
    return [
      if (qId != null)
        WebChipQuickAction(
          id: 'so_answers',
          label: 'Answers',
          tooltip: 'Jump straight to answers for Q#$qId',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.checks,
          payload: 'https://$host/questions/$qId#answers',
        ),
      WebChipQuickAction(
        id: 'so_ask',
        label: 'Ask Agent',
        tooltip: 'Ask agent to summarize the accepted solution',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Summarize the best solution from [$uri]($uri) ',
      ),
      WebChipQuickAction(
        id: 'so_copy_md',
        label: 'Copy MD',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: '[${title ?? (qId != null ? 'SO #$qId' : 'Stack Overflow')}]($uri)',
      ),
    ];
  }
}

final class WikipediaSiteActions extends WebChipSiteActionProvider {
  const WikipediaSiteActions();
  @override
  String get id => 'wikipedia';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    if (!host.endsWith('.wikipedia.org')) return null;
    final segs = _segs(uri);
    final article = segs.length >= 2 && segs[0] == 'wiki' ? segs[1] : null;
    return [
      if (article != null)
        WebChipQuickAction(
          id: 'wiki_history',
          label: 'History',
          tooltip: 'Open revision history',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.checks,
          payload: 'https://$host/w/index.php?title=$article&action=history',
        ),
      WebChipQuickAction(
        id: 'wiki_cite',
        label: 'Copy Cite',
        tooltip: 'Copy Wikipedia Markdown citation',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: '[${title ?? article?.replaceAll('_', ' ') ?? 'Wikipedia'}]($uri)',
      ),
      WebChipQuickAction(
        id: 'wiki_ask',
        label: 'Summarize',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Summarize Wikipedia article [$uri]($uri) ',
      ),
    ];
  }
}

final class HackerNewsSiteActions extends WebChipSiteActionProvider {
  const HackerNewsSiteActions();
  @override
  String get id => 'hackernews';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'news.ycombinator.com') return null;
    return [
      WebChipQuickAction(
        id: 'hn_ask',
        label: 'Summarize',
        tooltip: 'Ask agent to distill HN thread takeaways',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Summarize key takeaways from this HN discussion: [$uri]($uri) ',
      ),
      WebChipQuickAction(
        id: 'hn_copy_md',
        label: 'Copy MD',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: '[${title ?? 'Hacker News'}]($uri)',
      ),
    ];
  }
}

final class NotionSiteActions extends WebChipSiteActionProvider {
  const NotionSiteActions();
  @override
  String get id => 'notion';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    if (host != 'notion.so' && host != 'notion.com' && !host.endsWith('.notion.site')) {
      return null;
    }
    return [
      WebChipQuickAction(
        id: 'notion_ask',
        label: 'Summarize',
        tooltip: 'Ask agent to read & summarize this Notion page',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Summarize Notion doc [$uri]($uri) ',
      ),
      WebChipQuickAction(
        id: 'notion_copy_md',
        label: 'Copy MD',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: '[${title ?? 'Notion Doc'}]($uri)',
      ),
    ];
  }
}

final class GoogleWorkspaceSiteActions extends WebChipSiteActionProvider {
  const GoogleWorkspaceSiteActions();
  @override
  String get id => 'google_workspace';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    if (host != 'docs.google.com' && host != 'drive.google.com') return null;
    final segs = _segs(uri);
    String? exportPdfUrl;
    if (host == 'docs.google.com' &&
        segs.length >= 3 &&
        (segs[0] == 'document' || segs[0] == 'spreadsheets' || segs[0] == 'presentation') &&
        segs[1] == 'd') {
      exportPdfUrl = 'https://docs.google.com/${segs[0]}/d/${segs[2]}/export?format=pdf';
    }
    return [
      if (exportPdfUrl != null)
        WebChipQuickAction(
          id: 'gws_pdf',
          label: 'Export PDF',
          tooltip: 'Open/download PDF export',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.pdf,
          payload: exportPdfUrl,
        ),
      WebChipQuickAction(
        id: 'gws_copy_md',
        label: 'Copy MD',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: '[${title ?? 'Google Doc'}]($uri)',
      ),
      WebChipQuickAction(
        id: 'gws_ask',
        label: 'Ask Agent',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Review Google Workspace doc [$uri]($uri) ',
      ),
    ];
  }
}

final class MdnSiteActions extends WebChipSiteActionProvider {
  const MdnSiteActions();
  @override
  String get id => 'mdn';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'developer.mozilla.org') return null;
    final base = uri.removeFragment().toString();
    return [
      WebChipQuickAction(
        id: 'mdn_compat',
        label: 'Compat',
        tooltip: 'Jump to Browser Compatibility table',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.checks,
        payload: '$base#browser_compatibility',
      ),
      WebChipQuickAction(
        id: 'mdn_specs',
        label: 'Specs',
        tooltip: 'Jump to Specifications section',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.docs,
        payload: '$base#specifications',
      ),
      WebChipQuickAction(
        id: 'mdn_ask',
        label: 'Ask Agent',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Explain MDN reference [$uri]($uri) with a concise example ',
      ),
    ];
  }
}

final class FlutterDocsSiteActions extends WebChipSiteActionProvider {
  const FlutterDocsSiteActions();
  @override
  String get id => 'flutter_docs';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    if (!host.endsWith('flutter.dev') && !host.endsWith('dart.dev')) return null;
    return [
      WebChipQuickAction(
        id: 'flutter_ask',
        label: 'Ask Agent',
        tooltip: 'Ask agent to apply this Flutter/Dart doc',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Use this Flutter/Dart doc as reference: [$uri]($uri) ',
      ),
      WebChipQuickAction(
        id: 'flutter_copy_md',
        label: 'Copy MD',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: '[${title ?? 'Flutter Docs'}]($uri)',
      ),
    ];
  }
}

final class RedditSiteActions extends WebChipSiteActionProvider {
  const RedditSiteActions();
  @override
  String get id => 'reddit';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    if (_normHost(uri) != 'reddit.com') return null;
    final oldUrl = uri.replace(host: 'old.reddit.com').toString();
    return [
      WebChipQuickAction(
        id: 'reddit_old',
        label: 'Old Reddit',
        tooltip: 'Open compact classic Reddit view',
        kind: WebChipActionKind.openUrl,
        icon: WebChipActionIcon.docs,
        payload: oldUrl,
      ),
      WebChipQuickAction(
        id: 'reddit_ask',
        label: 'Summarize',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Summarize this Reddit thread: [$uri]($uri) ',
      ),
    ];
  }
}

final class XTwitterSiteActions extends WebChipSiteActionProvider {
  const XTwitterSiteActions();
  @override
  String get id => 'x_twitter';
  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    if (host != 'x.com' && host != 'twitter.com') return null;
    final segs = _segs(uri);
    final handle = segs.isNotEmpty ? '@${segs[0]}' : null;
    return [
      if (handle != null)
        WebChipQuickAction(
          id: 'x_handle',
          label: handle,
          tooltip: 'Copy handle `$handle`',
          kind: WebChipActionKind.copyText,
          icon: WebChipActionIcon.copy,
          payload: handle,
        ),
      WebChipQuickAction(
        id: 'x_ask',
        label: 'Summarize',
        kind: WebChipActionKind.askAgent,
        icon: WebChipActionIcon.sparkle,
        payload: 'Summarize this post: [$uri]($uri) ',
      ),
      WebChipQuickAction(
        id: 'x_copy_md',
        label: 'Copy MD',
        kind: WebChipActionKind.copyText,
        icon: WebChipActionIcon.copy,
        payload: '[${title ?? handle ?? 'X Post'}]($uri)',
      ),
    ];
  }
}
