import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;

import '../../infra/app_paths.dart';
import '../../infra/desktop_window.dart';
import '../../infra/file_preview_loader.dart';
import '../../infra/hub_protocol.dart';

/// Callback that uploads a raw file byte stream to the Hub's synchronous pipe
/// endpoint (`PUT /v1/nodes/{nodeId}/file-streams/{streamId}`).
typedef NodeFileStreamUploader =
    Future<void> Function({
      required String nodeId,
      required String streamId,
      required Stream<List<int>> body,
      required String contentType,
      int? contentLength,
      String? etag,
    });

/// Callback that resolves a raw transcript entry JSON map by `(sessionId,
/// entryId, traceEntryId)` for `node.file.stream.pull` `entry_asset` requests.
typedef EntryAssetRawEntryResolver =
    FutureOr<Map<String, Object?>?> Function({
      required String sessionId,
      required String entryId,
      String? traceEntryId,
    });

/// Handles incoming `node.file.stream.pull` frames on a Desktop Host node by
/// streaming raw local file bytes or embedded entry assets to the Hub without
/// base64 encoding inside WebSocket JSON (`ADR 0007 §4.6`).
final class RelayFileStreamUploader {
  /// Maximum raw file size allowed for on-demand HTTP binary file streaming
  /// (`64 MiB`, aligned with `polyglot-server` and `acpd-daemon`).
  static const int maxStreamFileBytes = kMaxFileStreamBytes;

  static const Set<String> _resizableStaticImageMimes = <String>{
    'image/png',
    'image/jpeg',
    'image/webp',
  };

  static final RegExp _winDriveAfterFileSchemeRe = RegExp(
    r'^[A-Za-z](?::|%3A)[/\\]',
    caseSensitive: false,
  );
  static final RegExp _winDriveRelativeRe = RegExp(r'^[A-Za-z]:(?![/\\])');
  static final RegExp _winVerbatimDrivePrefixRe = RegExp(
    r'^\\\\\?\\([A-Za-z]:\\.*)$',
  );
  static final RegExp _winNtUncOrDeviceTargetRe = RegExp(
    r'^(?:unc[/\\]|\\device\\|\\global\?\?\\|volume\{)',
    caseSensitive: false,
  );
  static final RegExp _encodedNulRe = RegExp(r'%00', caseSensitive: false);

  /// Returns `true` when [rawPath] is a Windows drive-relative path (e.g.
  /// `C:secret.txt` without a root separator after `:`).
  static bool isWindowsDriveRelativePath(String rawPath) =>
      _winDriveRelativeRe.hasMatch(rawPath.trim());

  /// Returns `true` when [rawPath] targets a UNC network share, a Win32 device
  /// namespace (`\\.\`, `\\?\`, `\??\`), a remote-host `file://` URI, or
  /// contains a NUL byte.
  static bool isUncOrDevicePath(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed.contains('\u0000') || _encodedNulRe.hasMatch(trimmed)) {
      return true;
    }

    if (trimmed.startsWith(r'\\') ||
        trimmed.startsWith('//') ||
        trimmed.startsWith(r'\/') ||
        trimmed.startsWith(r'/\') ||
        trimmed.startsWith(r'\??\')) {
      return true;
    }

    if (trimmed.toLowerCase().startsWith('file://')) {
      final remainder = trimmed.substring('file://'.length);
      if (remainder.startsWith('//') ||
          remainder.startsWith(r'\\') ||
          remainder.startsWith(r'\/') ||
          remainder.startsWith(r'/\') ||
          remainder.startsWith(r'/\\') ||
          remainder.startsWith('/?') ||
          remainder.startsWith('/.') ||
          remainder.startsWith(r'\??\')) {
        return true;
      }

      if (_winDriveAfterFileSchemeRe.hasMatch(remainder)) {
        return false;
      }

      final uri = Uri.tryParse(trimmed);
      if (uri != null) {
        final host = uri.host.trim().toLowerCase();
        if (host.isNotEmpty && host != 'localhost') {
          return true;
        }
        final decodedPath = uri.path;
        if (decodedPath.startsWith('//') ||
            decodedPath.startsWith(r'\\') ||
            decodedPath.startsWith(r'/\') ||
            decodedPath.startsWith(r'/\\') ||
            decodedPath.startsWith('/?/') ||
            decodedPath.startsWith('/./')) {
          return true;
        }
      } else {
        // Fallback when spaces/characters prevent Uri.tryParse from succeeding.
        final lowerRem = remainder.toLowerCase();
        final isLocalhost = lowerRem.startsWith('localhost/');
        final isSlashRooted = remainder.startsWith('/');
        if (!isLocalhost && !isSlashRooted) {
          return true;
        }
      }
    }

    return false;
  }

  /// Returns Polyglot's default app-managed safe readable directories for
  /// remote file streaming (scratch workspace, clipboard cache, media/transfer
  /// staging directories, and Antigravity brain artifacts).
  ///
  /// Excludes the raw app-data root itself so local credentials (`api.json`,
  /// `settings.json`, `polyglot.db`, browser profiles) are never exposed.
  static List<String> defaultAppSafeRoots({
    Map<String, String>? environment,
    String? systemTempPath,
  }) {
    final appPaths = AppPaths.resolve(environment: environment);
    final tempRoot = (systemTempPath != null && systemTempPath.trim().isNotEmpty)
        ? systemTempPath.trim()
        : Directory.systemTemp.path;
    final home = AppPaths.userHomeDir(environment: environment);
    return <String>[
      appPaths.scratchWorkspaceDirPath,
      p.join(appPaths.appDataDir, 'clipboard_cache'),
      p.join(appPaths.appDataDir, 'media'),
      p.join(appPaths.appDataDir, 'artifacts'),
      p.join(appPaths.appDataDir, 'transfers'),
      p.join(appPaths.appDataDir, 'polyglot-acpd-transfers'),
      p.join(tempRoot, 'polyglot-acpd-transfers'),
      if (home != null && home.trim().isNotEmpty) ...<String>[
        p.join(home, '.gemini', 'antigravity-cli', 'brain'),
        p.join(home, '.gemini', 'antigravity', 'brain'),
      ],
    ];
  }

  /// Handles a single `node.file.stream.pull` envelope from the Hub strictly
  /// according to `ADR 0007 §4.6` (`source.kind == 'path' | 'entry_asset'`).
  ///
  /// Legacy top-level `path` frames without a typed `source` discriminator are
  /// rejected with `invalid_payload`.
  static Future<void> handlePull({
    required HubEnvelope envelope,
    required String localNodeId,
    required Iterable<String> allowedRoots,
    required NodeFileStreamUploader uploadStream,
    required void Function(HubEnvelope envelope) sendEnvelope,
    EntryAssetRawEntryResolver? resolveEntry,
  }) async {
    final rawStreamId = (envelope.payload['streamId'] as String?)?.trim() ?? '';
    final targetNodeId =
        ((envelope.payload['nodeId'] as String?)?.trim().isNotEmpty == true)
        ? (envelope.payload['nodeId']! as String).trim()
        : localNodeId;

    if (rawStreamId.isEmpty) return;

    void reportError(
      String code,
      String message, {
      int? statusCode,
      String? etag,
    }) {
      sendEnvelope(
        HubEnvelope(
          type: HubMessageType.nodeFileStreamError,
          nodeId: targetNodeId.isNotEmpty ? targetNodeId : null,
          payload: <String, Object?>{
            if (targetNodeId.isNotEmpty) 'nodeId': targetNodeId,
            'streamId': rawStreamId,
            'code': code,
            'message': message,
            'statusCode': ?statusCode,
            'etag': ?etag,
          },
        ),
      );
    }

    late final NodeFileStreamPullRequest req;
    try {
      req = NodeFileStreamPullRequest.fromJson(envelope.payload);
    } on FormatException catch (err) {
      reportError(
        'invalid_payload',
        'Invalid node.file.stream.pull payload: ${err.message}',
        statusCode: HttpStatus.badRequest,
      );
      return;
    }

    if (targetNodeId.isEmpty) {
      reportError(
        'invalid_payload',
        'node.file.stream.pull requires nodeId.',
        statusCode: HttpStatus.badRequest,
      );
      return;
    }

    switch (req.source) {
      case EntryAssetFileStreamSource(:final source):
        await _handleEntryAssetPull(
          targetNodeId: targetNodeId,
          streamId: req.streamId,
          sessionId: source.sessionId,
          entryId: source.entryId,
          assetId: source.assetId,
          traceEntryId: source.traceEntryId,
          maxWidth: req.maxWidth,
          ifNoneMatch: req.ifNoneMatch,
          resolveEntry: resolveEntry,
          uploadStream: uploadStream,
          reportError: reportError,
        );
        return;
      case PathFileStreamSource(
        :final path,
        :final workspacePath,
      ):
        await _handlePathPull(
          targetNodeId: targetNodeId,
          streamId: req.streamId,
          rawPath: path,
          workspacePath: workspacePath,
          maxWidth: req.maxWidth,
          ifNoneMatch: req.ifNoneMatch,
          allowedRoots: allowedRoots,
          uploadStream: uploadStream,
          reportError: reportError,
        );
        return;
    }
  }

  static Future<void> _handleEntryAssetPull({
    required String targetNodeId,
    required String streamId,
    required String sessionId,
    required String entryId,
    required String assetId,
    required String? traceEntryId,
    required int? maxWidth,
    required String? ifNoneMatch,
    required EntryAssetRawEntryResolver? resolveEntry,
    required NodeFileStreamUploader uploadStream,
    required void Function(
      String code,
      String message, {
      int? statusCode,
      String? etag,
    })
    reportError,
  }) async {
    if (resolveEntry == null) {
      reportError(
        CatalogErrorCode.assetNotFound.wireName,
        'Entry asset resolver is unavailable on this host.',
        statusCode: HttpStatus.notFound,
      );
      return;
    }
    try {
      final rawEntry = await resolveEntry(
        sessionId: sessionId,
        entryId: entryId,
        traceEntryId: traceEntryId,
      );
      if (rawEntry == null) {
        reportError(
          CatalogErrorCode.entryNotFound.wireName,
          'Transcript entry not found for asset stream.',
          statusCode: HttpStatus.notFound,
        );
        return;
      }

      final asset = resolveEntryAssetFromRawEntry(rawEntry, assetId);
      if (asset.byteSize > maxStreamFileBytes) {
        reportError(
          'file_too_large',
          'Entry asset exceeds raw stream limit (${(asset.byteSize / (1024 * 1024)).toStringAsFixed(1)} MB).',
          statusCode: HttpStatus.requestEntityTooLarge,
        );
        return;
      }

      final etag =
          '"sha256:${asset.sha256}${maxWidth != null ? '-w$maxWidth' : ''}"';
      if (ifNoneMatch != null &&
          ifNoneMatch.isNotEmpty &&
          etagMatchesIfNoneMatch(ifNoneMatch, etag)) {
        reportError(
          'not_modified',
          'Not Modified',
          statusCode: HttpStatus.notModified,
          etag: etag,
        );
        return;
      }

      if (maxWidth != null &&
          _resizableStaticImageMimes.contains(asset.mimeType) &&
          asset.byteSize > 0) {
        final builder = BytesBuilder(copy: false);
        for (final chunk in decodeBase64Chunks(asset.base64Data)) {
          builder.add(chunk);
        }
        final decodedBytes = builder.takeBytes();
        final resized = await _tryDownscaleStaticImageBytes(
          originalBytes: decodedBytes,
          maxWidth: maxWidth,
        );
        if (resized != null) {
          await uploadStream(
            nodeId: targetNodeId,
            streamId: streamId,
            body: Stream<List<int>>.value(resized),
            contentType: 'image/png',
            contentLength: resized.length,
            etag: etag,
          );
          return;
        }
        await uploadStream(
          nodeId: targetNodeId,
          streamId: streamId,
          body: Stream<List<int>>.value(decodedBytes),
          contentType: asset.mimeType,
          contentLength: decodedBytes.length,
          etag: etag,
        );
        return;
      }

      await uploadStream(
        nodeId: targetNodeId,
        streamId: streamId,
        body: Stream<List<int>>.fromIterable(
          decodeBase64Chunks(asset.base64Data),
        ),
        contentType: asset.mimeType,
        contentLength: asset.byteSize,
        etag: etag,
      );
    } on CatalogProtocolException catch (err) {
      final status = switch (err.code) {
        CatalogErrorCode.sessionNotFound ||
        CatalogErrorCode.entryNotFound ||
        CatalogErrorCode.assetNotFound => HttpStatus.notFound,
        CatalogErrorCode.invalidPayload => HttpStatus.badRequest,
        _ => HttpStatus.badGateway,
      };
      reportError(err.code.wireName, err.message, statusCode: status);
    } catch (err) {
      reportError(
        'read_failed',
        err.toString(),
        statusCode: HttpStatus.badGateway,
      );
    }
  }

  static Future<void> _handlePathPull({
    required String targetNodeId,
    required String streamId,
    required String rawPath,
    required String? workspacePath,
    required int? maxWidth,
    required String? ifNoneMatch,
    required Iterable<String> allowedRoots,
    required NodeFileStreamUploader uploadStream,
    required void Function(
      String code,
      String message, {
      int? statusCode,
      String? etag,
    })
    reportError,
  }) async {
    if (isUncOrDevicePath(rawPath) ||
        isWindowsDriveRelativePath(rawPath) ||
        (workspacePath != null &&
            workspacePath.isNotEmpty &&
            (isUncOrDevicePath(workspacePath) ||
                isWindowsDriveRelativePath(workspacePath)))) {
      reportError(
        'forbidden',
        'UNC, device, and drive-relative paths are forbidden on remote file streams.',
        statusCode: HttpStatus.forbidden,
      );
      return;
    }

    try {
      final resolved = DesktopWindow.resolveLocalPath(
        rawPath,
        workspacePath: (workspacePath != null && workspacePath.isNotEmpty)
            ? workspacePath
            : null,
        probeFilesystem: false,
      );
      if (isUncOrDevicePath(resolved) ||
          isWindowsDriveRelativePath(resolved) ||
          !p.isAbsolute(resolved)) {
        reportError(
          'forbidden',
          'UNC, device, and non-absolute paths are forbidden on remote file streams.',
          statusCode: HttpStatus.forbidden,
        );
        return;
      }

      final canonicalRoots = await _canonicalizeAllowedRoots(allowedRoots);
      final matchedRoot = _findContainingRoot(resolved, canonicalRoots);
      if (matchedRoot == null) {
        reportError(
          'path_outside_workspace',
          'Requested path is outside allowed workspaces and app directories.',
          statusCode: HttpStatus.forbidden,
        );
        return;
      }

      // Inspect path segments without following links so a malicious symlink
      // pointing to a UNC share, NT device, or outside-root path cannot trigger
      // outbound SMB/NTLMv2 auth or outside-root filesystem probes.
      if (await _hasDisallowedSymlinkSegment(
        resolved,
        matchedRoot,
        canonicalRoots,
      )) {
        reportError(
          'forbidden',
          'Symlinks targeting UNC, device, or outside-root paths are forbidden on remote file streams.',
          statusCode: HttpStatus.forbidden,
        );
        return;
      }

      final candidateFile = File(resolved);
      if (!await candidateFile.exists()) {
        reportError(
          'file_not_found',
          'File not found on remote node: $resolved',
          statusCode: HttpStatus.notFound,
        );
        return;
      }

      final resolvedLinkPath = await candidateFile.resolveSymbolicLinks();
      final canonicalTarget = _stripVerbatimDrivePrefix(resolvedLinkPath);
      if (isUncOrDevicePath(canonicalTarget) ||
          _findContainingRoot(canonicalTarget, canonicalRoots) == null) {
        reportError(
          'path_outside_workspace',
          'Requested path is outside allowed workspaces and app directories.',
          statusCode: HttpStatus.forbidden,
        );
        return;
      }

      final file = File(canonicalTarget);
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) {
        reportError(
          'file_not_found',
          'Path is not a readable file on remote node: $resolved',
          statusCode: HttpStatus.notFound,
        );
        return;
      }
      if (stat.size > maxStreamFileBytes) {
        reportError(
          'file_too_large',
          'File exceeds raw stream limit (${(stat.size / (1024 * 1024)).toStringAsFixed(1)} MB).',
          statusCode: HttpStatus.requestEntityTooLarge,
        );
        return;
      }

      final etag =
          '"${stat.size}-${stat.modified.millisecondsSinceEpoch}${maxWidth != null ? '-w$maxWidth' : ''}"';

      // Short-circuit with 304 Not Modified before reading or streaming file
      // bytes when the consumer already holds this exact file version.
      if (ifNoneMatch != null &&
          ifNoneMatch.isNotEmpty &&
          etagMatchesIfNoneMatch(ifNoneMatch, etag)) {
        reportError(
          'not_modified',
          'Not Modified',
          statusCode: HttpStatus.notModified,
          etag: etag,
        );
        return;
      }

      final headerBytes = await _readHeaderBytes(file, maxBytes: 32);
      final desc = FilePreviewDescriptor.fromPath(
        canonicalTarget,
        byteSize: stat.size,
        headerBytes: headerBytes,
      );

      // Optionally downscale static raster images (PNG/JPEG/single-frame WebP,
      // never GIF or animated WebP) when maxWidth is requested so thumbnails
      // transfer cleanly over mobile links.
      if (maxWidth != null &&
          _resizableStaticImageMimes.contains(desc.mimeType) &&
          stat.size > 0) {
        final resized = await _tryDownscaleStaticImage(
          file: file,
          originalSize: stat.size,
          maxWidth: maxWidth,
        );
        if (resized != null) {
          await uploadStream(
            nodeId: targetNodeId,
            streamId: streamId,
            body: Stream<List<int>>.value(resized),
            contentType: 'image/png',
            contentLength: resized.length,
            etag: etag,
          );
          return;
        }
      }

      await uploadStream(
        nodeId: targetNodeId,
        streamId: streamId,
        body: file.openRead(),
        contentType: desc.mimeType,
        contentLength: stat.size,
        etag: etag,
      );
    } catch (err) {
      reportError(
        'read_failed',
        err.toString(),
        statusCode: HttpStatus.badGateway,
      );
    }
  }

  static Future<List<({String raw, String normalized})>>
  _canonicalizeAllowedRoots(Iterable<String> rawRoots) async {
    final result = <({String raw, String normalized})>[];
    final seen = <String>{};
    for (final raw in rawRoots) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty ||
          isUncOrDevicePath(trimmed) ||
          isWindowsDriveRelativePath(trimmed)) {
        continue;
      }
      final cleanedRaw = p.normalize(trimmed);
      final normalized = _normalizeForContainment(cleanedRaw);
      if (normalized.isNotEmpty && seen.add(normalized)) {
        result.add((raw: cleanedRaw, normalized: normalized));
      }
      try {
        final dir = Directory(cleanedRaw);
        if (await dir.exists()) {
          final resolvedDir = _stripVerbatimDrivePrefix(
            await dir.resolveSymbolicLinks(),
          );
          final canonical = _normalizeForContainment(resolvedDir);
          if (canonical.isNotEmpty && seen.add(canonical)) {
            result.add((raw: p.normalize(resolvedDir), normalized: canonical));
          }
        }
      } on FileSystemException {
        // Ignore transient or unreadable root directories.
      }
    }
    return result;
  }

  static String? _findContainingRoot(
    String candidatePath,
    List<({String raw, String normalized})> roots,
  ) {
    final target = _normalizeForContainment(candidatePath);
    if (target.isEmpty) return null;
    final sep = Platform.pathSeparator;
    for (final root in roots) {
      if (target == root.normalized) return root.raw;
      final prefix = root.normalized.endsWith(sep)
          ? root.normalized
          : '${root.normalized}$sep';
      if (target.startsWith(prefix)) return root.raw;
    }
    return null;
  }

  static Future<bool> _hasDisallowedSymlinkSegment(
    String candidatePath,
    String matchedRoot,
    List<({String raw, String normalized})> canonicalRoots,
  ) async {
    var currentPath = p.normalize(candidatePath);
    var currentRoot = p.normalize(matchedRoot);
    var remainingHops = 8;

    while (true) {
      final rel = p.relative(currentPath, from: currentRoot);
      if (rel == '.') return false;
      if (rel == '..' || rel.startsWith('..${Platform.pathSeparator}')) {
        return true;
      }

      final parts = p
          .split(rel)
          .where((seg) => seg.isNotEmpty && seg != '.')
          .toList(growable: false);
      var cursor = currentRoot;
      var followedLink = false;

      for (var i = 0; i < parts.length; i++) {
        cursor = p.join(cursor, parts[i]);
        final type = await FileSystemEntity.type(cursor, followLinks: false);
        if (type == FileSystemEntityType.notFound) {
          return false;
        }
        if (type != FileSystemEntityType.link) {
          continue;
        }
        if (remainingHops <= 0) {
          // Reject overly deep or cyclic symlink chains.
          return true;
        }
        remainingHops--;

        String rawTarget;
        try {
          rawTarget = (await Link(cursor).target()).trim();
        } on FileSystemException {
          return true;
        }
        if (rawTarget.isEmpty || _winNtUncOrDeviceTargetRe.hasMatch(rawTarget)) {
          return true;
        }
        final stripped = _stripVerbatimDrivePrefix(rawTarget);
        if (isUncOrDevicePath(stripped) ||
            isWindowsDriveRelativePath(stripped)) {
          return true;
        }
        // Reject symlink targets where `..` follows a non-`..` segment (or
        // appears inside an absolute target), because lexical p.normalize
        // collapses `dir_unc/../file` whereas the OS traverses `dir_unc` first.
        final targetParts = p.split(stripped);
        var sawNonParent = p.isAbsolute(stripped);
        for (final seg in targetParts) {
          if (seg == '..') {
            if (sawNonParent) return true;
          } else if (seg.isNotEmpty && seg != '.') {
            sawNonParent = true;
          }
        }

        final resolvedLinkTarget = p.isAbsolute(stripped)
            ? p.normalize(stripped)
            : p.normalize(p.join(p.dirname(cursor), stripped));
        if (_findContainingRoot(resolvedLinkTarget, canonicalRoots) == null) {
          return true;
        }

        final nextFullPath = (i + 1 < parts.length)
            ? p.normalize(
                p.joinAll(<String>[resolvedLinkTarget, ...parts.sublist(i + 1)]),
              )
            : resolvedLinkTarget;
        final nextRoot = _findContainingRoot(nextFullPath, canonicalRoots);
        if (nextRoot == null) {
          return true;
        }

        // Restart segment-by-segment inspection from the matched root so
        // multi-hop intermediate directory symlinks (e.g. link -> root/dir_unc/file)
        // are inspected with followLinks: false before OS traversal.
        currentPath = nextFullPath;
        currentRoot = p.normalize(nextRoot);
        followedLink = true;
        break;
      }

      if (!followedLink) {
        return false;
      }
    }
  }

  static String _stripVerbatimDrivePrefix(String path) {
    final m = _winVerbatimDrivePrefixRe.firstMatch(path);
    if (m != null) return m.group(1)!;
    return path;
  }

  static String _normalizeForContainment(String rawPath) {
    var normalized = p.normalize(rawPath.trim());
    if (normalized.isEmpty) return '';
    if (Platform.isWindows) {
      normalized = normalized.replaceAll('/', '\\').toLowerCase();
    }
    return normalized;
  }

  static Future<Uint8List> _readHeaderBytes(
    File file, {
    int maxBytes = 32,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, maxBytes)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static Future<Uint8List?> _tryDownscaleStaticImage({
    required File file,
    required int originalSize,
    required int maxWidth,
  }) async {
    try {
      final originalBytes = await file.readAsBytes();
      return await _tryDownscaleStaticImageBytes(
        originalBytes: originalBytes,
        maxWidth: maxWidth,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List?> _tryDownscaleStaticImageBytes({
    required Uint8List originalBytes,
    required int maxWidth,
  }) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(originalBytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (descriptor.width <= maxWidth) {
        return null;
      }
      codec = await descriptor.instantiateCodec(targetWidth: maxWidth);
      // Preserve multi-frame animated WebP verbatim instead of flattening to frame 1.
      if (codec.frameCount > 1) {
        return null;
      }
      final frame = await codec.getNextFrame();
      image = frame.image;
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null || byteData.lengthInBytes <= 0) {
        return null;
      }
      if (byteData.lengthInBytes >= originalBytes.length) {
        return null;
      }
      return byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
    } catch (_) {
      // Fall back to streaming the original bytes verbatim if codec decoding fails.
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  /// Checks whether an HTTP `If-None-Match` header matches [currentEtag] using
  /// weak comparison (RFC 9110 §13.1.2).
  static bool etagMatchesIfNoneMatch(String ifNoneMatch, String currentEtag) {
    final trimmed = ifNoneMatch.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed == '*') return true;
    final normalizedCurrent = _stripWeakPrefix(currentEtag.trim());
    for (final candidate in trimmed.split(',')) {
      if (_stripWeakPrefix(candidate.trim()) == normalizedCurrent) {
        return true;
      }
    }
    return false;
  }

  static String _stripWeakPrefix(String tag) {
    if (tag.startsWith('W/') || tag.startsWith('w/')) {
      return tag.substring(2).trim();
    }
    return tag;
  }
}
