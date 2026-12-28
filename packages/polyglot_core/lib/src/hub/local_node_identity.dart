import 'package:meta/meta.dart';

/// Single source of truth for a Polyglot host node's local identity across
/// Desktop, Mobile, and future peers.
///
/// A host node can be referenced locally by either its embedded `acpd-core`
/// engine identifier ([localEngineNodeId], e.g. `'desktop-ffi'` or
/// `'mobile-pda'`) or its Hub-assigned paired device identifier
/// ([pairedDeviceId], or empty when unpaired).
@immutable
final class LocalNodeIdentity {
  LocalNodeIdentity({
    required String localEngineNodeId,
    String pairedDeviceId = '',
  }) : localEngineNodeId = localEngineNodeId.trim(),
       pairedDeviceId = pairedDeviceId.trim();

  /// Internal node identifier used by the embedded local `acpd-core` engine.
  final String localEngineNodeId;

  /// Paired Relay Hub device/node identifier, or empty when unpaired.
  final String pairedDeviceId;

  /// Whether this node currently holds a paired Relay Hub identity.
  bool get isPaired => pairedDeviceId.isNotEmpty;

  /// Preferred outbound identifier: [pairedDeviceId] when paired, otherwise
  /// [localEngineNodeId].
  String get effectiveNodeId =>
      pairedDeviceId.isNotEmpty ? pairedDeviceId : localEngineNodeId;

  /// Returns `true` when [nodeId] refers to this local node via an omitted /
  /// empty reference, an exact match with [pairedDeviceId], or an exact match
  /// with [localEngineNodeId].
  bool isLocal(String? nodeId) {
    final cleanTarget = nodeId?.trim() ?? '';
    if (cleanTarget.isEmpty) return true;
    return matchesExplicit(cleanTarget);
  }

  /// Returns `true` when [nodeId] is non-empty and explicitly names either
  /// [pairedDeviceId] or [localEngineNodeId].
  bool matchesExplicit(String? nodeId) {
    final cleanTarget = nodeId?.trim() ?? '';
    if (cleanTarget.isEmpty) return false;
    if (pairedDeviceId.isNotEmpty && cleanTarget == pairedDeviceId) {
      return true;
    }
    return localEngineNodeId.isNotEmpty && cleanTarget == localEngineNodeId;
  }

  /// Returns `true` when [nodeId] explicitly targets a different remote peer.
  bool isRemote(String? nodeId) => !isLocal(nodeId);

  LocalNodeIdentity copyWith({
    String? localEngineNodeId,
    String? pairedDeviceId,
  }) => LocalNodeIdentity(
    localEngineNodeId: localEngineNodeId ?? this.localEngineNodeId,
    pairedDeviceId: pairedDeviceId ?? this.pairedDeviceId,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocalNodeIdentity &&
          localEngineNodeId == other.localEngineNodeId &&
          pairedDeviceId == other.pairedDeviceId;

  @override
  int get hashCode => Object.hash(localEngineNodeId, pairedDeviceId);

  @override
  String toString() =>
      'LocalNodeIdentity(localEngineNodeId: $localEngineNodeId, '
      'pairedDeviceId: $pairedDeviceId)';
}
