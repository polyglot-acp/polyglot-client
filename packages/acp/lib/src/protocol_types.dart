import 'json_helpers.dart';

/// Supported ACP protocol version pinned by Polyglot.
const int acpProtocolVersion = 1;

/// Client identification sent in `initialize`.
final class ClientInfo {
  const ClientInfo({required this.name, required this.version, this.title});

  final String name;
  final String version;
  final String? title;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'version': version,
    if (title != null) 'title': title,
  };
}

/// Agent identification returned from `initialize`.
final class AgentInfo {
  const AgentInfo({required this.name, this.version, this.title});

  factory AgentInfo.fromJson(Map<String, Object?> json) => AgentInfo(
    name: optionalString(json, 'name') ?? 'Unknown Agent',
    version: optionalString(json, 'version'),
    title: optionalString(json, 'title'),
  );

  final String name;
  final String? version;
  final String? title;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    if (version != null) 'version': version,
    if (title != null) 'title': title,
  };
}

/// Elicitation capabilities advertised by the client in `initialize`.
///
/// Enables ACP agents (such as Codex) to send structured `elicitation/create`
/// requests for interactive form questions (`form`) and OAuth / browser URL
/// flows (`url`).
final class ElicitationCapabilities {
  const ElicitationCapabilities({this.form = true, this.url = true});

  final bool form;
  final bool url;

  Map<String, Object?> toJson() => <String, Object?>{
    if (form) 'form': <String, Object?>{},
    if (url) 'url': <String, Object?>{},
  };
}

/// Client capabilities advertised in `initialize`.
///
/// Per ADR 0002, Polyglot does not advertise `fs/*` or `terminal/*` client
/// capabilities; agents execute file and shell actions with their own tools.
final class ClientCapabilities {
  const ClientCapabilities({this.elicitation, this.meta});

  final ElicitationCapabilities? elicitation;
  final Map<String, Object?>? meta;

  Map<String, Object?> toJson() => <String, Object?>{
    if (elicitation != null) 'elicitation': elicitation!.toJson(),
    '_meta': ?meta,
  };
}

/// Prompt input modalities advertised by the agent.
final class PromptCapabilities {
  const PromptCapabilities({
    this.image = false,
    this.audio = false,
    this.embeddedContext = false,
  });

  factory PromptCapabilities.fromJson(Map<String, Object?> json) =>
      PromptCapabilities(
        image: optionalBool(json, 'image') ?? false,
        audio: optionalBool(json, 'audio') ?? false,
        embeddedContext: optionalBool(json, 'embeddedContext') ?? false,
      );

  final bool image;
  final bool audio;
  final bool embeddedContext;

  Map<String, Object?> toJson() => <String, Object?>{
    'image': image,
    'audio': audio,
    'embeddedContext': embeddedContext,
  };
}

/// Session lifecycle capabilities advertised by the agent.
final class SessionCapabilities {
  const SessionCapabilities({
    this.list = false,
    this.load = false,
    this.resume = false,
    this.close = false,
    this.delete = false,
    this.fork = false,
    this.systemPrompt = false,
    this.steer = false,
    this.steerMethod,
  });

  factory SessionCapabilities.fromJson(Map<String, Object?> json) {
    final steerRaw =
        json['steer'] ?? json['midTurnSteer'] ?? json['mid_turn_steer'];
    final meta = optionalJsonMap(json['_meta'], context: 'sessionCapabilities._meta');
    final metaSteer = meta?['steer'] ?? meta?['midTurnSteer'];
    final effectiveSteer = steerRaw ?? metaSteer;
    String? steerMethod;
    if (effectiveSteer is Map<Object?, Object?>) {
      final rawMethod = effectiveSteer['method'] ?? effectiveSteer['rpcMethod'];
      if (rawMethod is String && rawMethod.trim().isNotEmpty) {
        steerMethod = rawMethod.trim();
      }
    } else if (effectiveSteer is String && effectiveSteer.trim().isNotEmpty) {
      steerMethod = effectiveSteer.trim();
    }
    return SessionCapabilities(
      list: json['list'] != null && json['list'] != false,
      load: json['load'] != null && json['load'] != false,
      resume: json['resume'] != null && json['resume'] != false,
      close: json['close'] != null && json['close'] != false,
      delete: json['delete'] != null && json['delete'] != false,
      fork: json['fork'] != null && json['fork'] != false,
      systemPrompt:
          (json['systemPrompt'] != null && json['systemPrompt'] != false) ||
          (json['system_prompt'] != null && json['system_prompt'] != false),
      steer: effectiveSteer != null && effectiveSteer != false,
      steerMethod: steerMethod,
    );
  }

  final bool list;
  final bool load;
  final bool resume;
  final bool close;
  final bool delete;
  final bool fork;
  final bool systemPrompt;

  /// Whether the agent natively accepts mid-turn steering prompts without
  /// first cancelling the active turn.
  final bool steer;

  /// Optional custom JSON-RPC method name advertised for mid-turn steering
  /// (defaults to `session/steer` when omitted).
  final String? steerMethod;

  Map<String, Object?> toJson() => <String, Object?>{
    if (list) 'list': <String, Object?>{},
    if (load) 'load': <String, Object?>{},
    if (resume) 'resume': <String, Object?>{},
    if (close) 'close': <String, Object?>{},
    if (delete) 'delete': <String, Object?>{},
    if (fork) 'fork': <String, Object?>{},
    if (systemPrompt) 'systemPrompt': <String, Object?>{},
    if (steer)
      'steer': steerMethod != null
          ? <String, Object?>{'method': steerMethod}
          : <String, Object?>{},
  };
}

/// MCP transport capabilities reported by an agent during `initialize`.
final class McpCapabilities {
  const McpCapabilities({
    this.http = false,
    this.sse = false,
    this.acp = false,
  });

  factory McpCapabilities.fromJson(Map<String, Object?> json) =>
      McpCapabilities(
        http: optionalBool(json, 'http') ?? false,
        sse: optionalBool(json, 'sse') ?? false,
        acp: optionalBool(json, 'acp') ?? false,
      );

  final bool http;
  final bool sse;
  final bool acp;

  Map<String, Object?> toJson() => <String, Object?>{
    'http': http,
    'sse': sse,
    'acp': acp,
  };
}

/// Capabilities returned by the agent during `initialize`.
final class AgentCapabilities {
  const AgentCapabilities({
    this.loadSession = false,
    this.supportsLogout = false,
    this.promptCapabilities = const PromptCapabilities(),
    this.sessionCapabilities = const SessionCapabilities(),
    this.mcpCapabilities = const McpCapabilities(),
    this.meta,
  });

  factory AgentCapabilities.fromJson(Map<String, Object?> json) {
    final promptMap = optionalJsonMap(
      json['promptCapabilities'],
      context: 'promptCapabilities',
    );
    final sessionMap = optionalJsonMap(
      json['sessionCapabilities'] ?? json['session_capabilities'],
      context: 'sessionCapabilities',
    );
    final mcpMap = optionalJsonMap(
      json['mcpCapabilities'] ?? json['mcp_capabilities'],
      context: 'mcpCapabilities',
    );
    final authMap = optionalJsonMap(json['auth'], context: 'auth');
    final supportsLogout =
        authMap != null && authMap['logout'] != null && authMap['logout'] != false;
    return AgentCapabilities(
      loadSession:
          optionalBool(json, 'loadSession') ??
          optionalBool(json, 'load_session') ??
          false,
      supportsLogout: supportsLogout,
      promptCapabilities: promptMap != null
          ? PromptCapabilities.fromJson(promptMap)
          : const PromptCapabilities(),
      sessionCapabilities: sessionMap != null
          ? SessionCapabilities.fromJson(sessionMap)
          : const SessionCapabilities(),
      mcpCapabilities: mcpMap != null
          ? McpCapabilities.fromJson(mcpMap)
          : const McpCapabilities(),
      meta: optionalJsonMap(json['_meta'], context: 'agentCapabilities._meta'),
    );
  }

  final bool loadSession;
  final bool supportsLogout;
  final PromptCapabilities promptCapabilities;
  final SessionCapabilities sessionCapabilities;
  final McpCapabilities mcpCapabilities;
  final Map<String, Object?>? meta;

  Map<String, Object?> toJson() => <String, Object?>{
    'loadSession': loadSession,
    if (supportsLogout) 'auth': <String, Object?>{'logout': <String, Object?>{}},
    'promptCapabilities': promptCapabilities.toJson(),
    'sessionCapabilities': sessionCapabilities.toJson(),
    'mcpCapabilities': mcpCapabilities.toJson(),
    '_meta': ?meta,
  };
}

/// Authentication method offered by an agent.
final class AuthMethod {
  const AuthMethod({
    required this.id,
    required this.name,
    this.description,
    this.meta,
  });

  factory AuthMethod.fromJson(Map<String, Object?> json) => AuthMethod(
    id: requireString(json, 'id', context: 'AuthMethod'),
    name:
        optionalString(json, 'name') ??
        requireString(json, 'id', context: 'AuthMethod'),
    description: optionalString(json, 'description'),
    meta: optionalJsonMap(json['_meta'], context: 'AuthMethod._meta'),
  );

  final String id;
  final String name;
  final String? description;
  final Map<String, Object?>? meta;

  bool get isApiKey =>
      id.toLowerCase().contains('api-key') ||
      id.toLowerCase().contains('apikey') ||
      (meta?.containsKey('api-key') ?? false);

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'description': ?description,
    '_meta': ?meta,
  };
}

/// Parameters for `initialize`.
final class InitializeParams {
  const InitializeParams({
    this.protocolVersion = acpProtocolVersion,
    this.clientCapabilities = const ClientCapabilities(),
    this.clientInfo,
  });

  final int protocolVersion;
  final ClientCapabilities clientCapabilities;
  final ClientInfo? clientInfo;

  Map<String, Object?> toJson() => <String, Object?>{
    'protocolVersion': protocolVersion,
    'clientCapabilities': clientCapabilities.toJson(),
    if (clientInfo != null) 'clientInfo': clientInfo!.toJson(),
  };
}

/// Response from `initialize`.
final class InitializeResult {
  const InitializeResult({
    required this.protocolVersion,
    required this.agentCapabilities,
    this.agentInfo,
    this.authMethods = const [],
    this.meta,
  });

  factory InitializeResult.fromJson(Map<String, Object?> json) {
    final capsMap = optionalJsonMap(
      json['agentCapabilities'],
      context: 'agentCapabilities',
    );
    final infoMap = optionalJsonMap(json['agentInfo'], context: 'agentInfo');
    return InitializeResult(
      protocolVersion:
          optionalInt(json, 'protocolVersion') ?? acpProtocolVersion,
      agentCapabilities: capsMap != null
          ? AgentCapabilities.fromJson(capsMap)
          : const AgentCapabilities(),
      agentInfo: infoMap != null ? AgentInfo.fromJson(infoMap) : null,
      authMethods: optionalList(
        json,
        'authMethods',
        (raw) =>
            AuthMethod.fromJson(requireJsonMap(raw, context: 'authMethod')),
      ),
      meta: optionalJsonMap(json['_meta'], context: 'initialize._meta'),
    );
  }

  final int protocolVersion;
  final AgentCapabilities agentCapabilities;
  final AgentInfo? agentInfo;
  final List<AuthMethod> authMethods;
  final Map<String, Object?>? meta;

  /// Best available agent version string, falling back to `_meta.agentVersion`
  /// for ACP servers (such as Grok Build) that omit top-level `agentInfo`.
  String? get resolvedVersion {
    final direct = agentInfo?.version?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    final fromMeta = meta?['agentVersion'];
    if (fromMeta is String && fromMeta.trim().isNotEmpty) {
      return fromMeta.trim();
    }
    return null;
  }
}

/// Model entry reported in `session/new` (`models.availableModels`).
final class ModelInfo {
  const ModelInfo({
    required this.modelId,
    required this.name,
    this.description,
  });

  factory ModelInfo.fromJson(Map<String, Object?> json) => ModelInfo(
    modelId: requireString(json, 'modelId', context: 'ModelInfo'),
    name:
        optionalString(json, 'name') ??
        requireString(json, 'modelId', context: 'ModelInfo'),
    description: optionalString(json, 'description'),
  );

  final String modelId;
  final String name;
  final String? description;
}

/// Legacy/convenience model state returned by `session/new`.
final class SessionModels {
  const SessionModels({
    required this.currentModelId,
    required this.availableModels,
  });

  factory SessionModels.fromJson(Map<String, Object?> json) => SessionModels(
    currentModelId: requireString(
      json,
      'currentModelId',
      context: 'SessionModels',
    ),
    availableModels: optionalList(
      json,
      'availableModels',
      (raw) => ModelInfo.fromJson(requireJsonMap(raw, context: 'ModelInfo')),
    ),
  );

  final String currentModelId;
  final List<ModelInfo> availableModels;

  SessionModels copyWith({
    String? currentModelId,
    List<ModelInfo>? availableModels,
  }) => SessionModels(
    currentModelId: currentModelId ?? this.currentModelId,
    availableModels: availableModels ?? this.availableModels,
  );
}

/// Execution mode entry reported in `session/new` (`modes.availableModes`).
final class ModeInfo {
  const ModeInfo({required this.id, required this.name, this.description});

  factory ModeInfo.fromJson(Map<String, Object?> json) => ModeInfo(
    id: requireString(json, 'id', context: 'ModeInfo'),
    name:
        optionalString(json, 'name') ??
        requireString(json, 'id', context: 'ModeInfo'),
    description: optionalString(json, 'description'),
  );

  final String id;
  final String name;
  final String? description;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    if (description != null) 'description': description,
  };
}

/// Execution mode state returned by `session/new`.
final class SessionModes {
  const SessionModes({
    required this.currentModeId,
    required this.availableModes,
  });

  factory SessionModes.fromJson(Map<String, Object?> json) => SessionModes(
    currentModeId: requireString(
      json,
      'currentModeId',
      context: 'SessionModes',
    ),
    availableModes: optionalList(
      json,
      'availableModes',
      (raw) => ModeInfo.fromJson(requireJsonMap(raw, context: 'ModeInfo')),
    ),
  );

  final String currentModeId;
  final List<ModeInfo> availableModes;

  SessionModes copyWith({
    String? currentModeId,
    List<ModeInfo>? availableModes,
  }) => SessionModes(
    currentModeId: currentModeId ?? this.currentModeId,
    availableModes: availableModes ?? this.availableModes,
  );
}

/// Single selectable choice inside a [ConfigOption].
final class ConfigOptionChoice {
  const ConfigOptionChoice({
    required this.value,
    required this.name,
    this.description,
    this.group,
  });

  final String value;
  final String name;
  final String? description;
  final String? group;

  Map<String, Object?> toJson() => <String, Object?>{
    'value': value,
    'name': name,
    if (description != null) 'description': description,
    if (group != null) 'group': group,
  };
}

/// Session configuration option returned in `session/new` or `config_option_update`.
final class ConfigOption {
  const ConfigOption({
    required this.id,
    required this.name,
    required this.type,
    required this.currentValue,
    this.category,
    this.description,
    this.options = const [],
  });

  factory ConfigOption.fromJson(Map<String, Object?> json) {
    final parsedChoices = <ConfigOptionChoice>[];
    final rawOptions = json['options'];
    if (rawOptions is List<Object?>) {
      for (final raw in rawOptions) {
        final item = requireJsonMap(raw, context: 'ConfigOption.options[]');
        final nested = item['options'];
        if (nested is List<Object?>) {
          final groupName =
              optionalString(item, 'name') ?? optionalString(item, 'group');
          for (final subRaw in nested) {
            final sub = requireJsonMap(
              subRaw,
              context: 'ConfigOption group item',
            );
            parsedChoices.add(_parseChoice(sub, group: groupName));
          }
        } else {
          parsedChoices.add(_parseChoice(item));
        }
      }
    }

    return ConfigOption(
      id: requireString(json, 'id', context: 'ConfigOption'),
      name:
          optionalString(json, 'name') ??
          requireString(json, 'id', context: 'ConfigOption'),
      category: optionalString(json, 'category'),
      description: optionalString(json, 'description'),
      type: optionalString(json, 'type') ?? 'select',
      currentValue: json['currentValue']?.toString() ?? '',
      options: List<ConfigOptionChoice>.unmodifiable(parsedChoices),
    );
  }

  static ConfigOptionChoice _parseChoice(
    Map<String, Object?> map, {
    String? group,
  }) {
    final value = requireString(map, 'value', context: 'ConfigOptionChoice');
    return ConfigOptionChoice(
      value: value,
      name: optionalString(map, 'name') ?? value,
      description: optionalString(map, 'description'),
      group: group,
    );
  }

  final String id;
  final String name;
  final String? category;
  final String? description;
  final String type;
  final String currentValue;
  final List<ConfigOptionChoice> options;

  /// Human-readable display label for [currentValue].
  String get currentLabel {
    for (final option in options) {
      if (option.value == currentValue) return option.name;
    }
    return currentValue;
  }

  ConfigOption copyWith({
    String? currentValue,
    List<ConfigOptionChoice>? options,
  }) => ConfigOption(
    id: id,
    name: name,
    type: type,
    currentValue: currentValue ?? this.currentValue,
    category: category,
    description: description,
    options: options ?? this.options,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'type': type,
    'currentValue': currentValue,
    if (category != null) 'category': category,
    if (description != null) 'description': description,
    'options': options.map((o) => o.toJson()).toList(growable: false),
  };
}

/// Parameters for `session/new`.
final class SessionNewParams {
  const SessionNewParams({
    required this.cwd,
    this.mcpServers = const [],
    this.systemPrompt,
  });

  final String cwd;
  final List<Map<String, Object?>> mcpServers;
  final Object? systemPrompt;

  Map<String, Object?> toJson() => <String, Object?>{
    'cwd': cwd,
    'mcpServers': mcpServers,
    'systemPrompt': ?systemPrompt,
  };
}

/// Result returned by `session/new`.
final class SessionNewResult {
  const SessionNewResult({
    required this.sessionId,
    this.models,
    this.modes,
    this.configOptions = const [],
    this.meta,
  });

  factory SessionNewResult.fromJson(
    Map<String, Object?> json, {
    String? fallbackSessionId,
  }) {
    final modelsMap = optionalJsonMap(
      json['models'],
      context: 'session.models',
    );
    final modesMap = optionalJsonMap(json['modes'], context: 'session.modes');
    final sessionId =
        optionalString(json, 'sessionId') ??
        fallbackSessionId ??
        requireString(json, 'sessionId', context: 'SessionNewResult');
    return SessionNewResult(
      sessionId: sessionId,
      models: modelsMap != null ? SessionModels.fromJson(modelsMap) : null,
      modes: modesMap != null ? SessionModes.fromJson(modesMap) : null,
      configOptions: optionalList(
        json,
        'configOptions',
        (raw) =>
            ConfigOption.fromJson(requireJsonMap(raw, context: 'ConfigOption')),
      ),
      meta: optionalJsonMap(json['_meta'], context: 'session/new._meta'),
    );
  }

  final String sessionId;
  final SessionModels? models;
  final SessionModes? modes;
  final List<ConfigOption> configOptions;
  final Map<String, Object?>? meta;

  /// Extracts an advertised account subscription tier name from `_meta` when
  /// reported by an agent (e.g., Antigravity's `_meta.antigravity.tier.name`
  /// = `"Google AI Ultra"`).
  String? get tierName {
    final m = meta;
    if (m == null) return null;
    final agy = m['antigravity'];
    if (agy is Map<Object?, Object?>) {
      final tier = agy['tier'];
      if (tier is Map<Object?, Object?>) {
        final name = tier['name'];
        if (name is String && name.trim().isNotEmpty) return name.trim();
      }
    }
    final directTier = m['tier'];
    if (directTier is String && directTier.trim().isNotEmpty) {
      return directTier.trim();
    }
    if (directTier is Map<Object?, Object?>) {
      final name = directTier['name'];
      if (name is String && name.trim().isNotEmpty) return name.trim();
    }
    return null;
  }
}

/// Summary item returned by `session/list`.
final class SessionListEntry {
  const SessionListEntry({
    required this.sessionId,
    this.cwd,
    this.title,
    this.updatedAt,
  });

  factory SessionListEntry.fromJson(Map<String, Object?> json) =>
      SessionListEntry(
        sessionId: requireString(json, 'sessionId', context: 'SessionListEntry'),
        cwd: optionalString(json, 'cwd'),
        title: optionalString(json, 'title'),
        updatedAt: optionalString(json, 'updatedAt'),
      );

  final String sessionId;
  final String? cwd;
  final String? title;
  final String? updatedAt;
}

/// Result returned by `session/list`.
final class SessionListResult {
  const SessionListResult({this.sessions = const [], this.nextCursor});

  factory SessionListResult.fromJson(Map<String, Object?> json) =>
      SessionListResult(
        sessions: optionalList(
          json,
          'sessions',
          (raw) => SessionListEntry.fromJson(
            requireJsonMap(raw, context: 'SessionListEntry'),
          ),
        ),
        nextCursor: optionalString(json, 'nextCursor'),
      );

  final List<SessionListEntry> sessions;
  final String? nextCursor;
}

/// Content block used in prompts and streamed message/thought chunks.
sealed class ContentBlock {
  const ContentBlock();

  factory ContentBlock.fromJson(Map<String, Object?> json) {
    final type = optionalString(json, 'type') ?? 'unknown';
    return switch (type) {
      'text' => TextContent(
        requireString(json, 'text', context: 'TextContent'),
      ),
      'image' => ImageContent(
        data: optionalString(json, 'data') ?? '',
        mimeType:
            optionalString(json, 'mimeType') ?? 'application/octet-stream',
        uri: optionalString(json, 'uri'),
      ),
      'resource_link' => ResourceLinkContent(
        uri: requireString(json, 'uri', context: 'ResourceLinkContent'),
        name:
            optionalString(json, 'name') ??
            requireString(json, 'uri', context: 'ResourceLinkContent'),
        title: optionalString(json, 'title'),
        description: optionalString(json, 'description'),
        mimeType: optionalString(json, 'mimeType'),
        size: optionalInt(json, 'size'),
      ),
      'resource' => _parseEmbeddedResource(json),
      _ => UnknownContent(
        type: type,
        raw: Map<String, Object?>.unmodifiable(json),
      ),
    };
  }

  static EmbeddedResourceContent _parseEmbeddedResource(
    Map<String, Object?> json,
  ) {
    final resource = requireJsonMap(
      json['resource'],
      context: 'EmbeddedResourceContent.resource',
    );
    return EmbeddedResourceContent(
      uri: requireString(resource, 'uri', context: 'EmbeddedResource'),
      mimeType: optionalString(resource, 'mimeType'),
      text: optionalString(resource, 'text'),
      blob: optionalString(resource, 'blob'),
    );
  }

  Map<String, Object?> toJson();
}

/// Plain or markdown text content block.
final class TextContent extends ContentBlock {
  const TextContent(this.text);

  final String text;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'text',
    'text': text,
  };
}

/// Base64 or URI image content block.
final class ImageContent extends ContentBlock {
  const ImageContent({required this.data, required this.mimeType, this.uri});

  final String data;
  final String mimeType;
  final String? uri;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'image',
    'data': data,
    'mimeType': mimeType,
    if (uri != null) 'uri': uri,
  };
}

/// Reference to an external resource (file/folder link).
final class ResourceLinkContent extends ContentBlock {
  const ResourceLinkContent({
    required this.uri,
    required this.name,
    this.title,
    this.description,
    this.mimeType,
    this.size,
  });

  final String uri;
  final String name;
  final String? title;
  final String? description;
  final String? mimeType;
  final int? size;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'resource_link',
    'uri': uri,
    'name': name,
    if (title != null) 'title': title,
    if (description != null) 'description': description,
    if (mimeType != null) 'mimeType': mimeType,
    if (size != null) 'size': size,
  };
}

/// Inline embedded resource content.
final class EmbeddedResourceContent extends ContentBlock {
  const EmbeddedResourceContent({
    required this.uri,
    this.mimeType,
    this.text,
    this.blob,
  });

  final String uri;
  final String? mimeType;
  final String? text;
  final String? blob;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'resource',
    'resource': <String, Object?>{
      'uri': uri,
      if (mimeType != null) 'mimeType': mimeType,
      if (text != null) 'text': text,
      if (blob != null) 'blob': blob,
    },
  };
}

/// Forward-compatible fallback for unrecognized content block types.
final class UnknownContent extends ContentBlock {
  const UnknownContent({required this.type, required this.raw});

  final String type;
  final Map<String, Object?> raw;

  @override
  Map<String, Object?> toJson() => raw;
}

/// Reason a `session/prompt` turn terminated.
enum StopReason {
  endTurn('end_turn'),
  maxTokens('max_tokens'),
  maxTurnRequests('max_turn_requests'),
  refusal('refusal'),
  cancelled('cancelled'),
  unknown('unknown');

  const StopReason(this.wireValue);

  final String wireValue;

  static StopReason fromWire(String? value) => switch (value) {
    'end_turn' => StopReason.endTurn,
    'max_tokens' => StopReason.maxTokens,
    'max_turn_requests' => StopReason.maxTurnRequests,
    'refusal' => StopReason.refusal,
    'cancelled' => StopReason.cancelled,
    _ => StopReason.unknown,
  };
}

/// Token usage summary returned by `session/prompt`.
final class TokenUsage {
  const TokenUsage({
    this.inputTokens,
    this.outputTokens,
    this.cachedReadTokens,
    this.cachedWriteTokens,
    this.thoughtTokens,
    this.totalTokens,
  });

  factory TokenUsage.fromJson(Map<String, Object?> json) => TokenUsage(
    inputTokens:
        optionalInt(json, 'inputTokens') ?? optionalInt(json, 'input_tokens'),
    outputTokens:
        optionalInt(json, 'outputTokens') ?? optionalInt(json, 'output_tokens'),
    cachedReadTokens:
        optionalInt(json, 'cachedReadTokens') ??
        optionalInt(json, 'cached_read_tokens'),
    cachedWriteTokens:
        optionalInt(json, 'cachedWriteTokens') ??
        optionalInt(json, 'cached_write_tokens') ??
        optionalInt(json, 'cacheCreationTokens') ??
        optionalInt(json, 'cache_creation_tokens'),
    thoughtTokens:
        optionalInt(json, 'thoughtTokens') ??
        optionalInt(json, 'thought_tokens') ??
        optionalInt(json, 'reasoningTokens') ??
        optionalInt(json, 'reasoning_tokens'),
    totalTokens:
        optionalInt(json, 'totalTokens') ?? optionalInt(json, 'total_tokens'),
  );

  final int? inputTokens;
  final int? outputTokens;
  final int? cachedReadTokens;
  final int? cachedWriteTokens;
  final int? thoughtTokens;
  final int? totalTokens;

  Map<String, Object?> toJson() => <String, Object?>{
    if (inputTokens != null) 'inputTokens': inputTokens,
    if (outputTokens != null) 'outputTokens': outputTokens,
    if (cachedReadTokens != null) 'cachedReadTokens': cachedReadTokens,
    if (cachedWriteTokens != null) 'cachedWriteTokens': cachedWriteTokens,
    if (thoughtTokens != null) 'thoughtTokens': thoughtTokens,
    if (totalTokens != null) 'totalTokens': totalTokens,
  };
}

/// Result returned by `session/prompt`.
final class SessionPromptResult {
  const SessionPromptResult({required this.stopReason, this.usage, this.meta});

  factory SessionPromptResult.fromJson(Map<String, Object?> json) {
    final usageMap = optionalJsonMap(json['usage'], context: 'prompt.usage');
    return SessionPromptResult(
      stopReason: StopReason.fromWire(optionalString(json, 'stopReason')),
      usage: usageMap != null ? TokenUsage.fromJson(usageMap) : null,
      meta: optionalJsonMap(json['_meta'], context: 'session/prompt._meta'),
    );
  }

  final StopReason stopReason;
  final TokenUsage? usage;
  final Map<String, Object?>? meta;
}

/// Result returned by `session/set_config_option`.
final class SetConfigOptionResult {
  const SetConfigOptionResult({required this.configOptions});

  factory SetConfigOptionResult.fromJson(Map<String, Object?> json) =>
      SetConfigOptionResult(
        configOptions: optionalList(
          json,
          'configOptions',
          (raw) => ConfigOption.fromJson(
            requireJsonMap(raw, context: 'ConfigOption'),
          ),
        ),
      );

  final List<ConfigOption> configOptions;
}

/// Option presented to the user in `session/request_permission`.
final class PermissionOption {
  const PermissionOption({
    required this.optionId,
    required this.name,
    required this.kind,
  });

  factory PermissionOption.fromJson(Map<String, Object?> json) =>
      PermissionOption(
        optionId: requireString(json, 'optionId', context: 'PermissionOption'),
        name:
            optionalString(json, 'name') ??
            requireString(json, 'optionId', context: 'PermissionOption'),
        kind: optionalString(json, 'kind') ?? 'allow_once',
      );

  final String optionId;
  final String name;
  final String kind;

  /// Whether this option grants permission (`allow_once`, `allow_always`, ...).
  bool get isAllow => kind.startsWith('allow');

  /// Whether this option denies permission (`reject_once`, `reject_always`, ...).
  bool get isReject => kind.startsWith('reject') || kind.startsWith('deny');
}

/// Incoming `session/request_permission` payload from an agent.
final class PermissionRequest {
  const PermissionRequest({
    required this.sessionId,
    required this.toolCall,
    required this.options,
  });

  factory PermissionRequest.fromJson(Map<String, Object?> json) =>
      PermissionRequest(
        sessionId: requireString(
          json,
          'sessionId',
          context: 'PermissionRequest',
        ),
        toolCall:
            optionalJsonMap(
              json['toolCall'],
              context: 'PermissionRequest.toolCall',
            ) ??
            const <String, Object?>{},
        options: optionalList(
          json,
          'options',
          (raw) => PermissionOption.fromJson(
            requireJsonMap(raw, context: 'PermissionOption'),
          ),
        ),
      );

  final String sessionId;
  final Map<String, Object?> toolCall;
  final List<PermissionOption> options;

  String? get toolCallId => optionalString(toolCall, 'toolCallId');
  String? get toolName => optionalString(toolCall, 'name');
  String? get title => optionalString(toolCall, 'title');
  String? get kind => optionalString(toolCall, 'kind');
  Object? get rawInput => toolCall['rawInput'] ?? toolCall['args'];

  /// Best shell command string extracted from [rawInput] when executing commands.
  String? get commandPreview {
    final input = rawInput;
    if (input is Map<Object?, Object?>) {
      for (final key in const [
        'CommandLine',
        'commandLine',
        'command',
        'cmd',
        'script',
      ]) {
        final value = input[key];
        if (value is String && value.trim().isNotEmpty) {
          return value.trim();
        }
      }
    }
    return null;
  }

  /// First allow-kind option (`allow_once` preferred over `allow_always`).
  PermissionOption? get primaryAllowOption {
    for (final opt in options) {
      if (opt.kind == 'allow_once') return opt;
    }
    for (final opt in options) {
      if (opt.isAllow) return opt;
    }
    return null;
  }

  /// Persistent/scoped allow option (`allow_always` preferred, or a second
  /// allow option distinct from [primaryAllowOption]).
  PermissionOption? get primaryAllowAlwaysOption {
    for (final opt in options) {
      if (opt.kind == 'allow_always') return opt;
    }
    final primaryId = primaryAllowOption?.optionId;
    for (final opt in options) {
      if (opt.isAllow && opt.optionId != primaryId) return opt;
    }
    return null;
  }

  /// First reject-kind option (`reject_once` preferred).
  PermissionOption? get primaryRejectOption {
    for (final opt in options) {
      if (opt.kind == 'reject_once') return opt;
    }
    for (final opt in options) {
      if (opt.isReject) return opt;
    }
    return null;
  }
}

/// Response outcome sent back for `session/request_permission`.
sealed class PermissionOutcome {
  const PermissionOutcome();

  Map<String, Object?> toResponseJson();
}

/// User selected one of the agent's offered permission options.
final class PermissionSelected extends PermissionOutcome {
  const PermissionSelected(this.optionId);

  final String optionId;

  @override
  Map<String, Object?> toResponseJson() => <String, Object?>{
    'outcome': <String, Object?>{'outcome': 'selected', 'optionId': optionId},
  };
}

/// Permission request was cancelled (or rejected without selecting an option).
final class PermissionCancelled extends PermissionOutcome {
  const PermissionCancelled();

  @override
  Map<String, Object?> toResponseJson() => <String, Object?>{
    'outcome': <String, Object?>{'outcome': 'cancelled'},
  };
}

/// Incoming ACP `elicitation/create` request sent by an agent to gather
/// structured user form input (`mode: "form"`) or prompt the user to visit an
/// external OAuth / verification URL (`mode: "url"`).
final class ElicitationRequest {
  const ElicitationRequest({
    required this.mode,
    required this.message,
    this.sessionId,
    this.toolCallId,
    this.requestId,
    this.elicitationId,
    this.url,
    this.requestedSchema,
    this.meta,
  });

  factory ElicitationRequest.fromJson(Map<String, Object?> json) =>
      ElicitationRequest(
        mode: optionalString(json, 'mode') ?? 'form',
        message: optionalString(json, 'message') ?? '',
        sessionId: optionalString(json, 'sessionId'),
        toolCallId: optionalString(json, 'toolCallId'),
        requestId: json['requestId'],
        elicitationId: optionalString(json, 'elicitationId'),
        url: optionalString(json, 'url'),
        requestedSchema: optionalJsonMap(
          json['requestedSchema'],
          context: 'ElicitationRequest.requestedSchema',
        ),
        meta: optionalJsonMap(json['_meta'], context: 'ElicitationRequest._meta'),
      );

  final String mode;
  final String message;
  final String? sessionId;
  final String? toolCallId;
  final Object? requestId;
  final String? elicitationId;
  final String? url;
  final Map<String, Object?>? requestedSchema;
  final Map<String, Object?>? meta;

  bool get isUrlMode => mode == 'url';
  bool get isFormMode => mode == 'form' || mode == 'openai/form';
}

/// User decision returned for an ACP `elicitation/create` request.
enum ElicitationAction {
  accept('accept'),
  decline('decline'),
  cancel('cancel');

  const ElicitationAction(this.wireValue);
  final String wireValue;
}

/// Response payload returned to the agent for `elicitation/create`.
final class ElicitationResponse {
  const ElicitationResponse({
    required this.action,
    this.content,
    this.meta,
  });

  const ElicitationResponse.accept([this.content, this.meta])
    : action = ElicitationAction.accept;

  const ElicitationResponse.decline()
    : action = ElicitationAction.decline,
      content = null,
      meta = null;

  const ElicitationResponse.cancel()
    : action = ElicitationAction.cancel,
      content = null,
      meta = null;

  final ElicitationAction action;
  final Map<String, Object?>? content;
  final Map<String, Object?>? meta;

  Map<String, Object?> toResponseJson() => <String, Object?>{
    'action': action.wireValue,
    'content': ?content,
    '_meta': ?meta,
  };
}

/// Incoming ACP `elicitation/complete` notification sent when an out-of-band
/// URL elicitation finishes.
final class ElicitationCompleteEvent {
  const ElicitationCompleteEvent({required this.elicitationId});

  factory ElicitationCompleteEvent.fromJson(Map<String, Object?> json) =>
      ElicitationCompleteEvent(
        elicitationId: requireString(
          json,
          'elicitationId',
          context: 'ElicitationCompleteEvent',
        ),
      );

  final String elicitationId;
}
