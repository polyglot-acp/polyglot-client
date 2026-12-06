import 'package:flutter/foundation.dart';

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
  });

  final String id;
  final String label;
  final WebChipActionKind kind;
  final WebChipActionIcon icon;

  /// Target URL for [WebChipActionKind.openUrl], text for [copyText], or
  /// composer prompt snippet for [askAgent].
  final String payload;
  final String? tooltip;
}

/// Pluggable contract providing site-specific hot-path actions for a URI.
abstract base class WebChipSiteActionProvider {
  const WebChipSiteActionProvider();

  String get id;
  int get priority => 50;

  /// Returns up to 3 concise contextual hot-path actions for [uri], or `null`
  /// if this provider does not handle [uri].
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title});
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
          ],
    );
    _sort();
  }

  static final WebChipSiteActionsRegistry shared = WebChipSiteActionsRegistry();

  final List<WebChipSiteActionProvider> _providers = [];

  List<WebChipSiteActionProvider> get providers =>
      List<WebChipSiteActionProvider>.unmodifiable(_providers);

  void register(WebChipSiteActionProvider provider) {
    _providers.removeWhere((p) => p.id == provider.id);
    _providers.add(provider);
    _sort();
  }

  void _sort() {
    _providers.sort((a, b) {
      final byPrio = b.priority.compareTo(a.priority);
      return byPrio != 0 ? byPrio : a.id.compareTo(b.id);
    });
  }

  /// Resolves up to 3 concise contextual hot-path actions for [uri].
  List<WebChipQuickAction> resolve(Uri uri, {String? title}) {
    for (final provider in _providers) {
      final matched = provider.actionsFor(uri, title: title);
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

List<String> _segs(Uri uri) =>
    uri.pathSegments.where((s) => s.isNotEmpty).toList(growable: false);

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
    final segs = _segs(uri);
    if (segs.length < 2) return null;
    final base = 'https://github.com/${segs[0]}/${segs[1]}';

    // Pull Request
    if (segs.length >= 4 && segs[2] == 'pull' && _isDigits(segs[3])) {
      final pr = segs[3];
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
          tooltip: 'Copy `gh pr checkout $pr`',
          kind: WebChipActionKind.copyText,
          icon: WebChipActionIcon.terminal,
          payload: 'gh pr checkout $pr',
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
          payload: 'https://raw.githubusercontent.com/${segs[0]}/${segs[1]}/$rest',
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

  @override
  List<WebChipQuickAction>? actionsFor(Uri uri, {String? title}) {
    final host = _normHost(uri);
    if (host != 'gitlab.com' && !host.startsWith('gitlab.')) return null;
    final segs = _segs(uri);
    if (segs.length < 2) return null;

    final dashIdx = segs.indexOf('-');
    final projectSegs = dashIdx >= 2 ? segs.sublist(0, dashIdx) : segs.take(2).toList();
    final base = '${uri.scheme}://${uri.host}/${projectSegs.join('/')}';

    if (dashIdx >= 2 &&
        dashIdx + 2 < segs.length &&
        segs[dashIdx + 1] == 'merge_requests' &&
        _isDigits(segs[dashIdx + 2])) {
      final mr = segs[dashIdx + 2];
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
    final segs = _segs(uri);
    if (segs.length < 2) return null;
    final base = 'https://bitbucket.org/${segs[0]}/${segs[1]}';
    if (segs.length >= 4 && segs[2] == 'pull-requests' && _isDigits(segs[3])) {
      return [
        WebChipQuickAction(
          id: 'bb_pr_diff',
          label: 'Diff',
          kind: WebChipActionKind.openUrl,
          icon: WebChipActionIcon.diff,
          payload: '$base/pull-requests/${segs[3]}/diff',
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
    final segs = _segs(uri);
    if (segs.length < 2) return null;
    final base = 'https://codeberg.org/${segs[0]}/${segs[1]}';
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
    if (!_normHost(uri).endsWith('.atlassian.net')) return null;
    final segs = _segs(uri);
    final idx = segs.indexOf('browse');
    if (idx < 0 || idx + 1 >= segs.length) return null;
    final key = segs[idx + 1].toUpperCase();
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
    final nodeId = uri.queryParameters['node-id'];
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
