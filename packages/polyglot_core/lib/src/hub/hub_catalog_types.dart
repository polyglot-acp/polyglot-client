import 'package:meta/meta.dart';

import 'hub_catalog_json_codec.dart' as wire;
import 'hub_catalog_primitives.dart';

export 'hub_catalog_entry_types.dart';
export 'hub_catalog_primitives.dart';
export 'hub_catalog_rpc_types.dart';

/// Hard wire frame byte ceiling (256 KiB) inclusive of the full UTF-8 outer
/// `HubEnvelope` JSON (`ADR 0007 §2.3, §4.3`).
const int kMaxWirePageBytes = 262144;

/// Minimum remaining budget required to pack catalog entries inside
/// `session.snapshot` before falling back to `entries: []` +
/// `hasMoreBefore: true` (`ADR 0007 §4.3`).
const int kSnapshotMinEntriesBudgetBytes = 16384;

/// Running-entry catalog throttle window in milliseconds (`ADR 0007 §4.4, §4.6`).
const int kRunningCatalogThrottleMs = 250;

/// Maximum binary payload size (64 MiB) streamed over `node.file.stream.pull`
/// (`ADR 0007 §4.6`).
const int kMaxFileStreamBytes = 64 * 1024 * 1024;

/// Default maximum catalog entries returned per `session.entries.page` response.
const int kDefaultCatalogPageMaxEntries = 80;

/// Hard upper bound on `maxEntries` per `session.entries.page` response.
const int kHardCatalogPageMaxEntries = 200;

/// Hard per-page deadline enforced by the connection-wide single-flight page
/// scheduler (`ADR 0007 §2.4, §4.3`).
const Duration kPerPageDeadline = Duration(seconds: 15);

/// Exception thrown by catalog/detail projection or strict wire validation with
/// an associated [CatalogErrorCode].
final class CatalogProtocolException implements Exception {
  const CatalogProtocolException(this.code, this.message);

  final CatalogErrorCode code;
  final String message;

  @override
  String toString() => 'CatalogProtocolException(${code.wireName}): $message';
}

/// Closed set of normative error codes defined by ADR 0007 (`CatalogErrorCode`).
enum CatalogErrorCode {
  invalidPayload('invalid_payload', retryable: false),
  entryNotFound('entry_not_found', retryable: false),
  detailNotAvailable('detail_not_available', retryable: false),
  invalidCursor('invalid_cursor', retryable: false),
  assetNotFound('asset_not_found', retryable: false),
  assetTooLarge('asset_too_large', retryable: false),
  payloadTooLarge('payload_too_large', retryable: false),
  sessionNotFound('session_not_found', retryable: false),
  nodeOffline('node_offline', retryable: true),
  forbidden('forbidden', retryable: false),
  unsupportedType('unsupported_type', retryable: false),
  internalError('internal_error', retryable: true);

  const CatalogErrorCode(this.wireName, {required this.retryable});

  final String wireName;
  final bool retryable;

  static final Map<String, CatalogErrorCode> _byWire = <String, CatalogErrorCode>{
    for (final v in values) v.wireName: v,
  };

  static CatalogErrorCode? tryParse(String? raw) =>
      raw == null ? null : _byWire[raw.trim()];

  static CatalogErrorCode parseStrict(Object? raw, String field) {
    if (raw is String) {
      final parsed = _byWire[raw];
      if (parsed != null) return parsed;
    }
    throw FormatException('Invalid CatalogErrorCode for $field: $raw');
  }
}

// ---------------------------------------------------------------------------
// File Stream Pull Request (`node.file.stream.pull`)
// ---------------------------------------------------------------------------

/// Typed source union for `node.file.stream.pull` (`path` | `entry_asset`).
@immutable
sealed class NodeFileStreamSource {
  const NodeFileStreamSource();

  factory NodeFileStreamSource.fromJson(Map<String, Object?> json) {
    final kind = wire.reqString(json, 'kind');
    return switch (kind) {
      'path' => PathFileStreamSource(
        path: wire.reqString(json, 'path', nonEmpty: true),
        workspacePath: wire.optString(json, 'workspacePath'),
      ),
      'entry_asset' => EntryAssetFileStreamSource(
        source: EntryAssetSource.fromJson(json),
      ),
      _ => throw FormatException('Unknown NodeFileStreamSource.kind: "$kind".'),
    };
  }

  Map<String, Object?> toJson();
}

@immutable
final class PathFileStreamSource extends NodeFileStreamSource {
  const PathFileStreamSource({required this.path, this.workspacePath});

  final String path;
  final String? workspacePath;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'kind': 'path',
    'path': path,
    'workspacePath': ?workspacePath,
  };
}

@immutable
final class EntryAssetFileStreamSource extends NodeFileStreamSource {
  const EntryAssetFileStreamSource({required this.source});

  final EntryAssetSource source;

  @override
  Map<String, Object?> toJson() => source.toJson();
}

/// Strict `node.file.stream.pull` reverse pull command (`ADR 0007 §4.6`).
///
/// Rejects legacy payloads that omit the typed `source` union.
@immutable
final class NodeFileStreamPullRequest {
  const NodeFileStreamPullRequest({
    required this.streamId,
    required this.source,
    this.maxWidth,
    this.ifNoneMatch,
  });

  factory NodeFileStreamPullRequest.fromJson(Map<String, Object?> json) {
    wire.forbidKeys(
      json,
      const <String>['path', 'workspacePath'],
      'node.file.stream.pull (legacy flat fields forbidden)',
    );
    return NodeFileStreamPullRequest(
      streamId: wire.reqString(json, 'streamId', nonEmpty: true),
      source: NodeFileStreamSource.fromJson(wire.reqMap(json, 'source')),
      maxWidth: wire.optInt(json, 'maxWidth', min: 1),
      ifNoneMatch: wire.optString(json, 'ifNoneMatch'),
    );
  }

  final String streamId;
  final NodeFileStreamSource source;
  final int? maxWidth;
  final String? ifNoneMatch;

  Map<String, Object?> toJson() => <String, Object?>{
    'streamId': streamId,
    'source': source.toJson(),
    'maxWidth': ?maxWidth,
    'ifNoneMatch': ?ifNoneMatch,
  };
}
