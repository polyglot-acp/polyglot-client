/// Pure-Dart, desktop-free Polyglot core protocols, Hub client transport, sync
/// primitives, and shared domain/hook models (ADR 0011).
library;

export 'src/hooks/hook_config_models.dart';
export 'src/hooks/hook_hmac.dart';
export 'src/hooks/hook_models.dart';
export 'src/http/polyglot_http_client.dart';
export 'src/hub/hub_client_transport.dart';
export 'src/hub/hub_mirror_models.dart';
export 'src/hub/hub_protocol_types.dart';
export 'src/hub/hub_relay_client.dart';
export 'src/hub/hub_sync.dart';
export 'src/hub/streaming_delta_coalescer.dart';
export 'src/models/agent_state_event.dart';
export 'src/models/goal_format.dart';
export 'src/models/user_question.dart';
export 'src/security/workspace_path_guard.dart';
