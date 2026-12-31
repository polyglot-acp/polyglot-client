/// Pure-Dart, desktop-free Polyglot core protocols, Hub client transport, sync
/// primitives, and shared domain/hook models (ADR 0011).
library;

export 'src/hooks/hook_config_models.dart';
export 'src/hooks/hook_hmac.dart';
export 'src/hooks/hook_models.dart';
export 'src/http/polyglot_http_client.dart';
export 'src/hub/hub_catalog_pager.dart';
export 'src/hub/hub_catalog_projection_helpers.dart';
export 'src/hub/hub_catalog_types.dart';
export 'src/hub/hub_child_completion_routing.dart';
export 'src/hub/hub_client_transport.dart';
export 'src/hub/hub_delta_op_kind.dart';
export 'src/hub/hub_detail_reassembler.dart';
export 'src/hub/hub_mirror_models.dart';
export 'src/hub/hub_page_scheduler.dart';
export 'src/hub/hub_protocol_types.dart';
export 'src/hub/hub_relay_client.dart';
export 'src/hub/hub_sync.dart';
export 'src/hub/hub_wire_session_bridge.dart';
export 'src/hub/local_node_identity.dart';
export 'src/hub/streaming_delta_coalescer.dart';
export 'src/knowledge/compaction_planner.dart';
export 'src/knowledge/context_radar_builder.dart';
export 'src/knowledge/grounding_validator.dart';
export 'src/knowledge/kb_consolidator.dart';
export 'src/knowledge/knowledge_conflict_code.dart';
export 'src/knowledge/knowledge_engine.dart';
export 'src/knowledge/knowledge_markdown_exporter.dart';
export 'src/knowledge/knowledge_models.dart';
export 'src/knowledge/knowledge_ports.dart';
export 'src/knowledge/tag_normalizer.dart';
export 'src/models/agent_state_event.dart';
export 'src/models/approval_mode_kind.dart';
export 'src/models/goal_format.dart';
export 'src/models/user_question.dart';
export 'src/models/workspace_path_compactor.dart';
export 'src/security/workspace_path_guard.dart';
