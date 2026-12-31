import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../infra/host_memory_governance.dart';
import '../infra/process_runner.dart';
import '../infra/safe_uri.dart';
import 'app_settings.dart';
import 'built_in_browser_service.dart';
import 'web_chip_actions.dart';
import 'web_chip_css_extractor.dart';

/// Semantic status tone for an interactive website chip's live status pill.
enum WebChipLiveTone { ok, warn, danger, info, neutral }

/// Compact key/value metric chip rendered inside an interactive website card.
@immutable
final class WebChipMetric {
  const WebChipMetric({required this.label, required this.value});

  final String label;
  final String value;
}

/// Live enriched metadata resolved for a website chip (M4-I Phase 2).
@immutable
final class WebChipLiveInfo {
  const WebChipLiveInfo({
    required this.url,
    required this.title,
    required this.fetchedAt,
    required this.providerId,
    this.subtitle,
    this.statusLabel,
    this.statusTone = WebChipLiveTone.neutral,
    this.author,
    this.excerpt,
    this.metrics = const [],
    this.actions = const [],
    this.extractedCss,
    this.authenticated = false,
    this.authSourceLabel,
    this.requiresSignIn = false,
    this.botChallenge = false,
    this.error,
  });

  final String url;
  final String title;
  final String? subtitle;
  final String? statusLabel;
  final WebChipLiveTone statusTone;
  final String? author;
  final String? excerpt;
  final List<WebChipMetric> metrics;
  final List<WebChipQuickAction> actions;

  /// Optional CSS visual tokens extracted directly from the live page /
  /// stylesheet so arbitrary & custom websites can be rendered in their own
  /// native visual style safely without executing JavaScript.
  final WebChipExtractedCssTokens? extractedCss;

  /// True when fetched using authenticated built-in browser cookies, CDP, or CLI auth.
  final bool authenticated;
  final String? authSourceLabel;

  /// True when the site returned 401/403 or redirected to a sign-in page.
  final bool requiresSignIn;

  /// True when the site presented a CAPTCHA / anti-bot interstitial.
  final bool botChallenge;
  final DateTime fetchedAt;
  final String providerId;
  final String? error;
}

/// Context passed into [WebChipLiveEnricherPlugin.enrich].
final class WebChipLiveContext {
  const WebChipLiveContext({
    required this.browserService,
    required this.settings,
    required this.processRunner,
  });

  final BuiltInBrowserService browserService;
  final AppSettings settings;
  final ProcessRunner processRunner;
}

/// Pluggable live-enrichment provider contract for Interactive Website Chips.
abstract base class WebChipLiveEnricherPlugin {
  const WebChipLiveEnricherPlugin();

  String get id;
  int get priority => 50;

  /// Optional built-in preset plugin ID handled by this enricher (e.g.
  /// `'gitlab'`, `'github'`). Enables user-configured self-hosted host aliases
  /// in Settings → Web Chips to route directly into this enricher.
  String? get presetPluginId => null;

  bool canEnrich(Uri uri);

  /// Checks whether this enricher handles [uri] directly or via an enabled
  /// self-hosted host alias in `context.settings`.
  bool canEnrichWithContext(Uri uri, WebChipLiveContext context) {
    if (canEnrich(uri)) return true;
    final targetPreset = presetPluginId;
    if (targetPreset == null) return false;
    return context.settings.resolveAliasedWebChipPresetId(uri) == targetPreset;
  }

  Future<WebChipLiveInfo?> enrich(Uri uri, WebChipLiveContext context);
}

/// Centralized, pluggable live-enrichment service powering Interactive Website
/// Chips (`M4-I` Phase 2).
///
/// Features:
/// - Priority-ordered [WebChipLiveEnricherPlugin] registry (runtime extensible).
/// - Uses [BuiltInBrowserService] cookies/sessions (WebView2 / WKWebView / CDP)
///   and optional local CLI tokens (`gh`) with zero CAPTCHA bypass.
/// - 3-minute TTL cache with in-flight deduplication and automatic cache
///   invalidation whenever built-in browser cookies update.
final class WebChipLiveService extends ChangeNotifier
    implements HostMemoryParticipant {
  WebChipLiveService({
    required this.browserService,
    required this.settingsService,
    ProcessRunner? processRunner,
    List<WebChipLiveEnricherPlugin>? initialPlugins,
    Duration? cacheTtl,
  }) : _processRunner = processRunner ?? const IoProcessRunner(),
       _cacheTtl = cacheTtl ?? const Duration(minutes: 3) {
    _plugins.addAll(
      initialPlugins ??
          const <WebChipLiveEnricherPlugin>[
            GitHubLiveChipEnricher(),
            GitLabLiveChipEnricher(),
            PubDevLiveChipEnricher(),
            NpmLiveChipEnricher(),
            PyPiLiveChipEnricher(),
            CratesIoLiveChipEnricher(),
            HuggingFaceLiveChipEnricher(),
            ArxivLiveChipEnricher(),
            WikipediaLiveChipEnricher(),
            HackerNewsLiveChipEnricher(),
            AuthenticatedWebPageEnricher(),
          ],
    );
    _sortPlugins();
    _syncSettingsSnapshot(settingsService.settings);
    browserService.addListener(_onBrowserSessionChanged);
    settingsService.addListener(_onSettingsChanged);
  }

  final BuiltInBrowserService browserService;
  final SettingsService settingsService;
  final ProcessRunner _processRunner;
  final Duration _cacheTtl;

  static const int _maxLiveInfoCacheEntries = 256;

  final List<WebChipLiveEnricherPlugin> _plugins = [];
  final Map<String, WebChipLiveInfo> _cache = {};
  final Map<String, Future<WebChipLiveInfo>> _inFlight = {};
  DateTime? _lastObservedCookiesAt;
  bool _lastPresetsEnabled = true;
  List<String> _lastDisabledPlugins = const [];
  List<WebChipCustomRuleConfig> _lastCustomRules = const [];

  List<WebChipLiveEnricherPlugin> get plugins =>
      List<WebChipLiveEnricherPlugin>.unmodifiable(_plugins);

  @override
  String get memoryParticipantId => 'web_chip_live';

  @override
  List<HostMemoryBudget> collectMemoryBudgets() => <HostMemoryBudget>[
    HostMemoryBudget(
      metric: 'liveInfoCache',
      current: _cache.length,
      maxAllowed: _maxLiveInfoCacheEntries,
    ),
    HostMemoryBudget(
      metric: 'originCssCache',
      current: AuthenticatedWebPageEnricher._originCssCache.length,
      maxAllowed: AuthenticatedWebPageEnricher._maxOriginCssCacheEntries,
    ),
    HostMemoryBudget(metric: 'inFlightRequests', current: _inFlight.length),
  ];

  void registerPlugin(WebChipLiveEnricherPlugin plugin) {
    _plugins.removeWhere((p) => p.id == plugin.id);
    _plugins.add(plugin);
    _sortPlugins();
    notifyListeners();
  }

  bool unregisterPlugin(String id) {
    final before = _plugins.length;
    _plugins.removeWhere((p) => p.id == id);
    if (_plugins.length != before) {
      notifyListeners();
      return true;
    }
    return false;
  }

  void _sortPlugins() {
    _plugins.sort((a, b) {
      final byPriority = b.priority.compareTo(a.priority);
      return byPriority != 0 ? byPriority : a.id.compareTo(b.id);
    });
  }

  void _onBrowserSessionChanged() {
    final nextAt = browserService.cookiesUpdatedAt;
    if (nextAt != _lastObservedCookiesAt) {
      _lastObservedCookiesAt = nextAt;
      // Invalidate cached login-wall / stale results so interactive chips
      // refresh automatically right after signing in via Built-in Browser.
      _cache.clear();
      notifyListeners();
    }
  }

  void _syncSettingsSnapshot(AppSettings settings) {
    _lastPresetsEnabled = settings.webChipPresetsEnabled;
    _lastDisabledPlugins = settings.disabledWebChipPlugins;
    _lastCustomRules = settings.customWebChipRules;
  }

  void _onSettingsChanged() {
    final next = settingsService.settings;
    final changed =
        _lastPresetsEnabled != next.webChipPresetsEnabled ||
        !listEquals(_lastDisabledPlugins, next.disabledWebChipPlugins) ||
        !listEquals(_lastCustomRules, next.customWebChipRules);
    if (!changed) return;
    _syncSettingsSnapshot(next);
    // Invalidate cached results when self-hosted aliases or plugin toggles
    // change so cards immediately upgrade to the matching site enricher.
    _cache.clear();
    notifyListeners();
  }

  /// Returns cached live metadata for [url] if present and fresh.
  WebChipLiveInfo? cachedFor(String url) {
    final key = url.trim();
    final entry = _cache.remove(key);
    if (entry == null) return null;
    if (DateTime.now().difference(entry.fetchedAt) > _cacheTtl) {
      return null;
    }
    // Re-insert at tail to maintain LRU recency order.
    _cache[key] = entry;
    return entry;
  }

  void _putLiveCache(String key, WebChipLiveInfo info) {
    _cache.remove(key);
    if (_cache.length >= _maxLiveInfoCacheEntries) {
      final now = DateTime.now();
      _cache.removeWhere((_, v) => now.difference(v.fetchedAt) > _cacheTtl);
      while (_cache.length >= _maxLiveInfoCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
    }
    _cache[key] = info;
  }

  void invalidate(String url) {
    _cache.remove(url.trim());
    notifyListeners();
  }

  void clearCache() {
    _cache.clear();
    notifyListeners();
  }

  /// Resolves live basic info for [rawUrl] lazily using registered enrichers.
  Future<WebChipLiveInfo> resolveLiveInfo(
    String rawUrl, {
    bool forceRefresh = false,
  }) {
    final key = rawUrl.trim();
    if (!forceRefresh) {
      final cached = cachedFor(key);
      if (cached != null) return Future<WebChipLiveInfo>.value(cached);
      final pending = _inFlight[key];
      if (pending != null) return pending;
    }

    final future = _resolveUncached(key);
    _inFlight[key] = future;
    return future.whenComplete(() {
      if (identical(_inFlight[key], future)) {
        _inFlight.remove(key);
      }
    });
  }

  Future<WebChipLiveInfo> _resolveUncached(String url) async {
    final uri = Uri.tryParse(url);
    final now = DateTime.now();
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return WebChipLiveInfo(
        url: url,
        title: url,
        fetchedAt: now,
        providerId: 'invalid',
        error: 'Unsupported URL scheme.',
      );
    }

    final settings = settingsService.settings;
    if (!settings.webChipLiveFetchEnabled) {
      return WebChipLiveInfo(
        url: url,
        title: uri.host,
        subtitle: 'Live chip metadata fetch is paused in Settings → Web Chips.',
        fetchedAt: now,
        providerId: 'disabled',
      );
    }

    final ctx = WebChipLiveContext(
      browserService: browserService,
      settings: settings,
      processRunner: _processRunner,
    );
    final aliasedPresetId = settings.resolveAliasedWebChipPresetId(uri);

    for (final plugin in _plugins) {
      try {
        if (!plugin.canEnrichWithContext(uri, ctx)) continue;
        final info = await plugin.enrich(uri, ctx);
        if (info != null) {
          final withActions = info.actions.isNotEmpty
              ? info
              : WebChipLiveInfo(
                  url: info.url,
                  title: info.title,
                  subtitle: info.subtitle,
                  statusLabel: info.statusLabel,
                  statusTone: info.statusTone,
                  author: info.author,
                  excerpt: info.excerpt,
                  metrics: info.metrics,
                  actions: WebChipSiteActionsRegistry.shared.resolve(
                    uri,
                    title: info.title,
                    presetId: aliasedPresetId,
                  ),
                  extractedCss: info.extractedCss,
                  authenticated: info.authenticated,
                  authSourceLabel: info.authSourceLabel,
                  requiresSignIn: info.requiresSignIn,
                  botChallenge: info.botChallenge,
                  fetchedAt: info.fetchedAt,
                  providerId: info.providerId,
                  error: info.error,
                );
          _putLiveCache(url, withActions);
          notifyListeners();
          return withActions;
        }
      } catch (_) {
        // Fall through to lower-priority enricher.
      }
    }

    final fallback = WebChipLiveInfo(
      url: url,
      title: uri.host,
      subtitle: uri.path.isEmpty ? null : uri.path,
      actions: WebChipSiteActionsRegistry.shared.resolve(
        uri,
        presetId: aliasedPresetId,
      ),
      fetchedAt: now,
      providerId: 'fallback',
    );
    _putLiveCache(url, fallback);
    notifyListeners();
    return fallback;
  }

  @override
  void dispose() {
    browserService.removeListener(_onBrowserSessionChanged);
    settingsService.removeListener(_onSettingsChanged);
    super.dispose();
  }
}

// ============================================================================
// Built-in Live Chip Enricher Plugins
// ============================================================================

/// Enriches GitHub PR, Issue, and Repository chips using optional local `gh`
/// CLI authentication, built-in browser cookies, or public GitHub REST API.
final class GitHubLiveChipEnricher extends WebChipLiveEnricherPlugin {
  const GitHubLiveChipEnricher();

  @override
  String get id => 'github_live';

  @override
  int get priority => 85;

  @override
  String? get presetPluginId => 'github';

  @override
  bool canEnrich(Uri uri) {
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    return host == 'github.com' && safeUriPathSegments(uri).length >= 2;
  }

  @override
  Future<WebChipLiveInfo?> enrich(Uri uri, WebChipLiveContext context) async {
    final segs = safeUriPathSegments(uri).where((s) => s.isNotEmpty).toList();
    if (segs.length < 2) return null;
    final owner = segs[0];
    final repo = segs[1];
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    final isDotCom = host == 'github.com';

    String? apiPath;
    String kind = 'repo';
    if (segs.length >= 4 && segs[2] == 'pull' && RegExp(r'^\d+$').hasMatch(segs[3])) {
      apiPath = 'repos/$owner/$repo/pulls/${segs[3]}';
      kind = 'pr';
    } else if (segs.length >= 4 &&
        segs[2] == 'issues' &&
        RegExp(r'^\d+$').hasMatch(segs[3])) {
      apiPath = 'repos/$owner/$repo/issues/${segs[3]}';
      kind = 'issue';
    } else if (segs.length == 2) {
      apiPath = 'repos/$owner/$repo';
      kind = 'repo';
    } else {
      return null; // Let AuthenticatedWebPageEnricher handle blobs/commits/etc.
    }

    Map<String, Object?>? json;
    var authenticated = false;
    String? authSource;

    // 1. Prefer authenticated local `gh` CLI when enabled (handles private repos!).
    if (context.settings.webChipUseLocalGhCli) {
      try {
        final ghExe = await context.processRunner.findExecutable('gh');
        if (ghExe != null) {
          final ghArgs = <String>[
            'api',
            if (!isDotCom) ...<String>['--hostname', uri.host],
            apiPath,
          ];
          final out = await context.processRunner.run(
            ghExe,
            ghArgs,
            timeout: const Duration(seconds: 5),
          );
          if (out.succeeded && out.stdout.trim().startsWith('{')) {
            final decoded = jsonDecode(out.stdout);
            if (decoded is Map<String, Object?>) {
              json = decoded;
              authenticated = true;
              authSource = 'Local gh CLI';
            }
          }
        }
      } catch (_) {}
    }

    // 2. Fall back to GitHub REST API via session fetcher (or public API).
    if (json == null) {
      final apiUri = isDotCom
          ? Uri.parse('https://api.github.com/$apiPath')
          : Uri.parse('${_originOf(uri)}/api/v3/$apiPath');
      final fetched = await context.browserService.fetchWithSession(
        apiUri,
        retryWithBuiltInProfileOnNotFound: true,
      );
      if (fetched.isOk && fetched.body.trim().startsWith('{')) {
        try {
          final decoded = jsonDecode(fetched.body);
          if (decoded is Map<String, Object?>) {
            json = decoded;
            authenticated = fetched.usedAuthCookies;
            authSource = fetched.authSourceLabel ?? 'GitHub API';
          }
        } catch (_) {}
      } else if (fetched.looksLikeLoginWall) {
        return WebChipLiveInfo(
          url: uri.toString(),
          title: '$owner/$repo',
          subtitle: 'Private or auth-gated GitHub resource',
          statusLabel: 'Sign in needed',
          statusTone: WebChipLiveTone.warn,
          requiresSignIn: true,
          fetchedAt: DateTime.now(),
          providerId: id,
        );
      }
    }

    if (json == null) return null;
    final now = DateTime.now();

    if (kind == 'pr') {
      final state = (json['state'] as String?)?.toLowerCase() ?? 'open';
      final merged = json['merged'] == true || json['merged_at'] != null;
      final draft = json['draft'] == true;
      final statusLabel = merged
          ? 'Merged'
          : (draft ? 'Draft' : (state == 'closed' ? 'Closed' : 'Open'));
      final tone = merged
          ? WebChipLiveTone.info
          : (draft
                ? WebChipLiveTone.neutral
                : (state == 'open'
                      ? WebChipLiveTone.ok
                      : WebChipLiveTone.danger));
      final user = json['user'] is Map<String, Object?>
          ? (json['user']! as Map<String, Object?>)['login'] as String?
          : null;
      final additions = (json['additions'] as num?)?.toInt();
      final deletions = (json['deletions'] as num?)?.toInt();
      final changedFiles = (json['changed_files'] as num?)?.toInt();
      final comments = (json['comments'] as num?)?.toInt();
      final metrics = <WebChipMetric>[
        if (additions != null && deletions != null)
          WebChipMetric(label: 'Diff', value: '+$additions / -$deletions'),
        if (changedFiles != null)
          WebChipMetric(label: 'Files', value: '$changedFiles'),
        if (comments != null) WebChipMetric(label: 'Comments', value: '$comments'),
      ];
      return WebChipLiveInfo(
        url: uri.toString(),
        title: (json['title'] as String?)?.trim().isNotEmpty == true
            ? (json['title']! as String).trim()
            : '$owner/$repo#${segs[3]}',
        subtitle: '$owner/$repo · PR #${segs[3]}',
        statusLabel: statusLabel,
        statusTone: tone,
        author: user != null ? '@$user' : null,
        excerpt: _cleanSnippet(json['body'] as String?),
        metrics: metrics,
        authenticated: authenticated,
        authSourceLabel: authSource,
        fetchedAt: now,
        providerId: id,
      );
    }

    if (kind == 'issue') {
      final state = (json['state'] as String?)?.toLowerCase() ?? 'open';
      final user = json['user'] is Map<String, Object?>
          ? (json['user']! as Map<String, Object?>)['login'] as String?
          : null;
      final comments = (json['comments'] as num?)?.toInt();
      return WebChipLiveInfo(
        url: uri.toString(),
        title: (json['title'] as String?)?.trim().isNotEmpty == true
            ? (json['title']! as String).trim()
            : '$owner/$repo#${segs[3]}',
        subtitle: '$owner/$repo · Issue #${segs[3]}',
        statusLabel: state == 'open' ? 'Open' : 'Closed',
        statusTone: state == 'open'
            ? WebChipLiveTone.ok
            : WebChipLiveTone.info,
        author: user != null ? '@$user' : null,
        excerpt: _cleanSnippet(json['body'] as String?),
        metrics: <WebChipMetric>[
          if (comments != null)
            WebChipMetric(label: 'Comments', value: '$comments'),
        ],
        authenticated: authenticated,
        authSourceLabel: authSource,
        fetchedAt: now,
        providerId: id,
      );
    }

    final stars = (json['stargazers_count'] as num?)?.toInt();
    final language = json['language'] as String?;
    final visibility = (json['private'] == true) ? 'Private' : 'Public';
    return WebChipLiveInfo(
      url: uri.toString(),
      title: (json['full_name'] as String?) ?? '$owner/$repo',
      subtitle: language != null ? '$visibility · $language' : visibility,
      statusLabel: visibility,
      statusTone: json['private'] == true
          ? WebChipLiveTone.warn
          : WebChipLiveTone.ok,
      excerpt: _cleanSnippet(json['description'] as String?),
      metrics: <WebChipMetric>[
        if (stars != null) WebChipMetric(label: 'Stars', value: _formatCount(stars)),
        if (language != null && language.isNotEmpty)
          WebChipMetric(label: 'Lang', value: language),
      ],
      authenticated: authenticated,
      authSourceLabel: authSource,
      fetchedAt: now,
      providerId: id,
    );
  }
}

/// Live metadata enricher for GitLab Merge Requests, Issues & Projects.
final class GitLabLiveChipEnricher extends WebChipLiveEnricherPlugin {
  const GitLabLiveChipEnricher();

  @override
  String get id => 'gitlab_live';
  @override
  int get priority => 84;
  @override
  String? get presetPluginId => 'gitlab';

  static const Set<String> _legacySections = <String>{
    'merge_requests',
    'issues',
    'commit',
    'blob',
    'tree',
    'pipelines',
  };

  @override
  bool canEnrich(Uri uri) {
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    return (host == 'gitlab.com' || host.startsWith('gitlab.')) &&
        safeUriPathSegments(uri).length >= 2;
  }

  @override
  Future<WebChipLiveInfo?> enrich(Uri uri, WebChipLiveContext context) async {
    final segs = safeUriPathSegments(uri).where((s) => s.isNotEmpty).toList();
    if (segs.length < 2) return null;

    final dashIdx = segs.indexOf('-');
    late final List<String> projectSegs;
    String? section;
    String? target;
    if (dashIdx >= 2) {
      projectSegs = segs.sublist(0, dashIdx);
      if (dashIdx + 1 < segs.length) section = segs[dashIdx + 1];
      if (dashIdx + 2 < segs.length) target = segs[dashIdx + 2];
    } else if (dashIdx >= 0) {
      return null;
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

    final projectPath = projectSegs.join('/');
    final encodedProject = Uri.encodeComponent(projectPath);
    final baseApi = '${_originOf(uri)}/api/v4/projects/$encodedProject';

    String apiUrl = baseApi;
    String kind = 'project';
    String? iid;
    if (section == 'merge_requests' &&
        target != null &&
        RegExp(r'^\d+$').hasMatch(target)) {
      kind = 'mr';
      iid = target;
      apiUrl = '$baseApi/merge_requests/$iid';
    } else if (section == 'issues' &&
        target != null &&
        RegExp(r'^\d+$').hasMatch(target)) {
      kind = 'issue';
      iid = target;
      apiUrl = '$baseApi/issues/$iid';
    } else if (section != null) {
      return null;
    }

    final fetched = await context.browserService.fetchWithSession(
      Uri.parse(apiUrl),
      retryWithBuiltInProfileOnNotFound: true,
    );
    if (fetched.looksLikeLoginWall) {
      return WebChipLiveInfo(
        url: uri.toString(),
        title: projectPath,
        subtitle: 'Private GitLab resource',
        statusLabel: 'Sign in needed',
        statusTone: WebChipLiveTone.warn,
        requiresSignIn: true,
        fetchedAt: DateTime.now(),
        providerId: id,
      );
    }
    if (!fetched.isOk || !fetched.body.trim().startsWith('{')) return null;
    final json = jsonDecode(fetched.body);
    if (json is! Map<String, Object?>) return null;

    if (kind == 'mr') {
      final state = (json['state'] as String?)?.toLowerCase() ?? 'opened';
      final draft = json['draft'] == true || json['work_in_progress'] == true;
      final statusLabel = state == 'merged'
          ? 'Merged'
          : (draft ? 'Draft' : (state == 'closed' ? 'Closed' : 'Open'));
      final tone = state == 'merged'
          ? WebChipLiveTone.info
          : (state == 'opened' ? WebChipLiveTone.ok : WebChipLiveTone.danger);
      final author = json['author'] is Map<String, Object?>
          ? (json['author']! as Map<String, Object?>)['username'] as String?
          : null;
      final sourceBranch = json['source_branch'] as String?;
      final targetBranch = json['target_branch'] as String?;
      final pipelineStatus = json['head_pipeline'] is Map<String, Object?>
          ? (json['head_pipeline']! as Map<String, Object?>)['status'] as String?
          : null;
      return WebChipLiveInfo(
        url: uri.toString(),
        title: (json['title'] as String?) ?? '$projectPath!$iid',
        subtitle: '$projectPath · MR !$iid',
        statusLabel: statusLabel,
        statusTone: tone,
        author: author != null ? '@$author' : null,
        excerpt: _cleanSnippet(json['description'] as String?),
        metrics: <WebChipMetric>[
          if (sourceBranch != null && targetBranch != null)
            WebChipMetric(label: 'Branch', value: '$sourceBranch → $targetBranch'),
          if (pipelineStatus != null)
            WebChipMetric(label: 'Pipeline', value: pipelineStatus),
        ],
        authenticated: fetched.usedAuthCookies,
        authSourceLabel: fetched.authSourceLabel ?? 'GitLab API',
        fetchedAt: DateTime.now(),
        providerId: id,
      );
    }

    if (kind == 'issue') {
      final state = (json['state'] as String?)?.toLowerCase() ?? 'opened';
      return WebChipLiveInfo(
        url: uri.toString(),
        title: (json['title'] as String?) ?? '$projectPath#$iid',
        subtitle: '$projectPath · Issue #$iid',
        statusLabel: state == 'opened' ? 'Open' : 'Closed',
        statusTone: state == 'opened' ? WebChipLiveTone.ok : WebChipLiveTone.info,
        excerpt: _cleanSnippet(json['description'] as String?),
        authenticated: fetched.usedAuthCookies,
        authSourceLabel: fetched.authSourceLabel ?? 'GitLab API',
        fetchedAt: DateTime.now(),
        providerId: id,
      );
    }

    final stars = (json['star_count'] as num?)?.toInt();
    return WebChipLiveInfo(
      url: uri.toString(),
      title: (json['path_with_namespace'] as String?) ?? projectPath,
      subtitle: 'GitLab Project',
      statusLabel: (json['visibility'] as String?) ?? 'Project',
      statusTone: WebChipLiveTone.ok,
      excerpt: _cleanSnippet(json['description'] as String?),
      metrics: <WebChipMetric>[
        if (stars != null) WebChipMetric(label: 'Stars', value: _formatCount(stars)),
      ],
      authenticated: fetched.usedAuthCookies,
      authSourceLabel: fetched.authSourceLabel ?? 'GitLab API',
      fetchedAt: DateTime.now(),
      providerId: id,
    );
  }
}

/// Live metadata enricher for PyPI Python packages.
final class PyPiLiveChipEnricher extends WebChipLiveEnricherPlugin {
  const PyPiLiveChipEnricher();
  @override
  String get id => 'pypi_live';
  @override
  int get priority => 80;
  @override
  bool canEnrich(Uri uri) =>
      uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '') == 'pypi.org' &&
      safeUriPathSegments(uri).length >= 2 &&
      safeUriPathSegments(uri)[0] == 'project';

  @override
  Future<WebChipLiveInfo?> enrich(Uri uri, WebChipLiveContext context) async {
    final pkg = safeUriPathSegments(uri)[1];
    final fetched = await context.browserService.fetchWithSession(
      Uri.parse('https://pypi.org/pypi/${Uri.encodeComponent(pkg)}/json'),
    );
    if (!fetched.isOk) return null;
    final decoded = jsonDecode(fetched.body);
    if (decoded is! Map<String, Object?>) return null;
    final info = decoded['info'] is Map<String, Object?>
        ? decoded['info']! as Map<String, Object?>
        : null;
    if (info == null) return null;
    final version = info['version'] as String?;
    final requiresPython = info['requires_python'] as String?;
    return WebChipLiveInfo(
      url: uri.toString(),
      title: (info['name'] as String?) ?? pkg,
      subtitle: 'PyPI package',
      statusLabel: version != null ? 'v$version' : 'PyPI',
      statusTone: WebChipLiveTone.ok,
      excerpt: _cleanSnippet(info['summary'] as String?),
      metrics: <WebChipMetric>[
        if (version != null) WebChipMetric(label: 'Latest', value: version),
        if (requiresPython != null && requiresPython.isNotEmpty)
          WebChipMetric(label: 'Python', value: requiresPython),
      ],
      authSourceLabel: 'PyPI API',
      fetchedAt: DateTime.now(),
      providerId: id,
    );
  }
}

/// Live metadata enricher for crates.io Rust crates.
final class CratesIoLiveChipEnricher extends WebChipLiveEnricherPlugin {
  const CratesIoLiveChipEnricher();
  @override
  String get id => 'crates_io_live';
  @override
  int get priority => 80;
  @override
  bool canEnrich(Uri uri) =>
      uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '') == 'crates.io' &&
      safeUriPathSegments(uri).length >= 2 &&
      safeUriPathSegments(uri)[0] == 'crates';

  @override
  Future<WebChipLiveInfo?> enrich(Uri uri, WebChipLiveContext context) async {
    final name = safeUriPathSegments(uri)[1];
    final fetched = await context.browserService.fetchWithSession(
      Uri.parse('https://crates.io/api/v1/crates/${Uri.encodeComponent(name)}'),
    );
    if (!fetched.isOk) return null;
    final decoded = jsonDecode(fetched.body);
    if (decoded is! Map<String, Object?>) return null;
    final crate = decoded['crate'] is Map<String, Object?>
        ? decoded['crate']! as Map<String, Object?>
        : null;
    if (crate == null) return null;
    final version = crate['newest_version'] as String?;
    final downloads = (crate['downloads'] as num?)?.toInt();
    return WebChipLiveInfo(
      url: uri.toString(),
      title: (crate['name'] as String?) ?? name,
      subtitle: 'Rust crate',
      statusLabel: version != null ? 'v$version' : 'Crate',
      statusTone: WebChipLiveTone.ok,
      excerpt: _cleanSnippet(crate['description'] as String?),
      metrics: <WebChipMetric>[
        if (version != null) WebChipMetric(label: 'Latest', value: version),
        if (downloads != null)
          WebChipMetric(label: 'Downloads', value: _formatCount(downloads)),
      ],
      authSourceLabel: 'crates.io API',
      fetchedAt: DateTime.now(),
      providerId: id,
    );
  }
}

/// Live metadata enricher for Hugging Face Models & Datasets.
final class HuggingFaceLiveChipEnricher extends WebChipLiveEnricherPlugin {
  const HuggingFaceLiveChipEnricher();
  @override
  String get id => 'huggingface_live';
  @override
  int get priority => 80;
  @override
  bool canEnrich(Uri uri) {
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    return (host == 'huggingface.co' || host == 'hf.co') &&
        safeUriPathSegments(uri).length >= 2;
  }

  @override
  Future<WebChipLiveInfo?> enrich(Uri uri, WebChipLiveContext context) async {
    final segs = safeUriPathSegments(uri).where((s) => s.isNotEmpty).toList();
    final isDataset = segs[0] == 'datasets' && segs.length >= 3;
    final isSpace = segs[0] == 'spaces' && segs.length >= 3;
    if (isSpace) return null;
    final repoId = isDataset ? '${segs[1]}/${segs[2]}' : '${segs[0]}/${segs[1]}';
    final kind = isDataset ? 'datasets' : 'models';
    final fetched = await context.browserService.fetchWithSession(
      Uri.parse('https://huggingface.co/api/$kind/$repoId'),
    );
    if (!fetched.isOk) return null;
    final json = jsonDecode(fetched.body);
    if (json is! Map<String, Object?>) return null;
    final downloads = (json['downloads'] as num?)?.toInt();
    final likes = (json['likes'] as num?)?.toInt();
    final task = json['pipeline_tag'] as String?;
    return WebChipLiveInfo(
      url: uri.toString(),
      title: repoId,
      subtitle: isDataset ? 'Hugging Face Dataset' : 'Hugging Face Model',
      statusLabel: task ?? (isDataset ? 'Dataset' : 'Model'),
      statusTone: WebChipLiveTone.info,
      metrics: <WebChipMetric>[
        if (downloads != null)
          WebChipMetric(label: 'Downloads', value: _formatCount(downloads)),
        if (likes != null) WebChipMetric(label: 'Likes', value: _formatCount(likes)),
      ],
      authenticated: fetched.usedAuthCookies,
      authSourceLabel: fetched.authSourceLabel ?? 'Hugging Face API',
      fetchedAt: DateTime.now(),
      providerId: id,
    );
  }
}

/// Live metadata enricher for Wikipedia articles via REST summary endpoint.
final class WikipediaLiveChipEnricher extends WebChipLiveEnricherPlugin {
  const WikipediaLiveChipEnricher();
  @override
  String get id => 'wikipedia_live';
  @override
  int get priority => 80;
  @override
  bool canEnrich(Uri uri) =>
      uri.host.toLowerCase().endsWith('.wikipedia.org') &&
      safeUriPathSegments(uri).length >= 2 &&
      safeUriPathSegments(uri)[0] == 'wiki';

  @override
  Future<WebChipLiveInfo?> enrich(Uri uri, WebChipLiveContext context) async {
    final slug = safeUriPathSegments(uri)[1];
    final fetched = await context.browserService.fetchWithSession(
      Uri.parse('https://${uri.host}/api/rest_v1/page/summary/$slug'),
    );
    if (!fetched.isOk) return null;
    final json = jsonDecode(fetched.body);
    if (json is! Map<String, Object?>) return null;
    return WebChipLiveInfo(
      url: uri.toString(),
      title: (json['title'] as String?) ?? slug.replaceAll('_', ' '),
      subtitle: (json['description'] as String?) ?? 'Wikipedia',
      statusLabel: 'Wiki',
      statusTone: WebChipLiveTone.info,
      excerpt: _cleanSnippet(json['extract'] as String?),
      authSourceLabel: 'Wikipedia API',
      fetchedAt: DateTime.now(),
      providerId: id,
    );
  }
}

/// Live metadata enricher for Hacker News items via Firebase HN API.
final class HackerNewsLiveChipEnricher extends WebChipLiveEnricherPlugin {
  const HackerNewsLiveChipEnricher();
  @override
  String get id => 'hackernews_live';
  @override
  int get priority => 80;
  @override
  bool canEnrich(Uri uri) =>
      uri.host.toLowerCase() == 'news.ycombinator.com' &&
      safeUriQueryParameters(uri)['id'] != null;

  @override
  Future<WebChipLiveInfo?> enrich(Uri uri, WebChipLiveContext context) async {
    final itemId = safeUriQueryParameters(uri)['id']!;
    if (!RegExp(r'^\d+$').hasMatch(itemId)) return null;
    final fetched = await context.browserService.fetchWithSession(
      Uri.parse('https://hacker-news.firebaseio.com/v0/item/$itemId.json'),
    );
    if (!fetched.isOk) return null;
    final json = jsonDecode(fetched.body);
    if (json is! Map<String, Object?>) return null;
    final score = (json['score'] as num?)?.toInt();
    final descendants = (json['descendants'] as num?)?.toInt();
    final by = json['by'] as String?;
    return WebChipLiveInfo(
      url: uri.toString(),
      title: (json['title'] as String?) ?? 'HN #$itemId',
      subtitle: 'Hacker News · #$itemId',
      statusLabel: score != null ? '$score pts' : 'HN',
      statusTone: WebChipLiveTone.info,
      author: by != null ? '@$by' : null,
      metrics: <WebChipMetric>[
        if (score != null) WebChipMetric(label: 'Points', value: '$score'),
        if (descendants != null)
          WebChipMetric(label: 'Comments', value: '$descendants'),
      ],
      authSourceLabel: 'HN API',
      fetchedAt: DateTime.now(),
      providerId: id,
    );
  }
}

/// Live metadata enricher for `pub.dev` Dart/Flutter packages.
final class PubDevLiveChipEnricher extends WebChipLiveEnricherPlugin {
  const PubDevLiveChipEnricher();

  @override
  String get id => 'pub_dev_live';

  @override
  int get priority => 80;

  @override
  bool canEnrich(Uri uri) =>
      uri.host.toLowerCase() == 'pub.dev' &&
      safeUriPathSegments(uri).length >= 2 &&
      safeUriPathSegments(uri)[0] == 'packages';

  @override
  Future<WebChipLiveInfo?> enrich(Uri uri, WebChipLiveContext context) async {
    final pkg = safeUriPathSegments(uri)[1];
    final apiUri = Uri.parse('https://pub.dev/api/packages/$pkg');
    final fetched = await context.browserService.fetchWithSession(apiUri);
    if (!fetched.isOk) return null;
    final decoded = jsonDecode(fetched.body);
    if (decoded is! Map<String, Object?>) return null;
    final latest = decoded['latest'] is Map<String, Object?>
        ? decoded['latest']! as Map<String, Object?>
        : null;
    final version = latest?['version'] as String?;
    final pubspec = latest?['pubspec'] is Map<String, Object?>
        ? latest!['pubspec']! as Map<String, Object?>
        : null;
    final description = pubspec?['description'] as String?;
    final env = pubspec?['environment'] is Map<String, Object?>
        ? pubspec!['environment']! as Map<String, Object?>
        : null;
    final sdk = env?['sdk'] as String?;

    return WebChipLiveInfo(
      url: uri.toString(),
      title: pkg,
      subtitle: 'pub.dev package',
      statusLabel: version != null ? 'v$version' : 'Package',
      statusTone: WebChipLiveTone.ok,
      excerpt: _cleanSnippet(description),
      metrics: <WebChipMetric>[
        if (version != null) WebChipMetric(label: 'Latest', value: version),
        if (sdk != null) WebChipMetric(label: 'Dart SDK', value: sdk),
      ],
      authSourceLabel: 'pub.dev API',
      fetchedAt: DateTime.now(),
      providerId: id,
    );
  }
}

/// Live metadata enricher for npm packages.
final class NpmLiveChipEnricher extends WebChipLiveEnricherPlugin {
  const NpmLiveChipEnricher();

  @override
  String get id => 'npm_live';

  @override
  int get priority => 80;

  @override
  bool canEnrich(Uri uri) {
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    return host == 'npmjs.com' &&
        safeUriPathSegments(uri).length >= 2 &&
        safeUriPathSegments(uri)[0] == 'package';
  }

  @override
  Future<WebChipLiveInfo?> enrich(Uri uri, WebChipLiveContext context) async {
    final segs = safeUriPathSegments(uri).where((s) => s.isNotEmpty).toList();
    final pkgName = segs[1].startsWith('@') && segs.length >= 3
        ? '${segs[1]}/${segs[2]}'
        : segs[1];
    final apiUri = Uri.parse(
      'https://registry.npmjs.org/${Uri.encodeComponent(pkgName)}/latest',
    );
    final fetched = await context.browserService.fetchWithSession(apiUri);
    if (!fetched.isOk) return null;
    final decoded = jsonDecode(fetched.body);
    if (decoded is! Map<String, Object?>) return null;
    final version = decoded['version'] as String?;
    final license = decoded['license'] is String
        ? decoded['license']! as String
        : null;
    return WebChipLiveInfo(
      url: uri.toString(),
      title: pkgName,
      subtitle: 'npm package',
      statusLabel: version != null ? 'v$version' : 'npm',
      statusTone: WebChipLiveTone.ok,
      excerpt: _cleanSnippet(decoded['description'] as String?),
      metrics: <WebChipMetric>[
        if (version != null) WebChipMetric(label: 'Latest', value: version),
        if (license != null) WebChipMetric(label: 'License', value: license),
      ],
      authSourceLabel: 'npm registry',
      fetchedAt: DateTime.now(),
      providerId: id,
    );
  }
}

/// Live metadata enricher for arXiv papers.
final class ArxivLiveChipEnricher extends WebChipLiveEnricherPlugin {
  const ArxivLiveChipEnricher();

  @override
  String get id => 'arxiv_live';

  @override
  int get priority => 80;

  @override
  bool canEnrich(Uri uri) =>
      uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '') ==
          'arxiv.org' &&
      safeUriPathSegments(uri).length >= 2 &&
      (safeUriPathSegments(uri)[0] == 'abs' ||
          safeUriPathSegments(uri)[0] == 'pdf');

  @override
  Future<WebChipLiveInfo?> enrich(Uri uri, WebChipLiveContext context) async {
    final paperId = safeUriPathSegments(uri)[1].replaceFirst(
      RegExp(r'\.pdf$'),
      '',
    );
    final apiUri = Uri.parse(
      'https://export.arxiv.org/api/query?id_list=${Uri.encodeQueryComponent(paperId)}',
    );
    final fetched = await context.browserService.fetchWithSession(apiUri);
    if (!fetched.isOk) return null;
    final entryMatch = RegExp(
      r'<entry>([\s\S]*?)</entry>',
      caseSensitive: false,
    ).firstMatch(fetched.body);
    if (entryMatch == null) return null;
    final entry = entryMatch.group(1)!;
    final title = _xmlTag(entry, 'title');
    final summary = _xmlTag(entry, 'summary');
    final published = _xmlTag(entry, 'published');
    final authors = RegExp(r'<name>([\s\S]*?)</name>')
        .allMatches(entry)
        .map((m) => m.group(1)!.trim())
        .where((s) => s.isNotEmpty)
        .take(3)
        .toList();
    return WebChipLiveInfo(
      url: uri.toString(),
      title: title ?? 'arXiv:$paperId',
      subtitle: 'arXiv:$paperId',
      statusLabel: 'Paper',
      statusTone: WebChipLiveTone.info,
      author: authors.isEmpty ? null : authors.join(', '),
      excerpt: _cleanSnippet(summary),
      metrics: <WebChipMetric>[
        if (published != null && published.length >= 10)
          WebChipMetric(label: 'Published', value: published.substring(0, 10)),
      ],
      authSourceLabel: 'arXiv API',
      fetchedAt: DateTime.now(),
      providerId: id,
    );
  }

  static String? _xmlTag(String xml, String tag) {
    final match = RegExp(
      '<$tag[^>]*>([\\s\\S]*?)</$tag>',
      caseSensitive: false,
    ).firstMatch(xml);
    if (match == null) return null;
    return match.group(1)!.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}

/// Universal session-authenticated HTML metadata enricher (Linear, Jira,
/// Figma, Notion, GitLab, Google Docs, YouTube, Wikipedia, Internal RFCs, etc.).
///
/// Attaches matching Built-in Browser / CDP cookies and extracts OpenGraph /
/// `<title>` / description metadata cleanly. Detects login walls & anti-bot
/// challenges gracefully without bypassing them.
final class AuthenticatedWebPageEnricher extends WebChipLiveEnricherPlugin {
  const AuthenticatedWebPageEnricher();

  @override
  String get id => 'authenticated_html_meta';

  @override
  int get priority => 20;

  @override
  bool canEnrich(Uri uri) => uri.scheme == 'http' || uri.scheme == 'https';

  @override
  Future<WebChipLiveInfo?> enrich(Uri uri, WebChipLiveContext context) async {
    final fetched = await context.browserService.fetchWithSession(uri);
    final now = DateTime.now();

    if (fetched.error != null) {
      return WebChipLiveInfo(
        url: uri.toString(),
        title: uri.host,
        subtitle: 'Could not reach page',
        statusLabel: 'Offline',
        statusTone: WebChipLiveTone.neutral,
        authenticated: false,
        authSourceLabel: fetched.authSourceLabel,
        fetchedAt: now,
        providerId: id,
        error: fetched.error,
      );
    }

    if (fetched.looksLikeBotChallenge) {
      return WebChipLiveInfo(
        url: uri.toString(),
        title: uri.host,
        subtitle: 'Protected by anti-bot verification',
        statusLabel: 'Open in Browser',
        statusTone: WebChipLiveTone.warn,
        excerpt:
            'Open this page directly in Polyglot Built-in Browser to complete '
            'verification interactively.',
        authenticated: fetched.usedAuthCookies,
        authSourceLabel: fetched.authSourceLabel,
        botChallenge: true,
        fetchedAt: now,
        providerId: id,
      );
    }

    if (fetched.looksLikeLoginWall) {
      return WebChipLiveInfo(
        url: uri.toString(),
        title: uri.host,
        subtitle: 'Authentication required to load live details',
        statusLabel: 'Sign in needed',
        statusTone: WebChipLiveTone.warn,
        excerpt:
            'Sign in once inside Polyglot Built-in Browser (or attach your '
            'Edge/Chrome CDP session) to unlock live interactive cards for ${uri.host}.',
        authenticated: fetched.usedAuthCookies,
        authSourceLabel: fetched.authSourceLabel,
        requiresSignIn: true,
        fetchedAt: now,
        providerId: id,
      );
    }

    final meta = _extractHtmlMeta(fetched.body);
    final title = meta.ogTitle ?? meta.title ?? uri.host;
    final excerpt = _cleanSnippet(meta.ogDescription ?? meta.description);
    final extractedCss = await _extractOrReuseCss(
      uri: uri,
      html: fetched.body,
      context: context,
    );

    return WebChipLiveInfo(
      url: uri.toString(),
      title: title,
      subtitle: meta.siteName ?? uri.host,
      statusLabel: fetched.usedAuthCookies ? 'Signed in' : 'Live',
      statusTone: fetched.usedAuthCookies
          ? WebChipLiveTone.ok
          : WebChipLiveTone.info,
      author: meta.author,
      excerpt: excerpt,
      extractedCss: extractedCss,
      authenticated: fetched.usedAuthCookies,
      authSourceLabel: fetched.authSourceLabel ?? 'Public page',
      fetchedAt: now,
      providerId: id,
    );
  }

  static const int _maxOriginCssCacheEntries = 256;
  static final Map<String, ({WebChipExtractedCssTokens tokens, DateTime at})>
  _originCssCache = {};
  static const Duration _cssCacheTtl = Duration(minutes: 30);

  static void _putOriginCssCache(
    String origin,
    WebChipExtractedCssTokens tokens,
    DateTime now,
  ) {
    _originCssCache.remove(origin);
    _originCssCache[origin] = (tokens: tokens, at: now);
    if (_originCssCache.length > _maxOriginCssCacheEntries) {
      _originCssCache.removeWhere(
        (_, entry) => now.difference(entry.at) >= _cssCacheTtl,
      );
      while (_originCssCache.length > _maxOriginCssCacheEntries) {
        _originCssCache.remove(_originCssCache.keys.first);
      }
    }
  }

  static Future<WebChipExtractedCssTokens?> _extractOrReuseCss({
    required Uri uri,
    required String html,
    required WebChipLiveContext context,
  }) async {
    // Fast path: all 25 built-in sites (and self-hosted hosts aliased to them)
    // already ship static CSS-verified themes, so skip runtime CSS parsing &
    // external stylesheet fetches completely.
    final aliasedPresetId = context.settings.resolveAliasedWebChipPresetId(uri);
    if (WebChipCssExtractor.hasStaticBuiltInTheme(
      uri,
      presetId: aliasedPresetId,
    )) {
      return null;
    }

    final origin = '${uri.scheme}://${uri.host.toLowerCase()}';
    final now = DateTime.now();
    final cached = _originCssCache[origin];
    if (cached != null) {
      if (now.difference(cached.at) < _cssCacheTtl) {
        // Touch LRU order.
        _originCssCache.remove(origin);
        _originCssCache[origin] = cached;
        return cached.tokens;
      }
      _originCssCache.remove(origin);
    }

    var tokens = WebChipCssExtractor.extract(pageUri: uri, html: html);
    final needsStylesheet =
        tokens == null ||
        (tokens.accentArgb == null && tokens.backgroundArgb == null);

    if (needsStylesheet) {
      final cssUri = WebChipCssExtractor.findPrimaryStylesheetUri(uri, html);
      if (cssUri != null) {
        try {
          final cssResp = await context.browserService.fetchWithSession(cssUri);
          if (cssResp.isOk && cssResp.body.isNotEmpty) {
            final enriched = WebChipCssExtractor.extract(
              pageUri: uri,
              html: html,
              cssText: cssResp.body,
            );
            if (enriched != null) tokens = enriched;
          }
        } catch (_) {
          // Non-fatal: keep inline CSS / theme-color tokens if any.
        }
      }
    }

    if (tokens != null) {
      _putOriginCssCache(origin, tokens, DateTime.now());
    }
    return tokens;
  }
}

final class _HtmlMeta {
  const _HtmlMeta({
    this.title,
    this.ogTitle,
    this.ogDescription,
    this.description,
    this.siteName,
    this.author,
  });

  final String? title;
  final String? ogTitle;
  final String? ogDescription;
  final String? description;
  final String? siteName;
  final String? author;
}

_HtmlMeta _extractHtmlMeta(String html) {
  final headSlice = html.length > 32768 ? html.substring(0, 32768) : html;
  final titleMatch = RegExp(
    r'<title[^>]*>([\s\S]*?)</title>',
    caseSensitive: false,
  ).firstMatch(headSlice);
  final rawTitle = titleMatch != null
      ? _decodeHtmlEntities(
          titleMatch.group(1)!.replaceAll(RegExp(r'\s+'), ' ').trim(),
        )
      : null;

  String? metaContent(String attrName, String targetVal) {
    final p1 = RegExp(
      '<meta[^>]+$attrName=["\']$targetVal["\'][^>]+content=["\']([^"\']+)["\']',
      caseSensitive: false,
    );
    final m1 = p1.firstMatch(headSlice);
    if (m1 != null) return _decodeHtmlEntities(m1.group(1)!.trim());
    final p2 = RegExp(
      '<meta[^>]+content=["\']([^"\']+)["\'][^>]+$attrName=["\']$targetVal["\']',
      caseSensitive: false,
    );
    final m2 = p2.firstMatch(headSlice);
    if (m2 != null) return _decodeHtmlEntities(m2.group(1)!.trim());
    return null;
  }

  return _HtmlMeta(
    title: rawTitle != null && rawTitle.isNotEmpty ? rawTitle : null,
    ogTitle: metaContent('property', 'og:title'),
    ogDescription: metaContent('property', 'og:description'),
    description: metaContent('name', 'description'),
    siteName: metaContent('property', 'og:site_name'),
    author: metaContent('name', 'author'),
  );
}

String _decodeHtmlEntities(String text) => text
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&apos;', "'")
    .replaceAll('&nbsp;', ' ');

String? _cleanSnippet(String? raw) {
  if (raw == null) return null;
  final cleaned = raw
      .replaceAll(RegExp(r'<!--[\s\S]*?-->'), ' ')
      .replaceAll(RegExp(r'```[\s\S]*?```'), ' [code] ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (cleaned.isEmpty) return null;
  if (cleaned.length <= 220) return cleaned;
  return '${cleaned.substring(0, 219)}…';
}

String _originOf(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if ((scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty) {
    return uri.origin;
  }
  return '${uri.scheme}://${uri.host}';
}

String _formatCount(int n) {
  if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
  if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
  return '$n';
}
