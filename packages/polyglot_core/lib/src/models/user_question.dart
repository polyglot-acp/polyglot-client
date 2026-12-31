import 'dart:convert';

import 'package:acp/models.dart';

import '../hub/hub_catalog_types.dart';

/// How answering a [PendingQuestionPrompt] sends the user's response back.
enum QuestionReplyMode {
  /// Turn-based follow-up prompt (e.g., Antigravity's `ask_question` tool).
  followUpPrompt,

  /// Live JSON-RPC ACP `elicitation/create` (`mode: "form"`) response.
  elicitationForm,

  /// Live JSON-RPC ACP `elicitation/create` (`mode: "url"`) browser action.
  elicitationUrl,
}

/// One selectable choice inside a [UserQuestionItem].
final class UserQuestionOption {
  const UserQuestionOption({
    required this.value,
    required this.label,
    this.description,
    this.isRecommended = false,
  });

  /// Parses an option label, extracting leading or trailing `(Recommended)`
  /// into a clean semantic badge instead of cluttering the display label.
  factory UserQuestionOption.fromRawLabel(
    String raw, {
    String? value,
    String? description,
  }) {
    final trimmed = raw.trim();
    final leadingRec = RegExp(
      r'^\(\s*recommended\s*\)\s*[-:—]?\s*',
      caseSensitive: false,
    );
    final trailingRec = RegExp(
      r'\s*\(\s*recommended\s*\)\s*$',
      caseSensitive: false,
    );
    final isRec = leadingRec.hasMatch(trimmed) || trailingRec.hasMatch(trimmed);
    var cleaned = trimmed;
    if (leadingRec.hasMatch(cleaned)) {
      cleaned = cleaned.replaceFirst(leadingRec, '').trim();
    }
    if (trailingRec.hasMatch(cleaned)) {
      cleaned = cleaned.replaceFirst(trailingRec, '').trim();
    }
    return UserQuestionOption(
      value: value ?? trimmed,
      label: cleaned.isNotEmpty ? cleaned : trimmed,
      description: description?.trim().isEmpty == true
          ? null
          : description?.trim(),
      isRecommended: isRec,
    );
  }

  final String value;
  final String label;
  final String? description;
  final bool isRecommended;
}

/// One structured question asked by an agent (single-select, multi-select, or
/// free-text input).
final class UserQuestionItem {
  const UserQuestionItem({
    required this.id,
    required this.question,
    this.header,
    this.options = const [],
    this.isMultiSelect = false,
    this.allowOther = true,
    this.customPlaceholder,
    this.isSecret = false,
    this.noteFieldId,
    this.otherSentinelValue,
    this.isBoolean = false,
    this.isNumeric = false,
  });

  final String id;
  final String question;
  final String? header;
  final List<UserQuestionOption> options;
  final bool isMultiSelect;
  final bool allowOther;
  final String? customPlaceholder;
  final bool isSecret;
  final String? noteFieldId;
  final String? otherSentinelValue;
  final bool isBoolean;
  final bool isNumeric;
}

/// User's selected answer(s) and/or custom `"Other"` text for one question.
final class UserQuestionAnswer {
  const UserQuestionAnswer({
    this.selectedValues = const [],
    this.customText,
  });

  final List<String> selectedValues;
  final String? customText;

  bool get hasCustomText =>
      customText != null && customText!.trim().isNotEmpty;

  bool get isEmpty => selectedValues.isEmpty && !hasCustomText;

  bool get isNotEmpty => !isEmpty;
}

/// Active question or form prompt awaiting user input in a Polyglot session.
final class PendingQuestionPrompt {
  const PendingQuestionPrompt({
    required this.id,
    required this.mode,
    required this.questions,
    required this.receivedAt,
    this.message,
    this.url,
  });

  final String id;
  final QuestionReplyMode mode;
  final List<UserQuestionItem> questions;
  final DateTime receivedAt;
  final String? message;
  final String? url;

  bool get isUrlPrompt => mode == QuestionReplyMode.elicitationUrl;

  /// Returns whether a tool call name/title represents an interactive
  /// `ask_question` tool call (e.g., Antigravity `ask_question`).
  static bool isAskQuestionTool(String? name, String? title) {
    final n = name?.toLowerCase().trim() ?? '';
    final t = title?.toLowerCase().trim() ?? '';
    return n == 'ask_question' ||
        n.endsWith(':ask_question') ||
        n.endsWith('/ask_question') ||
        t == 'ask_question' ||
        t == 'run ask_question';
  }

  /// Extracts a structured [PendingQuestionPrompt] from an `ask_question` tool
  /// call's `rawInput` / `args`, or returns `null` if not applicable.
  static PendingQuestionPrompt? tryFromAskQuestionTool({
    required String toolCallId,
    required String? name,
    required String? title,
    required Object? rawInput,
    required DateTime now,
  }) {
    if (!isAskQuestionTool(name, title)) return null;
    if (rawInput is! Map<Object?, Object?>) return null;
    final rawQuestions = rawInput['questions'];
    if (rawQuestions is! List<Object?> || rawQuestions.isEmpty) return null;

    final parsed = <UserQuestionItem>[];
    for (var i = 0; i < rawQuestions.length; i++) {
      final item = rawQuestions[i];
      if (item is! Map<Object?, Object?>) continue;
      final qText = (item['question'] as String?)?.trim();
      if (qText == null || qText.isEmpty) continue;
      final header = (item['header'] as String?)?.trim();
      final rawType = (item['type'] as String?)?.toLowerCase().trim() ?? '';
      final multi =
          item['is_multi_select'] == true ||
          item['isMultiSelect'] == true ||
          item['multi_select'] == true ||
          item['multiSelect'] == true ||
          rawType == 'multi_select' ||
          rawType == 'multiselect';
      final rawOpts = item['options'];
      final options = <UserQuestionOption>[];
      if (rawOpts is List<Object?>) {
        for (final rawOpt in rawOpts) {
          if (rawOpt is String && rawOpt.trim().isNotEmpty) {
            options.add(UserQuestionOption.fromRawLabel(rawOpt));
          } else if (rawOpt is Map<Object?, Object?>) {
            final label =
                (rawOpt['label'] as String?) ??
                (rawOpt['title'] as String?) ??
                (rawOpt['value'] as String?);
            if (label != null && label.trim().isNotEmpty) {
              options.add(
                UserQuestionOption.fromRawLabel(
                  label,
                  value: (rawOpt['value'] as String?) ?? label.trim(),
                  description: rawOpt['description'] as String?,
                ),
              );
            }
          }
        }
      }
      parsed.add(
        UserQuestionItem(
          id: (item['id'] as String?)?.trim().isNotEmpty == true
              ? (item['id']! as String).trim()
              : 'q_$i',
          question: qText,
          header: (header != null && header.isNotEmpty) ? header : null,
          options: List<UserQuestionOption>.unmodifiable(options),
          isMultiSelect: multi,
          allowOther: item['allow_other'] != false && item['allowOther'] != false,
        ),
      );
    }
    if (parsed.isEmpty) return null;
    return PendingQuestionPrompt(
      id: toolCallId,
      mode: QuestionReplyMode.followUpPrompt,
      questions: List<UserQuestionItem>.unmodifiable(parsed),
      receivedAt: now,
    );
  }

  /// Converts a canonical ADR 0007 wire [PendingQuestionPayload] received over
  /// the Hub into a [PendingQuestionPrompt] while preserving `noteFieldId`,
  /// `otherSentinelValue`, `isSecret`, `isBoolean`, and `isNumeric`.
  static PendingQuestionPrompt fromWirePayload(
    PendingQuestionPayload payload, {
    required DateTime now,
  }) => PendingQuestionPrompt(
    id: payload.id,
    mode: switch (payload.mode) {
      PendingQuestionMode.followUpPrompt => QuestionReplyMode.followUpPrompt,
      PendingQuestionMode.elicitationForm => QuestionReplyMode.elicitationForm,
      PendingQuestionMode.elicitationUrl => QuestionReplyMode.elicitationUrl,
    },
    message: payload.message,
    url: payload.url,
    receivedAt: now,
    questions: List<UserQuestionItem>.unmodifiable(
      payload.questions.map(
        (q) => UserQuestionItem(
          id: q.id,
          question: q.question,
          header: q.header,
          options: List<UserQuestionOption>.unmodifiable(
            q.options.map(
              (o) => UserQuestionOption(
                value: o.value,
                label: o.label,
                description: o.description,
                isRecommended: o.isRecommended,
              ),
            ),
          ),
          isMultiSelect: q.isMultiSelect,
          allowOther: q.allowOther,
          customPlaceholder: q.customPlaceholder,
          isSecret: q.isSecret,
          noteFieldId: q.noteFieldId,
          otherSentinelValue: q.otherSentinelValue,
          isBoolean: q.isBoolean,
          isNumeric: q.isNumeric,
        ),
      ),
    ),
  );

  /// Parses an incoming ACP `elicitation/create` request (`form` or `url`) into
  /// a unified [PendingQuestionPrompt].
  static PendingQuestionPrompt fromElicitationRequest(
    ElicitationRequest request, {
    required DateTime now,
  }) {
    final id =
        request.elicitationId ??
        request.toolCallId ??
        'elicit-${now.microsecondsSinceEpoch}';
    if (request.isUrlMode) {
      return PendingQuestionPrompt(
        id: id,
        mode: QuestionReplyMode.elicitationUrl,
        questions: const [],
        receivedAt: now,
        message: request.message.trim().isNotEmpty
            ? request.message.trim()
            : 'The agent wants to open a link in your browser.',
        url: request.url,
      );
    }

    final schema = request.requestedSchema;
    final rawProps = schema?['properties'];
    if (rawProps is! Map<Object?, Object?> || rawProps.isEmpty) {
      return PendingQuestionPrompt(
        id: id,
        mode: QuestionReplyMode.elicitationForm,
        receivedAt: now,
        message: request.message.trim().isNotEmpty
            ? request.message.trim()
            : null,
        questions: [
          UserQuestionItem(
            id: 'answer',
            question: request.message.trim().isNotEmpty
                ? request.message.trim()
                : 'Enter your response',
            allowOther: true,
          ),
        ],
      );
    }

    // Identify companion free-text note/other fields so they fold seamlessly
    // into the parent question's inline "Other…" input:
    // - Codex: `_meta.codex.role == 'user_note'` (`<id>_note`)
    // - Antigravity: `<id>_other` companion property alongside `<id>`
    final noteFieldByParent = <String, String>{};
    final noteFieldIds = <String>{};
    for (final entry in rawProps.entries) {
      final key = entry.key?.toString();
      final prop = entry.value;
      if (key == null || prop is! Map<Object?, Object?>) continue;
      final meta = prop['_meta'];
      if (meta is Map<Object?, Object?>) {
        final codex = meta['codex'];
        if (codex is Map<Object?, Object?> && codex['role'] == 'user_note') {
          final parentId = codex['questionId']?.toString();
          if (parentId != null && parentId.isNotEmpty) {
            noteFieldByParent[parentId] = key;
            noteFieldIds.add(key);
            continue;
          }
        }
      }
      for (final suffix in const ['__other', '_other', '_note']) {
        if (key.endsWith(suffix) && key.length > suffix.length) {
          final parentId = key.substring(0, key.length - suffix.length);
          if (rawProps.containsKey(parentId)) {
            noteFieldByParent[parentId] = key;
            noteFieldIds.add(key);
            break;
          }
        }
      }
    }

    final items = <UserQuestionItem>[];
    for (final entry in rawProps.entries) {
      final key = entry.key?.toString();
      final prop = entry.value;
      if (key == null || noteFieldIds.contains(key)) continue;
      if (prop is! Map<Object?, Object?>) continue;

      final type = (prop['type'] as String?)?.toLowerCase().trim() ?? 'string';
      final title = (prop['title'] as String?)?.trim() ?? key;
      final description = (prop['description'] as String?)?.trim();
      final meta = prop['_meta'];
      final codexMeta = meta is Map<Object?, Object?> ? meta['codex'] : null;
      final isSecret =
          codexMeta is Map<Object?, Object?> && codexMeta['isSecret'] == true;
      final hasNoteField = noteFieldByParent.containsKey(key);
      final isCodexOther =
          hasNoteField ||
          (codexMeta is Map<Object?, Object?> && codexMeta['isOther'] == true);

      if (type == 'boolean') {
        items.add(
          UserQuestionItem(
            id: key,
            question: title,
            header: description,
            options: const [
              UserQuestionOption(value: 'true', label: 'Yes'),
              UserQuestionOption(value: 'false', label: 'No'),
            ],
            allowOther: false,
            isBoolean: true,
          ),
        );
        continue;
      }

      var isMulti = false;
      List<UserQuestionOption> options = const [];
      if (type == 'array') {
        isMulti = true;
        final itemsSchema = prop['items'];
        if (itemsSchema is Map<Object?, Object?>) {
          options = _parseSchemaOptions(itemsSchema);
        }
      } else {
        options = _parseSchemaOptions(prop);
      }

      // Fold synthetic "None of the above" sentinel into the unified "Other…"
      // inline input when paired with Codex's `_note` field.
      String? sentinel;
      if (isCodexOther && options.isNotEmpty) {
        final filtered = <UserQuestionOption>[];
        for (final opt in options) {
          if (opt.value.toLowerCase() == 'none of the above') {
            sentinel = opt.value;
          } else {
            filtered.add(opt);
          }
        }
        options = filtered;
      }

      items.add(
        UserQuestionItem(
          id: key,
          question: title,
          header: (description != null && description.isNotEmpty)
              ? description
              : null,
          options: List<UserQuestionOption>.unmodifiable(options),
          isMultiSelect: isMulti,
          // Always allow typing a custom "Other" answer for string/array choice
          // questions (Codex & Antigravity both accept custom answers).
          allowOther: true,
          isSecret: isSecret,
          noteFieldId: noteFieldByParent[key],
          otherSentinelValue: sentinel,
          isNumeric: type == 'number' || type == 'integer',
        ),
      );
    }

    return PendingQuestionPrompt(
      id: id,
      mode: QuestionReplyMode.elicitationForm,
      receivedAt: now,
      message: request.message.trim().isNotEmpty
          ? request.message.trim()
          : null,
      questions: List<UserQuestionItem>.unmodifiable(items),
    );
  }

  static List<UserQuestionOption> _parseSchemaOptions(
    Map<Object?, Object?> schema,
  ) {
    final oneOf = schema['oneOf'] ?? schema['anyOf'];
    if (oneOf is List<Object?> && oneOf.isNotEmpty) {
      final out = <UserQuestionOption>[];
      for (final raw in oneOf) {
        if (raw is! Map<Object?, Object?>) continue;
        final val = raw['const']?.toString();
        final label = (raw['title'] as String?) ?? val;
        if (val != null && label != null && label.trim().isNotEmpty) {
          out.add(
            UserQuestionOption.fromRawLabel(
              label,
              value: val,
              description: raw['description'] as String?,
            ),
          );
        }
      }
      if (out.isNotEmpty) return out;
    }

    final rawEnum = schema['enum'];
    final rawNames = schema['enumNames'];
    if (rawEnum is List<Object?> && rawEnum.isNotEmpty) {
      final out = <UserQuestionOption>[];
      for (var i = 0; i < rawEnum.length; i++) {
        final val = rawEnum[i]?.toString();
        if (val == null || val.isEmpty) continue;
        final display =
            (rawNames is List<Object?> && i < rawNames.length)
            ? rawNames[i]?.toString() ?? val
            : val;
        out.add(UserQuestionOption.fromRawLabel(display, value: val));
      }
      return out;
    }
    return const [];
  }

  /// Formats answers into a clean, natural follow-up prompt string for
  /// turn-based `ask_question` agents (Antigravity).
  String formatFollowUpPrompt(Map<String, UserQuestionAnswer> answers) {
    String describeAnswer(UserQuestionItem item, UserQuestionAnswer ans) {
      final parts = <String>[];
      for (final val in ans.selectedValues) {
        final matched = item.options
            .where((o) => o.value == val)
            .firstOrNull;
        parts.add(matched?.label ?? val);
      }
      if (ans.hasCustomText) {
        parts.add(ans.customText!.trim());
      }
      return parts.join(', ');
    }

    if (questions.length == 1) {
      final q = questions.first;
      final ans = answers[q.id];
      if (ans == null || ans.isEmpty) return '';
      return describeAnswer(q, ans);
    }

    final lines = <String>[];
    for (var i = 0; i < questions.length; i++) {
      final q = questions[i];
      final ans = answers[q.id];
      if (ans == null || ans.isEmpty) continue;
      lines.add('${i + 1}. ${q.question}: ${describeAnswer(q, ans)}');
    }
    return lines.join('\n');
  }

  /// Builds the structured JSON `content` map for an ACP `elicitation/create`
  /// `accept` response (compatible with Codex & standard ACP form schemas).
  Map<String, Object?> buildElicitationContent(
    Map<String, UserQuestionAnswer> answers,
  ) {
    final content = <String, Object?>{};
    for (final item in questions) {
      final ans = answers[item.id];
      if (ans == null || ans.isEmpty) continue;

      if (item.isBoolean) {
        final first = ans.selectedValues.firstOrNull;
        if (first != null) {
          content[item.id] = first == 'true';
        }
        continue;
      }

      if (item.isMultiSelect) {
        if (item.noteFieldId != null) {
          if (ans.selectedValues.isNotEmpty) {
            content[item.id] = List<String>.of(ans.selectedValues);
          }
          if (ans.hasCustomText) {
            content[item.noteFieldId!] = ans.customText!.trim();
          }
        } else {
          final values = <String>[
            ...ans.selectedValues,
            if (ans.hasCustomText) ans.customText!.trim(),
          ];
          if (values.isNotEmpty) {
            content[item.id] = values;
          }
        }
        continue;
      }

      if (item.noteFieldId != null) {
        if (ans.selectedValues.isNotEmpty) {
          content[item.id] = ans.selectedValues.first;
        } else if (ans.hasCustomText && item.otherSentinelValue != null) {
          content[item.id] = item.otherSentinelValue!;
        }
        if (ans.hasCustomText) {
          content[item.noteFieldId!] = ans.customText!.trim();
        }
        continue;
      }

      final chosen = ans.selectedValues.isNotEmpty
          ? ans.selectedValues.first
          : ans.customText!.trim();
      if (item.isNumeric) {
        final numVal = num.tryParse(chosen);
        content[item.id] = numVal ?? chosen;
      } else {
        content[item.id] = chosen;
      }
    }
    return content;
  }

  /// Strips Antigravity's redundant plain-text fallback question listing
  /// (e.g. `What is your favorite color?\n- [1] Red\n- [2] Blue`) when the
  /// structured interactive Question Card is already displayed, preserving any
  /// preceding explanatory prose intact.
  String stripDuplicateFallbackText(String assistantText) {
    if (mode != QuestionReplyMode.followUpPrompt || questions.isEmpty) {
      return assistantText;
    }
    final lines = assistantText.split('\n');
    final firstQuestion = questions.first.question.trim().toLowerCase();
    // Locate where the duplicated question/option block begins.
    var cutIndex = -1;
    for (var i = 0; i < lines.length; i++) {
      final norm = lines[i].trim().toLowerCase();
      if (norm.isEmpty) continue;
      final matchesQuestion =
          norm == firstQuestion ||
          norm.replaceFirst(RegExp(r'^\d+[.)]\s*'), '') == firstQuestion;
      if (matchesQuestion) {
        // Confirm at least one `- [1]` option bullet follows shortly after.
        final hasNumberedBullet = lines
            .skip(i + 1)
            .take(6)
            .any((l) => RegExp(r'^[-*]\s*\[\d+\]\s+').hasMatch(l.trim()));
        if (hasNumberedBullet) {
          cutIndex = i;
          break;
        }
      }
    }
    if (cutIndex < 0) return assistantText;
    return lines.sublist(0, cutIndex).join('\n').trimRight();
  }

  /// Extracts a generative-UI `ask_user_input_v2` / `ask_user_input` JSON block
  /// emitted inline by Codex/GPT models (e.g. `ṆgenuiÖ{"ask_user_input_v2":{...}}Ộ`)
  /// into a structured [PendingQuestionPrompt] and returns the cleaned message
  /// with the raw delimiter token stripped.
  static ({PendingQuestionPrompt prompt, String cleanedText})?
  extractFromGenUiText(
    String assistantText, {
    required String id,
    required DateTime now,
  }) {
    final markerMatch = RegExp(
      r'[^\s\n{]*genui[^\s\n{]*\{|\{\s*"ask_user_input(?:_v2)?"\s*:',
      caseSensitive: false,
    ).firstMatch(assistantText);
    if (markerMatch == null) return null;

    final openBrace = assistantText.indexOf('{', markerMatch.start);
    if (openBrace < 0) return null;

    // Walk balanced JSON object braces (respecting quoted strings & escapes).
    var depth = 0;
    var inString = false;
    var escaped = false;
    var closeBrace = -1;
    for (var i = openBrace; i < assistantText.length; i++) {
      final ch = assistantText.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == 0x5C) {
          // '\'
          escaped = true;
        } else if (ch == 0x22) {
          // '"'
          inString = false;
        }
        continue;
      }
      if (ch == 0x22) {
        inString = true;
      } else if (ch == 0x7B) {
        // '{'
        depth++;
      } else if (ch == 0x7D) {
        // '}'
        depth--;
        if (depth == 0) {
          closeBrace = i;
          break;
        }
      }
    }
    if (closeBrace < 0) return null;

    final jsonText = assistantText.substring(openBrace, closeBrace + 1);
    Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } catch (_) {
      return null;
    }
    if (decoded is! Map<Object?, Object?>) return null;

    final payload =
        decoded['ask_user_input_v2'] ?? decoded['ask_user_input'] ?? decoded;
    if (payload is! Map<Object?, Object?>) return null;
    final rawQuestions = payload['questions'];
    if (rawQuestions is! List<Object?> || rawQuestions.isEmpty) return null;

    final items = <UserQuestionItem>[];
    for (var i = 0; i < rawQuestions.length; i++) {
      final rawQ = rawQuestions[i];
      if (rawQ is! Map<Object?, Object?>) continue;
      final qText = (rawQ['question'] as String?)?.trim();
      if (qText == null || qText.isEmpty) continue;
      final rawType = (rawQ['type'] as String?)?.toLowerCase().trim() ?? '';
      final isMulti =
          rawType == 'multi_select' ||
          rawType == 'multiselect' ||
          rawQ['is_multi_select'] == true ||
          rawQ['isMultiSelect'] == true;
      final placeholder =
          (rawQ['free_text_placeholder'] as String?)?.trim() ??
          (rawQ['placeholder'] as String?)?.trim();

      final options = <UserQuestionOption>[];
      final rawOpts = rawQ['options'];
      if (rawOpts is List<Object?>) {
        for (final rawOpt in rawOpts) {
          if (rawOpt is String && rawOpt.trim().isNotEmpty) {
            options.add(UserQuestionOption.fromRawLabel(rawOpt));
          } else if (rawOpt is Map<Object?, Object?>) {
            final label =
                (rawOpt['label'] as String?) ??
                (rawOpt['title'] as String?) ??
                (rawOpt['value'] as String?);
            if (label != null && label.trim().isNotEmpty) {
              options.add(
                UserQuestionOption.fromRawLabel(
                  label,
                  value: (rawOpt['value'] as String?) ?? label.trim(),
                  description: rawOpt['description'] as String?,
                ),
              );
            }
          }
        }
      }

      items.add(
        UserQuestionItem(
          id: (rawQ['id'] as String?)?.trim().isNotEmpty == true
              ? (rawQ['id']! as String).trim()
              : 'q_$i',
          question: qText,
          header: (rawQ['header'] as String?)?.trim(),
          options: List<UserQuestionOption>.unmodifiable(options),
          isMultiSelect: isMulti,
          allowOther: true,
          customPlaceholder:
              (placeholder != null && placeholder.isNotEmpty)
              ? placeholder
              : null,
        ),
      );
    }
    if (items.isEmpty) return null;

    // Strip any trailing non-whitespace closing token delimiter (like `Ộ`) too.
    var endCut = closeBrace + 1;
    while (endCut < assistantText.length) {
      final code = assistantText.codeUnitAt(endCut);
      if (code > 127) {
        endCut++;
      } else {
        break;
      }
    }
    final before = assistantText.substring(0, markerMatch.start).trimRight();
    final after = assistantText.substring(endCut).trimLeft();
    final cleaned = [
      if (before.isNotEmpty) before,
      if (after.isNotEmpty) after,
    ].join('\n\n');

    return (
      prompt: PendingQuestionPrompt(
        id: id,
        mode: QuestionReplyMode.followUpPrompt,
        questions: List<UserQuestionItem>.unmodifiable(items),
        receivedAt: now,
      ),
      cleanedText: cleaned,
    );
  }
}
