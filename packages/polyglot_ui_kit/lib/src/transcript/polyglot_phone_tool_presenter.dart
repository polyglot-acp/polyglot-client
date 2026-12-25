import 'polyglot_tool_models.dart';
import 'polyglot_tool_payload_reader.dart';

/// Internal presenter for Polyglot Phone-Use (`pu_*`) MCP control tools,
/// delegated from `PolyglotToolPresenter`.
abstract final class PolyglotPhoneToolPresenter {
  static PolyglotToolPresentation present(
    String canonical, {
    required List<Map<Object?, Object?>> inMaps,
    required List<Map<Object?, Object?>> outMaps,
  }) {
    final allMaps = <Map<Object?, Object?>>[...inMaps, ...outMaps];
    switch (canonical) {
      case 'pu_screenshot':
        final width = PolyglotToolPayloadReader.firstInt(
          outMaps,
          const ['width', 'w'],
        );
        final height = PolyglotToolPayloadReader.firstInt(
          outMaps,
          const ['height', 'h'],
        );
        final dims = width != null && height != null ? '$width×$height' : null;
        final device = PolyglotToolPayloadReader.firstString(
          allMaps,
          const ['device', 'deviceId', 'serial'],
        );
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.deviceControl,
          badgeLabel: 'PHONE',
          title: 'Screenshot',
          summary: dims ?? device,
          accent: PolyglotToolAccent.secondary,
          iconKind: PolyglotToolIconKind.phoneScreenshot,
          metadataChips: List<String>.unmodifiable(<String>[
            ?dims,
            if (device != null && device != dims) device,
          ]),
        );

      case 'pu_click':
        final (x, y) = _extractCoords(inMaps);
        final label = PolyglotToolPayloadReader.firstString(
          inMaps,
          const ['label', 'text', 'element', 'description', 'target'],
        );
        final longPress = PolyglotToolPayloadReader.firstBool(
          inMaps,
          const ['longPress', 'long_press'],
        );
        final doubleTap = PolyglotToolPayloadReader.firstBool(
          inMaps,
          const ['doubleTap', 'double_tap'],
        );
        final actionTitle = longPress == true
            ? 'Long-press'
            : (doubleTap == true ? 'Double-tap' : 'Tap');
        final coords = x != null && y != null ? '($x, $y)' : null;
        final summary = label != null && coords != null
            ? '${PolyglotToolPayloadReader.truncateSingleLine(label, 28)} $coords'
            : (label != null
                  ? PolyglotToolPayloadReader.truncateSingleLine(label, 36)
                  : coords);
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.deviceControl,
          badgeLabel: 'PHONE',
          title: actionTitle,
          summary: summary,
          accent: PolyglotToolAccent.secondary,
          iconKind: PolyglotToolIconKind.phoneTap,
          metadataChips: List<String>.unmodifiable(<String>[?coords]),
        );

      case 'pu_swipe':
        final direction = PolyglotToolPayloadReader.firstString(
          inMaps,
          const ['direction', 'dir'],
        );
        final x1 = PolyglotToolPayloadReader.firstInt(
          inMaps,
          const ['startX', 'start_x', 'x1', 'fromX', 'from_x'],
        );
        final y1 = PolyglotToolPayloadReader.firstInt(
          inMaps,
          const ['startY', 'start_y', 'y1', 'fromY', 'from_y'],
        );
        final x2 = PolyglotToolPayloadReader.firstInt(
          inMaps,
          const ['endX', 'end_x', 'x2', 'toX', 'to_x'],
        );
        final y2 = PolyglotToolPayloadReader.firstInt(
          inMaps,
          const ['endY', 'end_y', 'y2', 'toY', 'to_y'],
        );
        final vector = x1 != null && y1 != null && x2 != null && y2 != null
            ? '($x1, $y1) → ($x2, $y2)'
            : null;
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.deviceControl,
          badgeLabel: 'PHONE',
          title: 'Swipe',
          summary: direction ?? vector,
          accent: PolyglotToolAccent.secondary,
          iconKind: PolyglotToolIconKind.phoneSwipe,
          metadataChips: List<String>.unmodifiable(<String>[
            if (direction != null && vector != null) vector,
          ]),
        );

      case 'pu_type':
        final text = PolyglotToolPayloadReader.firstString(
          inMaps,
          const ['text', 'input', 'value'],
        );
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.deviceControl,
          badgeLabel: 'PHONE',
          title: 'Type text',
          summary: text != null
              ? '"${PolyglotToolPayloadReader.truncateSingleLine(text, 40)}"'
              : null,
          accent: PolyglotToolAccent.secondary,
          iconKind: PolyglotToolIconKind.phoneType,
        );

      case 'pu_open_app':
        final app = PolyglotToolPayloadReader.firstString(allMaps, const [
          'appName',
          'app_name',
          'app',
          'packageName',
          'package_name',
          'package',
          'bundleId',
          'bundle_id',
          'name',
        ]);
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.deviceControl,
          badgeLabel: 'PHONE',
          title: 'Open app',
          summary: app != null
              ? PolyglotToolPayloadReader.truncateSingleLine(app, 42)
              : null,
          accent: PolyglotToolAccent.secondary,
          iconKind: PolyglotToolIconKind.phoneApp,
        );

      case 'pu_batch':
        final actions = PolyglotToolPayloadReader.firstList(
          inMaps,
          const ['actions', 'steps', 'commands', 'ops'],
        );
        final count =
            actions?.length ??
            PolyglotToolPayloadReader.firstInt(
              outMaps,
              const ['completed', 'count', 'total'],
            );
        final actionNames = <String>[
          if (actions != null)
            for (final item in actions)
              if (item is Map<Object?, Object?>)
                ?PolyglotToolPayloadReader.firstStringInMap(
                  item,
                  const ['action', 'tool', 'type', 'op', 'name'],
                )?.replaceFirst(RegExp(r'^pu_'), ''),
        ];
        final countLabel = count != null
            ? '$count ${count == 1 ? 'action' : 'actions'}'
            : null;
        final preview = actionNames.isNotEmpty
            ? actionNames.take(3).join(', ')
            : null;
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.deviceControl,
          badgeLabel: 'PHONE',
          title: 'Phone batch',
          summary: countLabel != null && preview != null
              ? '$countLabel · $preview'
              : (countLabel ?? preview),
          accent: PolyglotToolAccent.secondary,
          iconKind: PolyglotToolIconKind.phoneBatch,
          metadataChips: List<String>.unmodifiable(actionNames.take(4)),
        );

      case 'pu_ui_tree':
        final nodeCount =
            PolyglotToolPayloadReader.firstInt(
              outMaps,
              const ['nodeCount', 'node_count', 'count'],
            ) ??
            PolyglotToolPayloadReader.firstList(
              outMaps,
              const ['nodes', 'elements'],
            )?.length;
        final pkg = PolyglotToolPayloadReader.firstString(
          allMaps,
          const ['packageName', 'package_name', 'app', 'window'],
        );
        final countLabel = nodeCount != null
            ? '$nodeCount ${nodeCount == 1 ? 'node' : 'nodes'}'
            : null;
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.deviceControl,
          badgeLabel: 'PHONE',
          title: 'Inspect UI tree',
          summary: pkg ?? countLabel,
          accent: PolyglotToolAccent.secondary,
          iconKind: PolyglotToolIconKind.phoneUiTree,
          metadataChips: List<String>.unmodifiable(<String>[
            if (pkg != null && countLabel != null) countLabel,
          ]),
        );

      case 'pu_key':
        final keyName = PolyglotToolPayloadReader.firstString(
          inMaps,
          const ['key', 'keycode', 'keyCode', 'key_code', 'action', 'name'],
        );
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.deviceControl,
          badgeLabel: 'PHONE',
          title: 'Press key',
          summary: keyName?.toUpperCase(),
          accent: PolyglotToolAccent.secondary,
          iconKind: PolyglotToolIconKind.phoneKey,
        );

      case 'pu_list_apps':
        final apps = PolyglotToolPayloadReader.firstList(
          outMaps,
          const ['apps', 'packages'],
        );
        final count =
            apps?.length ??
            PolyglotToolPayloadReader.firstInt(
              outMaps,
              const ['count', 'total'],
            );
        final filter = PolyglotToolPayloadReader.firstString(
          inMaps,
          const ['query', 'filter', 'search'],
        );
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.deviceControl,
          badgeLabel: 'PHONE',
          title: 'List apps',
          summary: count != null
              ? '$count ${count == 1 ? 'app' : 'apps'}'
              : (filter != null ? 'filter: $filter' : null),
          accent: PolyglotToolAccent.secondary,
          iconKind: PolyglotToolIconKind.phoneApps,
          metadataChips: List<String>.unmodifiable(<String>[
            if (count != null && filter != null) 'filter: $filter',
          ]),
        );

      case 'pu_status':
      default:
        final model = PolyglotToolPayloadReader.firstString(
          outMaps,
          const ['model', 'deviceName', 'device_name', 'device'],
        );
        final state = PolyglotToolPayloadReader.firstString(
          outMaps,
          const ['state', 'status', 'connectionState'],
        );
        final foreground = PolyglotToolPayloadReader.firstString(outMaps, const [
          'foregroundApp',
          'foreground_app',
          'currentApp',
          'packageName',
        ]);
        final parts = <String>[
          ?model,
          ?state,
          if (model == null && state == null && foreground != null) foreground,
        ];
        return PolyglotToolPresentation(
          canonicalToolName: canonical,
          category: PolyglotToolCategory.deviceControl,
          badgeLabel: 'PHONE',
          title: 'Phone status',
          summary: parts.isNotEmpty ? parts.join(' · ') : null,
          accent: PolyglotToolAccent.secondary,
          iconKind: PolyglotToolIconKind.phoneStatus,
          metadataChips: List<String>.unmodifiable(<String>[
            if (foreground != null && (model != null || state != null))
              foreground,
          ]),
        );
    }
  }

  static (int?, int?) _extractCoords(List<Map<Object?, Object?>> maps) {
    final x = PolyglotToolPayloadReader.firstInt(maps, const ['x']);
    final y = PolyglotToolPayloadReader.firstInt(maps, const ['y']);
    if (x != null && y != null) return (x, y);
    final pointMaps = PolyglotToolPayloadReader.extractNestedObjects(
      maps,
      const ['point', 'coordinate', 'coordinates', 'position'],
    );
    return (
      PolyglotToolPayloadReader.firstInt(pointMaps, const ['x']),
      PolyglotToolPayloadReader.firstInt(pointMaps, const ['y']),
    );
  }
}
