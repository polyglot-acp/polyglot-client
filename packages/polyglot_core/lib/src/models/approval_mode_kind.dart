/// Semantic category for ACP session execution/approval modes shared across
/// runtime permission auto-approval and Aerospace UI indicators.
enum ApprovalModeKind {
  ask,
  acceptEdits,
  auto,
  bypass,
  plan;
}

final RegExp _modeSeparatorRe = RegExp(r'[\s_]+');

String _normalizeModeId(String? modeId) =>
    (modeId ?? '').trim().toLowerCase().replaceAll(_modeSeparatorRe, '-');

/// Explicit fail-closed allowlist of canonical edit auto-approval mode IDs.
///
/// Security boundary: only exact canonical edit-approval mode identifiers
/// return `true`. Generic modes such as `'agent'` and unknown third-party
/// fallback tokens always fail closed (`false`) so cosmetic icon heuristics
/// can never escalate permission auto-approval.
bool isCanonicalEditAutoApproveModeId(String? modeId) {
  return switch (_normalizeModeId(modeId)) {
    'accept-edits' ||
    'acceptedits' ||
    'auto-edit' ||
    'auto-edits' ||
    'workspace-write' ||
    'workspace-access' =>
      true,
    _ => false,
  };
}

/// Classifies a provider-specific ACP mode identifier into a canonical
/// [ApprovalModeKind] for UI presentation and semantic grouping.
///
/// Exact canonical IDs are matched first so compound names such as
/// `'auto-edit'` or `'workspace-access'` classify deterministically as
/// [ApprovalModeKind.acceptEdits] rather than falling prey to naive substring
/// checks (e.g. `.contains('auto')`).
ApprovalModeKind approvalModeKindForId(String? modeId) {
  final key = _normalizeModeId(modeId);
  if (key.isEmpty) return ApprovalModeKind.ask;

  if (isCanonicalEditAutoApproveModeId(key)) {
    return ApprovalModeKind.acceptEdits;
  }

  final exact = switch (key) {
    'plan' || 'plan-mode' || 'architect' => ApprovalModeKind.plan,
    'bypass-permissions' ||
    'bypasspermissions' ||
    'bypass' ||
    'full-access' ||
    'danger-full-access' ||
    'yolo' ||
    'dontask' ||
    'dont-ask' =>
      ApprovalModeKind.bypass,
    'agent' => ApprovalModeKind.acceptEdits,
    'auto' || 'auto-approve' || 'auto-review' || 'full-auto' =>
      ApprovalModeKind.auto,
    'default' ||
    'ask' ||
    'ask-only' ||
    'suggest' ||
    'standard' ||
    'normal' ||
    'read-only' ||
    'readonly' =>
      ApprovalModeKind.ask,
    _ => null,
  };
  if (exact != null) return exact;

  // Token-delimited fallback for custom third-party ACP provider mode IDs.
  // Restrictive/ask/negation tokens are checked before permissive tokens so
  // variants like `ask-edits`, `confirm-edits`, `workspace-ask`,
  // `workspace-readonly`, `no-auto-edit`, or `ask-bypass` never escalate.
  final tokens = key.split('-').toSet();
  if (tokens.contains('plan')) return ApprovalModeKind.plan;
  if (tokens.contains('readonly') ||
      (tokens.contains('read') && tokens.contains('only')) ||
      tokens.contains('ask') ||
      tokens.contains('confirm') ||
      tokens.contains('prompt') ||
      tokens.contains('manual') ||
      tokens.contains('deny') ||
      tokens.contains('no') ||
      tokens.contains('never') ||
      tokens.contains('restricted')) {
    return ApprovalModeKind.ask;
  }
  if (tokens.contains('bypass') || tokens.contains('yolo')) {
    return ApprovalModeKind.bypass;
  }
  if (tokens.contains('edit') ||
      tokens.contains('edits') ||
      tokens.contains('workspace') ||
      tokens.contains('accept')) {
    return ApprovalModeKind.acceptEdits;
  }
  if (tokens.contains('auto')) return ApprovalModeKind.auto;
  return ApprovalModeKind.ask;
}
