import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/services/composer_history_service.dart';
import 'package:polyglot/services/workspace_file_indexer.dart';
import 'package:polyglot/session/slash_command_catalog.dart';
import 'package:polyglot/ui/features/composer/composer_overlays.dart';
import 'package:polyglot/ui/features/composer/controllers/composer_attachment_coordinator.dart';
import 'package:polyglot/ui/features/composer/controllers/composer_history_coordinator.dart';
import 'package:polyglot/ui/features/composer/controllers/composer_popover_coordinator.dart';

void main() {
  group('ComposerAttachmentCoordinator', () {
    test('deduplicates files/sessions and stages chunked remote uploads', () async {
      final uploadCompleter = Completer<HubFileTransferResultFile>();
      final abortedTransfers = <(String, String)>[];

      final coordinator = ComposerAttachmentCoordinator(
        uploadRemoteFileProvider: () => ({
          required String filename,
          required List<int> bytes,
          String? transferId,
          String? mimeType,
          HubRelayCancellationToken? cancelToken,
          void Function(int percent)? onProgress,
        }) {
          onProgress?.call(45);
          return uploadCompleter.future;
        },
        abortRemoteFileTransferProvider: () =>
            (String transferId, {String? reason}) async {
              abortedTransfers.add((transferId, reason ?? ''));
            },
      );
      addTearDown(coordinator.dispose);

      final img = ComposerAttachment.image(
        id: coordinator.nextAttachmentId(),
        displayName: 'shot.png',
        mimeType: 'image/png',
        bytes: Uint8List.fromList(const <int>[1, 2, 3]),
        path: '/tmp/shot.png',
      );
      coordinator.addUniqueAttachments(<ComposerAttachment>[
        img,
        img,
      ], uploadIfRemote: true);

      expect(coordinator.attachments, hasLength(1));
      expect(coordinator.hasBlockingUpload, isTrue);
      expect(coordinator.attachments.single.uploadProgress, 45);

      uploadCompleter.complete(
        const HubFileTransferResultFile(
          resolvedPath: '/remote/staged/shot.png',
          displayName: 'shot.png',
          mimeType: 'image/png',
          byteSize: 3,
          isImage: true,
        ),
      );
      await Future<void>.microtask(() {});

      expect(coordinator.hasBlockingUpload, isFalse);
      expect(coordinator.attachments.single.path, '/remote/staged/shot.png');
      expect(coordinator.attachments.single.isRemoteStaged, isTrue);

      coordinator.handleRemoteTargetChanged();
      expect(coordinator.attachments, isEmpty);
      expect(abortedTransfers, isEmpty);
    });

    test('aborts active remote transfer when attachment is removed', () async {
      final uploadCompleter = Completer<HubFileTransferResultFile>();
      final aborted = <String>[];
      late HubRelayCancellationToken capturedToken;

      final coordinator = ComposerAttachmentCoordinator(
        uploadRemoteFileProvider: () => ({
          required String filename,
          required List<int> bytes,
          String? transferId,
          String? mimeType,
          HubRelayCancellationToken? cancelToken,
          void Function(int percent)? onProgress,
        }) {
          capturedToken = cancelToken!;
          return uploadCompleter.future;
        },
        abortRemoteFileTransferProvider: () =>
            (String transferId, {String? reason}) async {
              aborted.add('$transferId:$reason');
            },
      );
      addTearDown(coordinator.dispose);

      final img = ComposerAttachment.image(
        id: 'att-img',
        displayName: 'shot.png',
        mimeType: 'image/png',
        bytes: Uint8List.fromList(const <int>[7, 8, 9]),
      );
      coordinator.addUniqueAttachments(<ComposerAttachment>[
        img,
      ], uploadIfRemote: true);
      final transferId = coordinator.attachments.single.transferId!;

      coordinator.removeAttachment('att-img');

      expect(coordinator.attachments, isEmpty);
      expect(capturedToken.isCancelled, isTrue);
      expect(aborted, <String>['$transferId:removed_by_user']);
    });
  });

  group('ComposerHistoryCoordinator', () {
    test('recalls prompts and restores unsent draft on ArrowDown', () {
      final service = ComposerHistoryService(loadOsShellHistory: false);
      final coordinator = ComposerHistoryCoordinator(
        historyProvider: () => service,
      );
      addTearDown(() {
        coordinator.dispose();
        service.dispose();
      });

      coordinator.recordPrompt('first prompt');
      coordinator.recordPrompt('second prompt', workflowModeName: 'plan');

      final up1 = coordinator.navigate(
        up: true,
        text: 'draft in progress',
        selection: const TextSelection.collapsed(offset: 17),
        currentShellMode: null,
        currentWorkflowMode: null,
        canRunShellCommand: true,
      );
      expect(up1.handled, isTrue);
      expect(up1.recall?.text, 'second prompt');
      expect(up1.recall?.workflowMode, ComposerWorkflowMode.plan);
      coordinator.markRecalledText(up1.recall!.text);

      final up2 = coordinator.navigate(
        up: true,
        text: 'second prompt',
        selection: const TextSelection.collapsed(offset: 13),
        currentShellMode: null,
        currentWorkflowMode: ComposerWorkflowMode.plan,
        canRunShellCommand: true,
      );
      expect(up2.handled, isTrue);
      expect(up2.recall?.text, 'first prompt');
      coordinator.markRecalledText(up2.recall!.text);

      final down1 = coordinator.navigate(
        up: false,
        text: 'first prompt',
        selection: const TextSelection.collapsed(offset: 12),
        currentShellMode: null,
        currentWorkflowMode: null,
        canRunShellCommand: true,
      );
      expect(down1.handled, isTrue);
      expect(down1.recall?.text, 'second prompt');
      coordinator.markRecalledText(down1.recall!.text);

      final down2 = coordinator.navigate(
        up: false,
        text: 'second prompt',
        selection: const TextSelection.collapsed(offset: 13),
        currentShellMode: null,
        currentWorkflowMode: ComposerWorkflowMode.plan,
        canRunShellCommand: true,
      );
      expect(down2.handled, isTrue);
      expect(down2.recall?.text, 'draft in progress');
      expect(down2.recall?.isHistoryRecall, isFalse);
      expect(coordinator.historyIndex, -1);
    });
  });

  group('ComposerPopoverCoordinator', () {
    test(
      'transitions ! and !! into shell modes and handles stale async @ searches',
      () async {
        final firstSearch = Completer<List<WorkspaceContextItem>>();
        final secondSearch = Completer<List<WorkspaceContextItem>>();
        var searchCallCount = 0;

        final coordinator = ComposerPopoverCoordinator(
          workspaceSearch: ({
            required String workspacePath,
            required String query,
            required int limit,
          }) {
            searchCallCount++;
            return searchCallCount == 1
                ? firstSearch.future
                : secondSearch.future;
          },
        );
        final controller = TextEditingController();
        addTearDown(() {
          coordinator.dispose();
          controller.dispose();
        });

        ComposerPopoverContext makeCtx({
          ComposerWorkflowMode? workflow,
          String? workspacePath = '/workspace/demo',
        }) => (
          controller: controller,
          focusDialogOpen: false,
          heroMode: false,
          canRunShellCommand: true,
          activeWorkflowMode: workflow,
          providerKind: AgentProviderKind.antigravity,
          agentName: 'Antigravity',
          availableCommands: const <AvailableCommand>[],
          availableProfiles: const <AgentProfile>[],
          hubSkills: const [],
          workspacePath: workspacePath,
          availableSessions: const <SessionReferenceOption>[],
          shellAssistant: null,
          supportsWorkflowMode: (_) => true,
          onSchedulePostFrameUpdate: () {},
          onExitMarkdownPreview: () {},
          onPromoteWorkflowMode: (_) {},
        );

        controller.value = const TextEditingValue(
          text: '!git status',
          selection: TextSelection.collapsed(offset: 11),
        );
        coordinator.updateInlinePopovers(makeCtx());
        expect(coordinator.shellMode, ComposerShellMode.agentAware);
        expect(controller.text, 'git status');

        coordinator.exitShellMode(controller);
        controller.value = const TextEditingValue(
          text: 'check @app',
          selection: TextSelection.collapsed(offset: 10),
        );
        coordinator.updateInlinePopovers(makeCtx());
        expect(coordinator.hasMentionPopover, isTrue);
        expect(coordinator.mentionScanning, isTrue);

        controller.value = const TextEditingValue(
          text: 'check @app_s',
          selection: TextSelection.collapsed(offset: 12),
        );
        coordinator.updateInlinePopovers(makeCtx());

        // Complete the newer search first, then the stale search — stale results
        // must not overwrite newer matches.
        secondSearch.complete(const <WorkspaceContextItem>[
          WorkspaceContextItem(
            absolutePath: '/workspace/demo/app_shell.dart',
            relativePath: 'app_shell.dart',
            name: 'app_shell.dart',
            parentDir: '',
            isDirectory: false,
          ),
        ]);
        await Future<void>.microtask(() {});
        expect(coordinator.mentionMatches.map((m) => m.name), <String>[
          'app_shell.dart',
        ]);

        firstSearch.complete(const <WorkspaceContextItem>[
          WorkspaceContextItem(
            absolutePath: '/workspace/demo/stale.dart',
            relativePath: 'stale.dart',
            name: 'stale.dart',
            parentDir: '',
            isDirectory: false,
          ),
        ]);
        await Future<void>.microtask(() {});
        expect(coordinator.mentionMatches.map((m) => m.name), <String>[
          'app_shell.dart',
        ]);
      },
    );
  });
}
