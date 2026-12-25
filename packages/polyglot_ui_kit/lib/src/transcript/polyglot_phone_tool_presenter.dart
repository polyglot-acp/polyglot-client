import 'package:material_ui/material_ui.dart';

import 'polyglot_tool_models.dart';
import 'polyglot_tool_payload_reader.dart';

/// Internal presenter for Polyglot Phone-Use (`pu_*`) MCP control tools,
/// delegated from `PolyglotToolPresenter`.
abstract final class PolyglotPhoneToolPresenter {
  static final RegExp _puPrefixPattern = RegExp(r'^pu_');

  static PolyglotToolPresentation present(
    String canonical, {
    required List<Map<Object?, Object?>> inMaps,
    required List<Map<Object?, Object?>> outMaps,
  }) {
    final allMaps = <Map<Object?, Object?>>[...inMaps, ...outMaps];

    PolyglotToolPresentation phone(
      String title,
      IconData icon, {
      String? summary,
      List<String> chips = const <String>[],
    }) => PolyglotToolPresentation(
      canonicalToolName: canonical,
      category: PolyglotToolCategory.deviceControl,
      badgeLabel: 'PHONE',
      title: title,
      summary: summary,
      accent: PolyglotToolAccent.secondary,
      icon: icon,
      metadataChips: List<String>.unmodifiable(chips),
    );

    switch (canonical) {
      case 'pu_screenshot':
        final width = outMaps.firstInt(const ['width', 'w']);
        final height = outMaps.firstInt(const ['height', 'h']);
        final dims = width != null && height != null ? '$width×$height' : null;
        final device = allMaps.firstString(const [
          'device',
          'deviceId',
          'serial',
        ]);
        return phone(
          'Screenshot',
          Icons.screenshot_outlined,
          summary: dims ?? device,
          chips: <String>[?dims, if (device != null && device != dims) device],
        );

      case 'pu_click':
        final (x, y) = _extractCoords(inMaps);
        final label = inMaps.firstString(const [
          'label',
          'text',
          'element',
          'description',
          'target',
        ]);
        final longPress = inMaps.firstBool(const ['longPress', 'long_press']);
        final doubleTap = inMaps.firstBool(const ['doubleTap', 'double_tap']);
        final coords = x != null && y != null ? '($x, $y)' : null;
        final summary = label != null && coords != null
            ? '${PolyglotToolPayloadReader.truncateSingleLine(label, 28)} $coords'
            : (label != null
                  ? PolyglotToolPayloadReader.truncateSingleLine(label, 36)
                  : coords);
        return phone(
          longPress == true
              ? 'Long-press'
              : (doubleTap == true ? 'Double-tap' : 'Tap'),
          Icons.touch_app_outlined,
          summary: summary,
          chips: <String>[?coords],
        );

      case 'pu_swipe':
        final direction = inMaps.firstString(const ['direction', 'dir']);
        final x1 = inMaps.firstInt(const [
          'startX',
          'start_x',
          'x1',
          'fromX',
          'from_x',
        ]);
        final y1 = inMaps.firstInt(const [
          'startY',
          'start_y',
          'y1',
          'fromY',
          'from_y',
        ]);
        final x2 = inMaps.firstInt(const [
          'endX',
          'end_x',
          'x2',
          'toX',
          'to_x',
        ]);
        final y2 = inMaps.firstInt(const [
          'endY',
          'end_y',
          'y2',
          'toY',
          'to_y',
        ]);
        final vector = x1 != null && y1 != null && x2 != null && y2 != null
            ? '($x1, $y1) → ($x2, $y2)'
            : null;
        return phone(
          'Swipe',
          Icons.swipe_outlined,
          summary: direction ?? vector,
          chips: <String>[if (direction != null && vector != null) vector],
        );

      case 'pu_type':
        final text = inMaps.firstString(const ['text', 'input', 'value']);
        return phone(
          'Type text',
          Icons.keyboard_outlined,
          summary: text != null
              ? '"${PolyglotToolPayloadReader.truncateSingleLine(text, 40)}"'
              : null,
        );

      case 'pu_open_app':
        final app = allMaps.firstString(const [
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
        return phone(
          'Open app',
          Icons.apps_rounded,
          summary: app != null
              ? PolyglotToolPayloadReader.truncateSingleLine(app, 42)
              : null,
        );

      case 'pu_batch':
        final actions = inMaps.firstList(const [
          'actions',
          'steps',
          'commands',
          'ops',
        ]);
        final count =
            actions?.length ??
            outMaps.firstInt(const ['completed', 'count', 'total']);
        final actionNames = <String>[
          if (actions != null)
            for (final item in actions)
              if (item is Map<Object?, Object?>)
                ?PolyglotToolPayloadReader.firstStringInMap(
                  item,
                  const ['action', 'tool', 'type', 'op', 'name'],
                )?.replaceFirst(_puPrefixPattern, ''),
        ];
        final countLabel = count != null
            ? '$count ${count == 1 ? 'action' : 'actions'}'
            : null;
        final preview = actionNames.isNotEmpty
            ? actionNames.take(3).join(', ')
            : null;
        return phone(
          'Phone batch',
          Icons.playlist_play_rounded,
          summary: countLabel != null && preview != null
              ? '$countLabel · $preview'
              : (countLabel ?? preview),
          chips: actionNames.take(4).toList(growable: false),
        );

      case 'pu_ui_tree':
        final nodeCount =
            outMaps.firstInt(const ['nodeCount', 'node_count', 'count']) ??
            outMaps.firstList(const ['nodes', 'elements'])?.length;
        final pkg = allMaps.firstString(const [
          'packageName',
          'package_name',
          'app',
          'window',
        ]);
        final countLabel = nodeCount != null
            ? '$nodeCount ${nodeCount == 1 ? 'node' : 'nodes'}'
            : null;
        return phone(
          'Inspect UI tree',
          Icons.account_tree_outlined,
          summary: pkg ?? countLabel,
          chips: <String>[if (pkg != null && countLabel != null) countLabel],
        );

      case 'pu_key':
        final keyName = inMaps.firstString(const [
          'key',
          'keycode',
          'keyCode',
          'key_code',
          'action',
          'name',
        ]);
        return phone(
          'Press key',
          Icons.keyboard_command_key_rounded,
          summary: keyName?.toUpperCase(),
        );

      case 'pu_list_apps':
        final count =
            outMaps.firstList(const ['apps', 'packages'])?.length ??
            outMaps.firstInt(const ['count', 'total']);
        final filter = inMaps.firstString(const ['query', 'filter', 'search']);
        return phone(
          'List apps',
          Icons.grid_view_rounded,
          summary: count != null
              ? '$count ${count == 1 ? 'app' : 'apps'}'
              : (filter != null ? 'filter: $filter' : null),
          chips: <String>[
            if (count != null && filter != null) 'filter: $filter',
          ],
        );

      case 'pu_status':
      default:
        final model = outMaps.firstString(const [
          'model',
          'deviceName',
          'device_name',
          'device',
        ]);
        final state = outMaps.firstString(const [
          'state',
          'status',
          'connectionState',
        ]);
        final foreground = outMaps.firstString(const [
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
        return phone(
          'Phone status',
          Icons.smartphone_outlined,
          summary: parts.isNotEmpty ? parts.join(' · ') : null,
          chips: <String>[
            if (foreground != null && (model != null || state != null))
              foreground,
          ],
        );
    }
  }

  static (int?, int?) _extractCoords(List<Map<Object?, Object?>> maps) {
    final x = maps.firstInt(const ['x']);
    final y = maps.firstInt(const ['y']);
    if (x != null && y != null) return (x, y);
    final pointMaps = maps.nestedObjects(const [
      'point',
      'coordinate',
      'coordinates',
      'position',
    ]);
    return (pointMaps.firstInt(const ['x']), pointMaps.firstInt(const ['y']));
  }
}
