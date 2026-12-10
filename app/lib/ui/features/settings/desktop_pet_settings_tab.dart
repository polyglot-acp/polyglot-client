import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/pet_runtime_service.dart';
import '../../design/polyglot_theme.dart';
import 'settings_primitives.dart';

/// Settings tab for Polyglot's Godot 4.7+ 3D Desktop Pet companion (`M5`):
/// live runtime control, drag-and-drop `.pet.zip` / `.glb` / `.vrm` pack
/// switcher with recent pack cards, live emote preview, scale & always-on-top,
/// Status HUD anchor, auto-sleep rhythm, opt-in notification audio, and
/// collapsible runtime path overrides.
final class DesktopPetSettingsTab extends StatefulWidget {
  const DesktopPetSettingsTab({
    super.key,
    required this.settingsService,
    required this.petRuntimeService,
    this.droppedFilesStream,
  });

  final SettingsService settingsService;
  final PetRuntimeService petRuntimeService;

  /// Optional OS drag-and-drop stream forwarded from [AppShell] so users can
  /// drop `.pet.zip` / `.glb` / `.vrm` / pack folders to switch live.
  final Stream<List<String>>? droppedFilesStream;

  static String godotInstallCommand({bool? isMacOS}) =>
      (isMacOS ?? Platform.isMacOS)
      ? 'brew install --cask godot'
      : 'winget install --id GodotEngine.GodotEngine -e --accept-source-agreements --accept-package-agreements';

  /// Returns `true` when [rawPath] is a supported pet pack bundle, model file,
  /// or unpacked directory containing `pet.json` / model files.
  static bool isSupportedPetPackPath(String rawPath) {
    final clean = rawPath.trim();
    if (clean.isEmpty) return false;
    final low = clean.toLowerCase();
    if (low.endsWith('.pet.zip') ||
        low.endsWith('.zip') ||
        low.endsWith('.glb') ||
        low.endsWith('.gltf') ||
        low.endsWith('.vrm')) {
      return File(clean).existsSync();
    }
    final dir = Directory(clean);
    if (!dir.existsSync()) return false;
    return File(p.join(clean, 'pet.json')).existsSync() ||
        File(p.join(clean, 'model.glb')).existsSync() ||
        File(p.join(clean, 'character.glb')).existsSync() ||
        File(p.join(clean, 'model.vrm')).existsSync();
  }

  /// Friendly display label for a pack path (reading `pet.json["name"]` for
  /// unpacked folders without blocking on zip extraction).
  static String describePackName(String rawPath) {
    final clean = rawPath.trim();
    if (clean.isEmpty) return '';
    final manifestFile = File(p.join(clean, 'pet.json'));
    if (manifestFile.existsSync()) {
      try {
        final decoded = jsonDecode(manifestFile.readAsStringSync());
        if (decoded is Map) {
          final name = (decoded['name'] as String?)?.trim() ?? '';
          if (name.isNotEmpty) return name;
        }
      } catch (_) {}
    }
    var base = p.basename(clean);
    if (base.toLowerCase().endsWith('.pet.zip')) {
      base = base.substring(0, base.length - '.pet.zip'.length);
    }
    return base;
  }

  static String describePackFormat(String rawPath) {
    final low = rawPath.trim().toLowerCase();
    if (low.endsWith('.vrm')) return 'VRM';
    if (low.endsWith('.glb') || low.endsWith('.gltf')) return 'GLB';
    if (low.endsWith('.zip')) return 'ZIP';
    return 'PACK';
  }

  @override
  State<DesktopPetSettingsTab> createState() => _DesktopPetSettingsTabState();
}

final class _DesktopPetSettingsTabState extends State<DesktopPetSettingsTab> {
  late final TextEditingController _godotPathController;
  late final TextEditingController _runtimePathController;
  late final TextEditingController _hudScriptController;
  late final TextEditingController _scaleController;
  late final FocusNode _godotFocusNode;
  late final FocusNode _runtimeFocusNode;
  late final FocusNode _hudScriptFocusNode;
  late final FocusNode _scaleFocusNode;
  late Listenable _mergedListenable;
  StreamSubscription<List<String>>? _dropSub;

  double? _draggingScale;
  bool _advancedExpanded = false;
  String? _notice;
  SettingsTone _noticeTone = SettingsTone.accent;

  @override
  void initState() {
    super.initState();
    final s = widget.settingsService.settings;
    _godotPathController = TextEditingController(text: s.petGodotPath);
    _runtimePathController = TextEditingController(text: s.petRuntimePath);
    _hudScriptController = TextEditingController(text: s.petHudScriptPath);
    _scaleController = TextEditingController(
      text: _formatScalePercent(s.petScale),
    );
    _godotFocusNode = FocusNode()..addListener(_onGodotFocusChanged);
    _runtimeFocusNode = FocusNode()..addListener(_onRuntimeFocusChanged);
    _hudScriptFocusNode = FocusNode()..addListener(_onHudScriptFocusChanged);
    _scaleFocusNode = FocusNode()..addListener(_onScaleFocusChanged);
    _mergedListenable = Listenable.merge([
      widget.settingsService,
      widget.petRuntimeService,
    ]);
    _dropSub = widget.droppedFilesStream?.listen(_handleDroppedPaths);
    _advancedExpanded =
        widget.petRuntimeService.resolvedGodotPath == null ||
        widget.petRuntimeService.resolvedRuntimeDir == null;
  }

  @override
  void didUpdateWidget(covariant DesktopPetSettingsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settingsService != widget.settingsService ||
        oldWidget.petRuntimeService != widget.petRuntimeService) {
      _mergedListenable = Listenable.merge([
        widget.settingsService,
        widget.petRuntimeService,
      ]);
    }
    if (oldWidget.droppedFilesStream != widget.droppedFilesStream) {
      unawaited(_dropSub?.cancel());
      _dropSub = widget.droppedFilesStream?.listen(_handleDroppedPaths);
    }
  }

  @override
  void dispose() {
    unawaited(_dropSub?.cancel());
    _godotFocusNode
      ..removeListener(_onGodotFocusChanged)
      ..dispose();
    _runtimeFocusNode
      ..removeListener(_onRuntimeFocusChanged)
      ..dispose();
    _hudScriptFocusNode
      ..removeListener(_onHudScriptFocusChanged)
      ..dispose();
    _scaleFocusNode
      ..removeListener(_onScaleFocusChanged)
      ..dispose();
    _godotPathController.dispose();
    _runtimePathController.dispose();
    _hudScriptController.dispose();
    _scaleController.dispose();
    super.dispose();
  }

  void _handleDroppedPaths(List<String> paths) {
    if (!mounted || paths.isEmpty) return;
    for (final candidate in paths) {
      if (DesktopPetSettingsTab.isSupportedPetPackPath(candidate)) {
        unawaited(_applyPackPath(candidate));
        return;
      }
    }
  }

  void _onGodotFocusChanged() {
    if (!_godotFocusNode.hasFocus) {
      unawaited(_saveGodotPath(_godotPathController.text));
    }
  }

  void _onRuntimeFocusChanged() {
    if (!_runtimeFocusNode.hasFocus) {
      unawaited(_saveRuntimePath(_runtimePathController.text));
    }
  }

  void _onHudScriptFocusChanged() {
    if (!_hudScriptFocusNode.hasFocus) {
      unawaited(_saveHudScriptPath(_hudScriptController.text));
    }
  }

  void _onScaleFocusChanged() {
    if (!_scaleFocusNode.hasFocus) {
      _commitScaleText(_scaleController.text);
    }
  }

  Future<void> _toggleEnabled(bool enabled) async {
    await widget.settingsService.setPetEnabled(enabled);
    if (enabled) {
      final ok = await widget.petRuntimeService.start();
      if (!mounted) return;
      if (!ok) {
        setState(() {
          _noticeTone = SettingsTone.danger;
          _notice =
              widget.petRuntimeService.lastError ??
              context.l10n.petNoticeLaunchFailed;
          _advancedExpanded = true;
        });
      } else {
        setState(() => _notice = null);
      }
    } else {
      await widget.petRuntimeService.stop();
      if (mounted) setState(() => _notice = null);
    }
  }

  Future<void> _launchOrStop() async {
    if (widget.petRuntimeService.isRunning) {
      await widget.petRuntimeService.stop();
      if (mounted) setState(() => _notice = null);
      return;
    }
    final ok = await widget.petRuntimeService.start();
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _noticeTone = SettingsTone.danger;
        _notice =
            widget.petRuntimeService.lastError ??
            context.l10n.petNoticeLaunchFailed;
        _advancedExpanded = true;
      });
    } else {
      setState(() => _notice = null);
    }
  }

  Future<void> _restart() async {
    final ok = await widget.petRuntimeService.restart();
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _noticeTone = ok ? SettingsTone.success : SettingsTone.danger;
      _notice = ok
          ? l10n.petNoticeRestarted
          : (widget.petRuntimeService.lastError ?? l10n.petNoticeLaunchFailed);
    });
  }

  Future<void> _resetPosition() async {
    await widget.petRuntimeService.resetWindowPosition();
    if (!mounted) return;
    setState(() {
      _noticeTone = SettingsTone.neutral;
      _notice = context.l10n.petNoticePositionReset;
    });
  }

  Future<void> _choosePackFile() async {
    final file = await openFile(
      acceptedTypeGroups: const <XTypeGroup>[
        XTypeGroup(
          label: 'Pet Pack',
          extensions: <String>['zip', 'glb', 'gltf', 'vrm'],
        ),
      ],
    );
    if (file == null || !mounted) return;
    await _applyPackPath(file.path);
  }

  Future<void> _choosePackFolder() async {
    final current = widget.settingsService.settings.petPackPath.trim();
    final initialDir = current.isNotEmpty && Directory(current).existsSync()
        ? current
        : (current.isNotEmpty && File(current).existsSync()
              ? p.dirname(current)
              : null);
    final dir = await getDirectoryPath(initialDirectory: initialDir);
    if (dir == null || !mounted) return;
    await _applyPackPath(dir);
  }

  Future<void> _applyPackPath(String path) async {
    final clean = path.trim();
    await widget.settingsService.setPetConfig(packPath: clean);
    if (clean.isNotEmpty) {
      await widget.settingsService.recordRecentPetPack(clean);
    }
    var hotSwapped = false;
    if (widget.petRuntimeService.isConnected) {
      hotSwapped = widget.petRuntimeService.hotSwapPack(clean);
    } else if (widget.petRuntimeService.isRunning) {
      await widget.petRuntimeService.restart();
    }
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _noticeTone = SettingsTone.success;
      _notice = hotSwapped
          ? l10n.petNoticeSwitchedLive
          : l10n.petNoticePackUpdated;
    });
  }

  Future<void> _setPreset(String preset) async {
    await widget.settingsService.setPetConfig(preset: preset);
    if (widget.petRuntimeService.isConnected) {
      widget.petRuntimeService.sendConfigPatch(<String, Object?>{
        'preset': preset,
      });
    }
  }

  Future<void> _setScale(double scale) async {
    final clamped = scale.clamp(
      AppSettings.minPetScale,
      AppSettings.maxPetScale,
    );
    await widget.settingsService.setPetConfig(scale: clamped);
    if (widget.petRuntimeService.isConnected) {
      widget.petRuntimeService.setScale(clamped);
    }
  }

  void _commitScaleText(String raw) {
    final cleaned = raw.trim().replaceAll('%', '').trim();
    final parsedPct = double.tryParse(cleaned);
    if (parsedPct == null || !parsedPct.isFinite) {
      final cur = widget.settingsService.settings.petScale;
      _scaleController.text = _formatScalePercent(cur);
      return;
    }
    final clamped = (parsedPct / 100.0).clamp(
      AppSettings.minPetScale,
      AppSettings.maxPetScale,
    );
    final formatted = _formatScalePercent(clamped);
    if (_scaleController.text != formatted) {
      _scaleController.text = formatted;
    }
    if ((clamped - widget.settingsService.settings.petScale).abs() > 0.0005) {
      unawaited(_setScale(clamped));
    }
  }

  void _handleScaleSliderChanged(double rawPercent) {
    final clamped = (rawPercent / 100.0).clamp(
      AppSettings.minPetScale,
      AppSettings.sliderMaxPetScale,
    );
    final roundedPct = (clamped * 100.0).round();
    final snapped = roundedPct / 100.0;
    final prevPct = ((_draggingScale ?? widget.settingsService.settings.petScale) * 100.0).round();
    setState(() => _draggingScale = snapped);
    _scaleController.text = '$roundedPct';
    if (roundedPct != prevPct && widget.petRuntimeService.isConnected) {
      widget.petRuntimeService.setScale(snapped);
    }
  }

  void _handleScaleSliderChangeEnd(double rawPercent) {
    final clamped = (rawPercent / 100.0).clamp(
      AppSettings.minPetScale,
      AppSettings.sliderMaxPetScale,
    );
    final snapped = (clamped * 100.0).round() / 100.0;
    setState(() => _draggingScale = null);
    _scaleController.text = _formatScalePercent(snapped);
    unawaited(_setScale(snapped));
  }

  Future<void> _setAlwaysOnTop(bool alwaysOnTop) async {
    await widget.settingsService.setPetConfig(alwaysOnTop: alwaysOnTop);
    if (widget.petRuntimeService.isConnected) {
      widget.petRuntimeService.setAlwaysOnTop(alwaysOnTop);
    }
  }

  Future<void> _setHudAnchor(String anchor) async {
    await widget.settingsService.setPetConfig(hudAnchor: anchor);
    if (widget.petRuntimeService.isConnected) {
      if (anchor.isNotEmpty) {
        widget.petRuntimeService.setHudAnchor(anchor);
      } else {
        widget.petRuntimeService.hotSwapPack(
          widget.settingsService.settings.petPackPath,
        );
      }
    }
  }

  Future<void> _setSleepMinutes(int minutes) async {
    await widget.settingsService.setPetConfig(sleepMinutes: minutes);
    widget.petRuntimeService.pushCurrentStatus();
  }

  Future<void> _setAudioEnabled(bool enabled) async {
    await widget.settingsService.setPetConfig(audioEnabled: enabled);
    if (widget.petRuntimeService.isConnected) {
      widget.petRuntimeService.setAudioConfig(enabled: enabled);
    }
  }

  Future<void> _setAudioMuteFocused(bool mute) async {
    await widget.settingsService.setPetConfig(audioMuteWhenFocused: mute);
    if (widget.petRuntimeService.isConnected) {
      widget.petRuntimeService.setAudioConfig(muteWhenFocused: mute);
    }
  }

  Future<void> _setAudioVolume(double volume) async {
    await widget.settingsService.setPetConfig(audioVolume: volume);
    if (widget.petRuntimeService.isConnected) {
      widget.petRuntimeService.setAudioConfig(volume: volume);
    }
  }

  Future<void> _saveGodotPath(String raw) async {
    final clean = raw.trim();
    if (clean == widget.settingsService.settings.petGodotPath) return;
    await widget.settingsService.setPetConfig(godotPath: clean);
  }

  Future<void> _saveRuntimePath(String raw) async {
    final clean = raw.trim();
    if (clean == widget.settingsService.settings.petRuntimePath) return;
    await widget.settingsService.setPetConfig(runtimePath: clean);
  }

  Future<void> _saveHudScriptPath(String raw) async {
    final clean = raw.trim();
    if (clean == widget.settingsService.settings.petHudScriptPath) return;
    await widget.settingsService.setPetConfig(hudScriptPath: clean);
    if (widget.petRuntimeService.isConnected) {
      widget.petRuntimeService.setHudScript(clean);
    }
  }

  Future<void> _browseGodotExecutable() async {
    final file = await openFile(
      confirmButtonText: context.l10n.commonSelectExecutable,
    );
    if (file == null || !mounted) return;
    _godotPathController.text = file.path;
    await _saveGodotPath(file.path);
  }

  Future<void> _browseRuntimeDir() async {
    final dir = await getDirectoryPath(
      initialDirectory: _runtimePathController.text.trim().isNotEmpty
          ? _runtimePathController.text.trim()
          : null,
    );
    if (dir == null || !mounted) return;
    _runtimePathController.text = dir;
    await _saveRuntimePath(dir);
  }

  Future<void> _browseHudScript() async {
    final file = await openFile(
      acceptedTypeGroups: const <XTypeGroup>[
        XTypeGroup(label: 'GDScript', extensions: <String>['gd']),
      ],
    );
    if (file == null || !mounted) return;
    _hudScriptController.text = file.path;
    await _saveHudScriptPath(file.path);
  }

  Future<void> _copyInstallCommand() async {
    final cmd = DesktopPetSettingsTab.godotInstallCommand();
    await Clipboard.setData(ClipboardData(text: cmd));
    if (!mounted) return;
    setState(() {
      _noticeTone = SettingsTone.accent;
      _notice = context.l10n.petNoticeCopiedCmd(cmd);
    });
  }

  void _syncControllers(AppSettings settings) {
    if (!_godotFocusNode.hasFocus &&
        _godotPathController.text != settings.petGodotPath) {
      _godotPathController.text = settings.petGodotPath;
    }
    if (!_runtimeFocusNode.hasFocus &&
        _runtimePathController.text != settings.petRuntimePath) {
      _runtimePathController.text = settings.petRuntimePath;
    }
    if (!_hudScriptFocusNode.hasFocus &&
        _hudScriptController.text != settings.petHudScriptPath) {
      _hudScriptController.text = settings.petHudScriptPath;
    }
    final expectedScaleText = _formatScalePercent(settings.petScale);
    if (!_scaleFocusNode.hasFocus &&
        _draggingScale == null &&
        _scaleController.text != expectedScaleText) {
      _scaleController.text = expectedScaleText;
    }
  }

  static String _formatScalePercent(double value) =>
      '${(value * 100.0).round()}';

  static double _nearestVolumePreset(double value) {
    const presets = <double>[0.3, 0.6, 0.9];
    var best = presets[1];
    var bestDiff = (value - best).abs();
    for (final cand in presets) {
      final d = (value - cand).abs();
      if (d < bestDiff) {
        best = cand;
        bestDiff = d;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;

    return ListenableBuilder(
      listenable: _mergedListenable,
      builder: (context, _) {
        final settings = widget.settingsService.settings;
        final pet = widget.petRuntimeService;
        final meta = pet.runtimeMeta;
        _syncControllers(settings);

        final resolvedGodot = pet.resolvedGodotPath;
        final resolvedRuntime = pet.resolvedRuntimeDir;

        final (statusLabel, statusTone, showDot) = pet.isConnected
            ? (l10n.petStatusConnected, SettingsTone.success, true)
            : pet.isStarting
            ? (l10n.petStatusStarting, SettingsTone.accent, true)
            : pet.isRunning
            ? (l10n.petStatusRunning, SettingsTone.warning, true)
            : (l10n.petStatusOff, SettingsTone.neutral, false);

        final packPath = settings.petPackPath.trim();
        final packTitle = packPath.isEmpty
            ? l10n.petPackBuiltInName
            : (meta != null &&
                      meta.packPath == packPath &&
                      meta.displayName.isNotEmpty
                  ? meta.displayName
                  : DesktopPetSettingsTab.describePackName(packPath));
        final packSubtitle = packPath.isEmpty
            ? l10n.petPackBuiltInSub
            : packPath;

        final libraryPacks = <String>[
          if (packPath.isNotEmpty) packPath,
          for (final recent in settings.petRecentPacks)
            if (recent.trim().isNotEmpty && recent.trim() != packPath)
              recent.trim(),
        ];

        final sleepPreset = const [0, 5, 10, 15].contains(settings.petSleepMinutes)
            ? settings.petSleepMinutes
            : 10;

        final anchorChoices = <(String, String)>[
          ('', l10n.petAnchorAuto),
          ('head_left', l10n.petAnchorHeadLeft),
          ('head_right', l10n.petAnchorHeadRight),
          ('shoulder_left', l10n.petAnchorShoulderLeft),
          ('bottom_center', l10n.petAnchorBottomCenter),
          ('hidden', l10n.petAnchorHidden),
        ];

        final activeError = pet.lastError;
        final emotes = meta?.emotes ?? const <PetEmoteInfo>[];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_notice != null) ...[
              SettingsNoticeBanner(
                message: _notice!,
                tone: _noticeTone,
                onDismiss: () => setState(() => _notice = null),
              ),
              const SizedBox(height: 12),
            ] else if (activeError != null && activeError.isNotEmpty) ...[
              SettingsNoticeBanner(
                message: activeError,
                tone: SettingsTone.danger,
              ),
              const SizedBox(height: 12),
            ],
            if (resolvedGodot == null) ...[
              SettingsNoticeBanner(
                message: l10n.petGodotMissingBanner,
                tone: SettingsTone.warning,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  SettingsButton(
                    label: l10n.petBtnCopyInstallCmd,
                    icon: Icons.content_copy_rounded,
                    variant: SettingsButtonVariant.secondary,
                    compact: true,
                    onTap: () => unawaited(_copyInstallCommand()),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],

            // 1. Companion Runtime
            SettingsSectionCard(
              title: l10n.petCardRuntimeTitle,
              description: l10n.petCardRuntimeDesc,
              trailing: SettingsStatusBadge(
                label: statusLabel,
                tone: statusTone,
                showDot: showDot,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingsToggleRow(
                    title: l10n.petToggleEnableTitle,
                    subtitle: l10n.petToggleEnableSubtitle,
                    value: settings.petEnabled,
                    onChanged: (v) => unawaited(_toggleEnabled(v)),
                  ),
                  const SettingsCardDivider(),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      SettingsButton(
                        label: pet.isRunning
                            ? l10n.petBtnStop
                            : l10n.petBtnLaunch,
                        icon: pet.isRunning
                            ? Icons.stop_rounded
                            : Icons.play_arrow_rounded,
                        variant: pet.isRunning
                            ? SettingsButtonVariant.danger
                            : SettingsButtonVariant.primary,
                        loading: pet.isStarting,
                        onTap: () => unawaited(_launchOrStop()),
                      ),
                      if (pet.isRunning)
                        SettingsButton(
                          label: l10n.petBtnRestart,
                          icon: Icons.refresh_rounded,
                          variant: SettingsButtonVariant.secondary,
                          onTap: () => unawaited(_restart()),
                        ),
                      SettingsButton(
                        label: l10n.petBtnResetPosition,
                        icon: Icons.my_location_rounded,
                        variant: SettingsButtonVariant.quiet,
                        onTap:
                            (settings.petWindowX != null ||
                                settings.petWindowY != null ||
                                pet.isConnected)
                            ? () => unawaited(_resetPosition())
                            : null,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SettingsNoticeBanner(
                    message: l10n.petTipSpatialWorkflow,
                    tone: SettingsTone.neutral,
                    icon: Icons.tips_and_updates_outlined,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // 2. Character Pack Library, Drag-and-Drop & Emote Preview
            SettingsSectionCard(
              title: l10n.petCardPackTitle,
              description: l10n.petCardPackDesc,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: colors.bgCanvas,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: colors.borderSubtle.withValues(alpha: 0.7),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          packPath.isEmpty
                              ? Icons.pets_rounded
                              : Icons.inventory_2_outlined,
                          size: 16,
                          color: colors.accentPrimary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                packTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: PolyglotTypography.uiLabel(
                                  colors.textPrimary,
                                  size: 12.5,
                                  weight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                packSubtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: packPath.isEmpty
                                    ? PolyglotTypography.uiLabel(
                                        colors.textMuted,
                                        size: 11,
                                        weight: FontWeight.w400,
                                      )
                                    : PolyglotTypography.mono(
                                        colors.textMuted,
                                        size: 10.5,
                                      ),
                              ),
                            ],
                          ),
                        ),
                        if (packPath.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          SettingsStatusBadge(
                            label: DesktopPetSettingsTab.describePackFormat(
                              packPath,
                            ),
                            tone: SettingsTone.accent,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      SettingsButton(
                        label: l10n.petBtnChoosePack,
                        icon: Icons.folder_zip_outlined,
                        variant: SettingsButtonVariant.secondary,
                        onTap: () => unawaited(_choosePackFile()),
                      ),
                      SettingsButton(
                        label: l10n.petBtnChooseFolder,
                        icon: Icons.folder_open_outlined,
                        variant: SettingsButtonVariant.secondary,
                        onTap: () => unawaited(_choosePackFolder()),
                      ),
                      if (packPath.isNotEmpty)
                        SettingsButton(
                          label: l10n.petBtnUseBuiltIn,
                          icon: Icons.restart_alt_rounded,
                          variant: SettingsButtonVariant.quiet,
                          onTap: () => unawaited(_applyPackPath('')),
                        ),
                    ],
                  ),
                  if (libraryPacks.isNotEmpty) ...[
                    const SettingsCardDivider(),
                    Text(
                      l10n.petLabelRecentPacks,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        SettingsFilterChip(
                          label: l10n.petPackBuiltInName,
                          selected: packPath.isEmpty,
                          leading: Icon(
                            Icons.pets_rounded,
                            size: 12,
                            color: packPath.isEmpty
                                ? colors.accentPrimary
                                : colors.textMuted,
                          ),
                          onTap: () => unawaited(_applyPackPath('')),
                        ),
                        for (final item in libraryPacks)
                          SettingsFilterChip(
                            label: DesktopPetSettingsTab.describePackName(item),
                            tooltip: item,
                            selected: packPath == item,
                            onTap: () => unawaited(_applyPackPath(item)),
                            onRemove: packPath == item
                                ? null
                                : () => unawaited(
                                    widget.settingsService.removeRecentPetPack(
                                      item,
                                    ),
                                  ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  Text(
                    l10n.petDropzoneHint,
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 11,
                      weight: FontWeight.w400,
                    ),
                  ),
                  if (pet.isConnected && emotes.isNotEmpty) ...[
                    const SettingsCardDivider(),
                    Text(
                      l10n.petLabelEmotePreview,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final emote in emotes.take(18))
                          SettingsFilterChip(
                            label: emote.label.isNotEmpty
                                ? emote.label
                                : emote.id,
                            onTap: () => pet.previewEmote(emote.id),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),

            // 3. Display, Size & Rhythm
            SettingsSectionCard(
              title: l10n.petCardBehaviorTitle,
              description: l10n.petCardBehaviorDesc,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.petLabelPreset,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                      SettingsSegmentedControl<String>(
                        value: const ['eco', 'balanced', 'high'].contains(
                              settings.petPreset,
                            )
                            ? settings.petPreset
                            : 'balanced',
                        items: [
                          ('eco', l10n.petPresetEco),
                          ('balanced', l10n.petPresetBalanced),
                          ('high', l10n.petPresetHigh),
                        ],
                        onChanged: (v) => unawaited(_setPreset(v)),
                      ),
                    ],
                  ),
                  const SettingsCardDivider(),
                  Row(
                    children: [
                      Text(
                        l10n.petLabelScale,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12.5,
                          weight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            activeTrackColor: colors.accentPrimary,
                            inactiveTrackColor: colors.borderSubtle.withValues(
                              alpha: 0.7,
                            ),
                            thumbColor: colors.accentPrimary,
                            overlayColor: colors.accentPrimary.withValues(
                              alpha: 0.14,
                            ),
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6.5,
                            ),
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 13,
                            ),
                            showValueIndicator: ShowValueIndicator.never,
                          ),
                          child: Slider(
                            key: const Key('petScaleSlider'),
                            value: ((_draggingScale ?? settings.petScale) * 100.0)
                                .clamp(0.0, 200.0),
                            min: 0.0,
                            max: 200.0,
                            divisions: 200,
                            onChanged: _handleScaleSliderChanged,
                            onChangeEnd: _handleScaleSliderChangeEnd,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 72,
                        height: 28,
                        child: TextField(
                          key: const Key('petScalePercentInput'),
                          controller: _scaleController,
                          focusNode: _scaleFocusNode,
                          keyboardType: TextInputType.number,
                          textAlign: TextAlign.right,
                          inputFormatters: <TextInputFormatter>[
                            FilteringTextInputFormatter.digitsOnly,
                            LengthLimitingTextInputFormatter(3),
                          ],
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12,
                            weight: FontWeight.w500,
                          ).copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 6,
                            ),
                            suffixText: '%',
                            suffixStyle: PolyglotTypography.uiLabel(
                              colors.textMuted,
                              size: 11.5,
                              weight: FontWeight.w500,
                            ),
                            filled: true,
                            fillColor: colors.bgSubtle,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(7),
                              borderSide: BorderSide(
                                color: colors.borderSubtle.withValues(
                                  alpha: 0.7,
                                ),
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(7),
                              borderSide: BorderSide(
                                color: colors.borderSubtle.withValues(
                                  alpha: 0.7,
                                ),
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(7),
                              borderSide: BorderSide(
                                color: colors.accentPrimary,
                                width: 1.2,
                              ),
                            ),
                          ),
                          onSubmitted: _commitScaleText,
                        ),
                      ),
                    ],
                  ),
                  const SettingsCardDivider(),
                  SettingsToggleRow(
                    title: l10n.petAlwaysOnTopTitle,
                    subtitle: l10n.petAlwaysOnTopSubtitle,
                    value: settings.petAlwaysOnTop,
                    onChanged: (v) => unawaited(_setAlwaysOnTop(v)),
                  ),
                  const SettingsCardDivider(),
                  Text(
                    l10n.petLabelHudAnchor,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12.5,
                      weight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final (value, label) in anchorChoices)
                        SettingsFilterChip(
                          label: label,
                          selected: settings.petHudAnchor == value,
                          onTap: () => unawaited(_setHudAnchor(value)),
                        ),
                    ],
                  ),
                  const SettingsCardDivider(),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.petLabelAutoSleep,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                      SettingsSegmentedControl<int>(
                        value: sleepPreset,
                        items: [
                          (0, l10n.petSleepOff),
                          (5, l10n.petSleepMinutes(5)),
                          (10, l10n.petSleepMinutes(10)),
                          (15, l10n.petSleepMinutes(15)),
                        ],
                        onChanged: (v) => unawaited(_setSleepMinutes(v)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // 4. Optional Audio & Notification Chimes (Off by Default)
            SettingsSectionCard(
              title: l10n.petCardAudioTitle,
              description: l10n.petCardAudioDesc,
              trailing: pet.isConnected
                  ? SettingsStatusBadge(
                      label: (meta?.hasAudio == true)
                          ? l10n.petBadgePackAudio
                          : l10n.petBadgeSoftChime,
                      tone: (meta?.hasAudio == true)
                          ? SettingsTone.accent
                          : SettingsTone.neutral,
                    )
                  : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingsToggleRow(
                    title: l10n.petAudioEnableTitle,
                    subtitle: l10n.petAudioEnableSubtitle,
                    value: settings.petAudioEnabled,
                    onChanged: (v) => unawaited(_setAudioEnabled(v)),
                  ),
                  if (settings.petAudioEnabled) ...[
                    const SettingsCardDivider(),
                    SettingsToggleRow(
                      title: l10n.petAudioMuteFocusedTitle,
                      subtitle: l10n.petAudioMuteFocusedSubtitle,
                      value: settings.petAudioMuteWhenFocused,
                      onChanged: (v) => unawaited(_setAudioMuteFocused(v)),
                    ),
                    const SettingsCardDivider(),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.petLabelAudioVolume,
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 12.5,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                        SettingsSegmentedControl<double>(
                          value: _nearestVolumePreset(settings.petAudioVolume),
                          items: const [
                            (0.3, '30%'),
                            (0.6, '60%'),
                            (0.9, '90%'),
                          ],
                          onChanged: (v) => unawaited(_setAudioVolume(v)),
                        ),
                        if (pet.isConnected) ...[
                          const SizedBox(width: 8),
                          SettingsButton(
                            label: l10n.petBtnTestChime,
                            icon: Icons.volume_up_outlined,
                            variant: SettingsButtonVariant.quiet,
                            compact: true,
                            onTap: () => pet.setAudioConfig(testChime: true),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),

            // 5. Advanced Runtime Paths & Overrides (collapsible)
            SettingsSectionCard(
              title: l10n.petCardAdvancedTitle,
              description: l10n.petCardAdvancedDesc,
              trailing: SettingsIconButton(
                icon: _advancedExpanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                onTap: () =>
                    setState(() => _advancedExpanded = !_advancedExpanded),
              ),
              child: !_advancedExpanded
                  ? Row(
                      children: [
                        SettingsStatusBadge(
                          label:
                              'Godot · ${resolvedGodot != null ? l10n.petBadgeDetected : l10n.petBadgeMissing}',
                          tone: resolvedGodot != null
                              ? SettingsTone.success
                              : SettingsTone.warning,
                          showDot: true,
                        ),
                        const SizedBox(width: 8),
                        SettingsStatusBadge(
                          label:
                              'pet_runtime · ${resolvedRuntime != null ? l10n.petBadgeDetected : l10n.petBadgeMissing}',
                          tone: resolvedRuntime != null
                              ? SettingsTone.success
                              : SettingsTone.warning,
                          showDot: true,
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _PathFieldRow(
                          label: l10n.petLabelGodotPath,
                          detectedPath: resolvedGodot,
                          detectedBadge: l10n.petBadgeDetected,
                          missingBadge: l10n.petBadgeMissing,
                          controller: _godotPathController,
                          focusNode: _godotFocusNode,
                          hintText: resolvedGodot ?? l10n.petHintGodotAuto,
                          browseLabel: l10n.petBtnBrowse,
                          onSubmitted: (v) => unawaited(_saveGodotPath(v)),
                          onCleared: () => unawaited(_saveGodotPath('')),
                          onBrowse: () => unawaited(_browseGodotExecutable()),
                        ),
                        const SizedBox(height: 12),
                        _PathFieldRow(
                          label: l10n.petLabelRuntimePath,
                          detectedPath: resolvedRuntime,
                          detectedBadge: l10n.petBadgeDetected,
                          missingBadge: l10n.petBadgeMissing,
                          controller: _runtimePathController,
                          focusNode: _runtimeFocusNode,
                          hintText: resolvedRuntime ?? l10n.petHintRuntimeAuto,
                          browseLabel: l10n.petBtnBrowse,
                          onSubmitted: (v) => unawaited(_saveRuntimePath(v)),
                          onCleared: () => unawaited(_saveRuntimePath('')),
                          onBrowse: () => unawaited(_browseRuntimeDir()),
                        ),
                        const SizedBox(height: 12),
                        _PathFieldRow(
                          label: l10n.petLabelHudScriptPath,
                          controller: _hudScriptController,
                          focusNode: _hudScriptFocusNode,
                          hintText: l10n.petHintHudScriptAuto,
                          browseLabel: l10n.petBtnBrowse,
                          onSubmitted: (v) => unawaited(_saveHudScriptPath(v)),
                          onCleared: () => unawaited(_saveHudScriptPath('')),
                          onBrowse: () => unawaited(_browseHudScript()),
                        ),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }
}

final class _PathFieldRow extends StatelessWidget {
  const _PathFieldRow({
    required this.label,
    required this.controller,
    required this.focusNode,
    required this.hintText,
    required this.browseLabel,
    required this.onSubmitted,
    required this.onCleared,
    required this.onBrowse,
    this.detectedPath,
    this.detectedBadge,
    this.missingBadge,
  });

  final String label;
  final TextEditingController controller;
  final FocusNode focusNode;
  final String hintText;
  final String browseLabel;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onCleared;
  final VoidCallback onBrowse;
  final String? detectedPath;
  final String? detectedBadge;
  final String? missingBadge;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 11,
                  weight: FontWeight.w500,
                ),
              ),
            ),
            if (detectedBadge != null && missingBadge != null)
              SettingsStatusBadge(
                label: detectedPath != null ? detectedBadge! : missingBadge!,
                tone: detectedPath != null
                    ? SettingsTone.success
                    : SettingsTone.warning,
                showDot: true,
              ),
          ],
        ),
        const SizedBox(height: 5),
        Row(
          children: [
            Expanded(
              child: SettingsTextField(
                controller: controller,
                focusNode: focusNode,
                hintText: hintText,
                mono: true,
                showClear: true,
                onSubmitted: onSubmitted,
                onChanged: (v) {
                  if (v.isEmpty) onCleared();
                },
              ),
            ),
            const SizedBox(width: 8),
            SettingsButton(
              label: browseLabel,
              variant: SettingsButtonVariant.secondary,
              onTap: onBrowse,
            ),
          ],
        ),
      ],
    );
  }
}
