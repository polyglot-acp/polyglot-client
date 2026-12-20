import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../../agents/composer_attachment.dart';
import '../../../../infra/clipboard_image.dart';
import '../../../../infra/hub_protocol.dart';
import '../composer_overlays.dart';

/// Coordinates composer draft attachments (images, files, folders, session
/// references, inline transcript quotes) and chunked remote file uploads.
///
/// Origin: ADR 0010 (Wave 2c) — extracted from `ComposerBar` so attachment
/// deduplication, remote staging lifecycle, and upload cancellation are
/// deterministic and unit-testable without a widget tree.
final class ComposerAttachmentCoordinator extends ChangeNotifier {
  ComposerAttachmentCoordinator({
    List<ComposerAttachment> initialAttachments = const <ComposerAttachment>[],
    this._uploadRemoteFileProvider,
    this._abortRemoteFileTransferProvider,
    this._workspacePathProvider,
  }) {
    _attachments.addAll(initialAttachments);
  }

  final RemoteFileUploader? Function()? _uploadRemoteFileProvider;
  final RemoteFileTransferAborter? Function()? _abortRemoteFileTransferProvider;
  final String? Function()? _workspacePathProvider;

  final List<ComposerAttachment> _attachments = <ComposerAttachment>[];
  final Map<String, ({String transferId, HubRelayCancellationToken token})>
  _activeUploads =
      <String, ({String transferId, HubRelayCancellationToken token})>{};

  String? _latestAddedQuoteId;
  int _attCounter = 0;
  bool _disposed = false;

  /// All attachments currently staged on the composer draft.
  List<ComposerAttachment> get attachments =>
      List<ComposerAttachment>.unmodifiable(_attachments);

  /// Whether any attachment is currently staged.
  bool get isNotEmpty => _attachments.isNotEmpty;

  /// Whether no attachments are staged.
  bool get isEmpty => _attachments.isEmpty;

  /// Most recently added transcript quote ID (used to auto-focus its comment box).
  String? get latestAddedQuoteId => _latestAddedQuoteId;

  /// Whether any attachment is actively uploading or failed to upload.
  bool get hasBlockingUpload =>
      _attachments.any((a) => a.isUploading || a.hasUploadError);

  /// Whether any non-quote attachment (image/file/folder/session) is staged.
  bool get hasNonQuoteAttachments =>
      _attachments.any((a) => a.kind != ComposerAttachmentKind.quote);

  /// Whether any transcript quote attachment is staged.
  bool get hasQuoteAttachments =>
      _attachments.any((a) => a.kind == ComposerAttachmentKind.quote);

  /// Non-quote attachments in insertion order.
  List<ComposerAttachment> get nonQuoteAttachments => _attachments
      .where((a) => a.kind != ComposerAttachmentKind.quote)
      .toList(growable: false);

  /// Quote attachments in insertion order.
  List<ComposerAttachment> get quoteAttachments => _attachments
      .where((a) => a.kind == ComposerAttachmentKind.quote)
      .toList(growable: false);

  /// Generates the next monotonic composer attachment identifier.
  String nextAttachmentId() => 'att-${++_attCounter}';

  /// Adds [incoming] attachments while deduplicating by local path or session
  /// identity, starting chunked remote uploads when [uploadIfRemote] is true
  /// and a remote uploader is active.
  void addUniqueAttachments(
    List<ComposerAttachment> incoming, {
    bool uploadIfRemote = false,
  }) {
    if (_disposed) return;
    final uploader = _uploadRemoteFileProvider?.call();
    final toUpload = <ComposerAttachment>[];
    for (final att in incoming) {
      final attLocalPath = att.localSourcePath ?? att.path;
      final dup =
          (attLocalPath != null &&
              _attachments.any(
                (existing) =>
                    (existing.localSourcePath ?? existing.path) != null &&
                    (existing.localSourcePath ?? existing.path) ==
                        attLocalPath &&
                    existing.kind == att.kind,
              )) ||
          (att.kind == ComposerAttachmentKind.session &&
              att.sourceSessionId != null &&
              _attachments.any(
                (existing) =>
                    existing.kind == ComposerAttachmentKind.session &&
                    existing.sourceSessionId == att.sourceSessionId &&
                    existing.sourceNodeId == att.sourceNodeId,
              ));
      if (!dup) {
        final shouldUpload =
            uploadIfRemote &&
            uploader != null &&
            (att.kind == ComposerAttachmentKind.file ||
                att.kind == ComposerAttachmentKind.image);
        if (shouldUpload) {
          final transferId = att.transferId ?? generateHubTransferId();
          final pending = att.copyWithUploadState(
            transferId: transferId,
            uploadStatus: ComposerAttachmentUploadStatus.uploading,
            uploadProgress: 0,
            clearUploadError: true,
            localSourcePath: attLocalPath,
          );
          _attachments.add(pending);
          toUpload.add(pending);
        } else {
          _attachments.add(att);
        }
      }
    }
    notifyListeners();
    for (final att in toUpload) {
      unawaited(_runRemoteUpload(att));
    }
  }

  /// Appends a single folder attachment directly (preserving prior picker behavior).
  void addFolderAttachment(ComposerAttachment folder) {
    if (_disposed) return;
    _attachments.add(folder);
    notifyListeners();
  }

  /// Appends a session mention attachment if not already staged.
  void addSessionMentionIfAbsent(ComposerAttachment sessionAttachment) {
    if (_disposed) return;
    final alreadyAttached = _attachments.any(
      (a) =>
          a.kind == ComposerAttachmentKind.session &&
          a.sourceSessionId == sessionAttachment.sourceSessionId &&
          a.sourceNodeId == sessionAttachment.sourceNodeId,
    );
    if (!alreadyAttached) {
      _attachments.add(sessionAttachment);
      notifyListeners();
    }
  }

  /// Appends a workspace file or folder mention attachment if not already staged.
  void addPathMentionIfAbsent(ComposerAttachment pathAttachment) {
    if (_disposed) return;
    final alreadyAttached = _attachments.any(
      (a) => a.path == pathAttachment.path,
    );
    if (!alreadyAttached) {
      _attachments.add(pathAttachment);
      notifyListeners();
    }
  }

  /// Drains pending attachments from [inbox] and returns the newest added quote
  /// ID (if any) so the composer can focus the quote comment box.
  String? drainInbox(ComposerAttachmentInbox? inbox) {
    if (_disposed || inbox == null || !inbox.hasPending) return null;
    final incoming = inbox.takePending();
    if (incoming.isEmpty) return null;
    String? addedQuoteId;
    for (final att in incoming) {
      if (att.kind == ComposerAttachmentKind.quote) {
        addedQuoteId = att.id;
      }
    }
    addUniqueAttachments(incoming);
    if (addedQuoteId != null) {
      _latestAddedQuoteId = addedQuoteId;
      notifyListeners();
    }
    return addedQuoteId;
  }

  /// Resolves host-dropped local file paths into attachments and stages uploads.
  Future<void> attachDroppedPaths(List<String> paths) async {
    if (_disposed || paths.isEmpty) return;
    final added = await ComposerAttachment.fromLocalPaths(
      paths,
      nextId: nextAttachmentId,
      workspacePath: _workspacePathProvider?.call(),
    );
    if (_disposed || added.isEmpty) return;
    addUniqueAttachments(added, uploadIfRemote: true);
  }

  /// Reads non-text clipboard images/files and stages them as attachments.
  Future<void> pasteClipboardAttachments() async {
    if (_disposed) return;
    final payload = await ClipboardImageReader.readNonTextAttachments();
    if (_disposed || payload == null || payload.isEmpty) return;
    final added = await ComposerAttachment.fromClipboardPayload(
      payload,
      nextId: nextAttachmentId,
      workspacePath: _workspacePathProvider?.call(),
    );
    if (_disposed || added.isEmpty) return;
    addUniqueAttachments(added, uploadIfRemote: true);
  }

  /// Retries a failed chunked remote upload for attachment [id].
  void retryUpload(String id) {
    if (_disposed) return;
    final idx = _attachments.indexWhere((a) => a.id == id);
    if (idx < 0 || _uploadRemoteFileProvider?.call() == null) return;
    final current = _attachments[idx];
    final transferId = current.transferId ?? generateHubTransferId();
    final retrying = current.copyWithUploadState(
      transferId: transferId,
      uploadStatus: ComposerAttachmentUploadStatus.uploading,
      uploadProgress: 0,
      clearUploadError: true,
    );
    _attachments[idx] = retrying;
    notifyListeners();
    unawaited(_runRemoteUpload(retrying));
  }

  /// Removes attachment [id], cancelling and aborting any active remote upload.
  void removeAttachment(String id) {
    if (_disposed) return;
    final active = _activeUploads.remove(id);
    active?.token.cancel();
    String? transferToAbort = active?.transferId;
    final idx = _attachments.indexWhere((a) => a.id == id);
    if (idx >= 0) {
      final removed = _attachments[idx];
      if (transferToAbort == null &&
          removed.transferId != null &&
          (removed.isUploading || removed.hasUploadError)) {
        transferToAbort = removed.transferId;
      }
    }
    if (transferToAbort != null) {
      final aborter = _abortRemoteFileTransferProvider?.call();
      if (aborter != null) {
        unawaited(aborter(transferToAbort, reason: 'removed_by_user'));
      }
    }
    _attachments.removeWhere((a) => a.id == id);
    if (_latestAddedQuoteId == id) {
      _latestAddedQuoteId = null;
    }
    notifyListeners();
  }

  /// Updates the inline user comment associated with transcript quote [quoteId].
  void updateQuoteComment(String quoteId, String comment) {
    final idx = _attachments.indexWhere((a) => a.id == quoteId);
    if (idx < 0) return;
    _attachments[idx] = _attachments[idx].copyWithComment(comment);
  }

  /// Returns an unmodifiable snapshot of current attachments and clears the
  /// draft list for submission.
  List<ComposerAttachment> takeForSubmission() {
    final snapshot = List<ComposerAttachment>.unmodifiable(_attachments);
    _attachments.clear();
    _latestAddedQuoteId = null;
    notifyListeners();
    return snapshot;
  }

  /// Replaces staged attachments when editing an existing queued prompt item.
  void replaceAttachments(List<ComposerAttachment> next) {
    if (_disposed) return;
    _attachments
      ..clear()
      ..addAll(next);
    notifyListeners();
  }

  /// Cancels all in-flight remote uploads and drops stale remote-staged
  /// attachments when switching the selected remote node target.
  void handleRemoteTargetChanged({
    RemoteFileTransferAborter? previousAborter,
  }) {
    if (_disposed) return;
    cancelAllActiveUploads(
      notifyAbort: true,
      aborterOverride: previousAborter,
    );
    final stale = _attachments
        .where(
          (a) =>
              a.transferId != null &&
              (a.isUploading || a.hasUploadError || a.isRemoteStaged),
        )
        .toList(growable: false);
    if (stale.isEmpty) return;
    for (final att in stale) {
      if (previousAborter != null &&
          att.transferId != null &&
          (att.isUploading || att.hasUploadError)) {
        unawaited(previousAborter(att.transferId!, reason: 'target_changed'));
      }
    }
    _attachments.removeWhere(
      (a) =>
          a.transferId != null &&
          (a.isUploading || a.hasUploadError || a.isRemoteStaged),
    );
    notifyListeners();
  }

  /// Cancels all in-flight remote upload tokens and optionally notifies the
  /// remote node to abort staging transfers.
  void cancelAllActiveUploads({
    required bool notifyAbort,
    RemoteFileTransferAborter? aborterOverride,
  }) {
    final entries = _activeUploads.values.toList(growable: false);
    _activeUploads.clear();
    final aborter = aborterOverride ?? _abortRemoteFileTransferProvider?.call();
    for (final entry in entries) {
      entry.token.cancel();
      if (notifyAbort && aborter != null) {
        unawaited(aborter(entry.transferId, reason: 'cancelled'));
      }
    }
  }

  Future<void> _runRemoteUpload(ComposerAttachment initial) async {
    final uploader = _uploadRemoteFileProvider?.call();
    if (uploader == null || _disposed) return;
    final transferId = initial.transferId ?? generateHubTransferId();
    final token = HubRelayCancellationToken();
    _activeUploads[initial.id]?.token.cancel();
    _activeUploads[initial.id] = (transferId: transferId, token: token);

    try {
      List<int>? rawBytes = initial.bytes;
      if (rawBytes == null) {
        final sourcePath = initial.localSourcePath ?? initial.path;
        if (sourcePath != null && sourcePath.isNotEmpty) {
          final file = File(sourcePath);
          if (await file.exists()) {
            rawBytes = await file.readAsBytes();
          }
        }
      }
      if (rawBytes == null) {
        throw const HubRelayException(
          'Local file could not be read for remote upload.',
        );
      }
      if (token.isCancelled || _disposed) return;

      final staged = await uploader(
        filename: initial.displayName,
        bytes: rawBytes,
        mimeType: initial.mimeType,
        transferId: transferId,
        cancelToken: token,
        onProgress: (pct) {
          if (_disposed || token.isCancelled) return;
          final idx = _attachments.indexWhere(
            (a) => a.id == initial.id && a.transferId == transferId,
          );
          if (idx < 0) return;
          if (_attachments[idx].uploadProgress == pct) return;
          _attachments[idx] = _attachments[idx].copyWithUploadState(
            uploadStatus: ComposerAttachmentUploadStatus.uploading,
            uploadProgress: pct,
          );
          notifyListeners();
        },
      );
      if (_disposed || token.isCancelled) return;
      final idx = _attachments.indexWhere(
        (a) => a.id == initial.id && a.transferId == transferId,
      );
      if (idx < 0) return;
      _attachments[idx] = _attachments[idx].copyWithUploadState(
        kind: staged.isImage
            ? ComposerAttachmentKind.image
            : _attachments[idx].kind,
        displayName: staged.displayName.isNotEmpty
            ? staged.displayName
            : _attachments[idx].displayName,
        path: staged.resolvedPath,
        clearRelativePath: true,
        mimeType: staged.mimeType ?? _attachments[idx].mimeType,
        byteSize: staged.byteSize > 0 ? staged.byteSize : rawBytes.length,
        uploadStatus: ComposerAttachmentUploadStatus.ready,
        uploadProgress: 100,
        clearUploadError: true,
      );
      notifyListeners();
    } on HubRelayCancelledException {
      // Cancelled by removal, target switch, or dispose.
    } catch (err) {
      if (_disposed || token.isCancelled) return;
      final idx = _attachments.indexWhere(
        (a) => a.id == initial.id && a.transferId == transferId,
      );
      if (idx < 0) return;
      final message = err is HubRelayException ? err.message : err.toString();
      _attachments[idx] = _attachments[idx].copyWithUploadState(
        uploadStatus: ComposerAttachmentUploadStatus.error,
        uploadError: message,
      );
      notifyListeners();
    } finally {
      final active = _activeUploads[initial.id];
      if (active != null && identical(active.token, token)) {
        _activeUploads.remove(initial.id);
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    cancelAllActiveUploads(notifyAbort: true);
    super.dispose();
  }
}
