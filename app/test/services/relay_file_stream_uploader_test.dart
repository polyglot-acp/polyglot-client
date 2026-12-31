import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/services/relay/relay_file_stream_uploader.dart';

// Minimal valid 1x1 PNG bytes.
final Uint8List _kPngBytes = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

// Valid 8x8 2-frame lossless animated WebP (140 bytes, wider than maxWidth=4
// and larger than a downscaled 4x4 PNG so flattening would trigger without the
// multi-frame guard).
final Uint8List _kAnimatedWebp8x8Bytes = Uint8List.fromList(const <int>[
  0x52, 0x49, 0x46, 0x46, 0x84, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50,
  0x56, 0x50, 0x38, 0x58, 0x0A, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00,
  0x07, 0x00, 0x00, 0x07, 0x00, 0x00, 0x41, 0x4E, 0x49, 0x4D, 0x06, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x41, 0x4E, 0x4D, 0x46,
  0x28, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x07, 0x00,
  0x00, 0x07, 0x00, 0x00, 0x64, 0x00, 0x00, 0x02, 0x56, 0x50, 0x38, 0x4C,
  0x0F, 0x00, 0x00, 0x00, 0x2F, 0x07, 0xC0, 0x01, 0x00, 0x07, 0x10, 0xFD,
  0x8F, 0xFE, 0x07, 0x22, 0xA2, 0xFF, 0x01, 0x00, 0x41, 0x4E, 0x4D, 0x46,
  0x28, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x07, 0x00,
  0x00, 0x07, 0x00, 0x00, 0x64, 0x00, 0x00, 0x00, 0x56, 0x50, 0x38, 0x4C,
  0x0F, 0x00, 0x00, 0x00, 0x2F, 0x07, 0xC0, 0x01, 0x00, 0x07, 0x10, 0xD1,
  0xFF, 0xFE, 0x07, 0x22, 0xA2, 0xFF, 0x01, 0x00,
]);

void main() {
  late Directory sandboxDir;
  late Directory workspaceDir;
  late Directory scratchDir;
  late Directory brainDir;
  late Directory outsideSshDir;
  late Directory siblingEvilDir;

  setUp(() {
    sandboxDir = Directory.systemTemp.createTempSync('relay_file_stream_sec_');
    workspaceDir = Directory(p.join(sandboxDir.path, 'workspace'))..createSync();
    scratchDir = Directory(p.join(sandboxDir.path, 'scratch_workspace'))
      ..createSync();
    brainDir = Directory(p.join(sandboxDir.path, 'brain'))..createSync();
    outsideSshDir = Directory(p.join(sandboxDir.path, '.ssh'))..createSync();
    siblingEvilDir = Directory(p.join(sandboxDir.path, 'workspace-evil'))
      ..createSync();
  });

  tearDown(() {
    if (sandboxDir.existsSync()) {
      sandboxDir.deleteSync(recursive: true);
    }
  });

  Future<
    ({
      List<HubEnvelope> errors,
      List<({Uint8List bytes, String contentType, String? etag})> uploads,
    })
  >
  runPull({
    required String path,
    String? workspacePath,
    int? maxWidth,
    Iterable<String>? allowedRoots,
  }) async {
    final errors = <HubEnvelope>[];
    final uploads = <({Uint8List bytes, String contentType, String? etag})>[];
    await RelayFileStreamUploader.handlePull(
      envelope: HubEnvelope(
        type: HubMessageType.nodeFileStreamPull,
        nodeId: 'node-desktop-1',
        payload: <String, Object?>{
          'nodeId': 'node-desktop-1',
          'streamId': 'fs_1',
          'source': <String, Object?>{
            'kind': 'path',
            'path': path,
            'workspacePath': ?workspacePath,
          },
          'maxWidth': ?maxWidth,
        },
      ),
      localNodeId: 'node-desktop-1',
      allowedRoots:
          allowedRoots ??
          <String>[workspaceDir.path, scratchDir.path, brainDir.path],
      uploadStream: ({
        required nodeId,
        required streamId,
        required body,
        required contentType,
        contentLength,
        etag,
      }) async {
        final builder = BytesBuilder(copy: false);
        await for (final chunk in body) {
          builder.add(chunk);
        }
        uploads.add((
          bytes: builder.takeBytes(),
          contentType: contentType,
          etag: etag,
        ));
      },
      sendEnvelope: errors.add,
    );
    return (errors: errors, uploads: uploads);
  }

  test('rejects UNC and Win32 device paths with 403 before touching filesystem', () async {
    const blockedPaths = <String>[
      r'\\192.0.2.1\share\leak.png',
      '//192.0.2.1/share/leak.png',
      'file://192.0.2.1/share/leak.png',
      'file:////192.0.2.1/share/leak.png',
      r'\\.\pipe\ntlm_probe',
      r'\\?\C:\Windows\win.ini',
      r'\??\C:\Windows\win.ini',
      r'/\192.0.2.1/share/leak.png',
    ];

    for (final badPath in blockedPaths) {
      final res = await runPull(path: badPath);
      expect(res.uploads, isEmpty, reason: 'must not upload $badPath');
      expect(res.errors, hasLength(1), reason: 'expected error for $badPath');
      expect(
        res.errors.single.payload['statusCode'],
        HttpStatus.forbidden,
        reason: 'expected 403 for $badPath',
      );
      expect(res.errors.single.payload['code'], 'forbidden');
    }

    // Also block UNC supplied through workspacePath.
    final wsUncRes = await runPull(
      path: 'chart.png',
      workspacePath: r'\\192.0.2.1\share',
    );
    expect(wsUncRes.uploads, isEmpty);
    expect(wsUncRes.errors.single.payload['statusCode'], HttpStatus.forbidden);

    // Block Windows drive-relative paths (`C:secret.txt`) which depend on
    // process CWD and would otherwise slip past root checks.
    for (final driveRel in const <String>[
      'C:secret.txt',
      'c:subdir/leak.png',
    ]) {
      final drRes = await runPull(path: driveRel, workspacePath: workspaceDir.path);
      expect(drRes.uploads, isEmpty, reason: 'must reject $driveRel');
      expect(
        drRes.errors.single.payload['statusCode'],
        HttpStatus.forbidden,
        reason: 'expected 403 for $driveRel',
      );
    }

    // Block symlinks inside an allowed root whose target points to a UNC path
    // before OS link traversal can trigger SMB/NTLM egress.
    final uncLinkPath = p.join(workspaceDir.path, 'unc_trap.png');
    var uncLinkCreated = false;
    if (Platform.isWindows) {
      // Use `mklink` on Windows so creating the fixture does not probe the
      // unreachable RFC 5737 UNC target over SMB during test setup.
      final mklink = Process.runSync('cmd', <String>[
        '/c',
        'mklink',
        uncLinkPath,
        r'\\192.0.2.1\share\trap.png',
      ]);
      uncLinkCreated = mklink.exitCode == 0;
    } else {
      try {
        Link(uncLinkPath).createSync(r'\\192.0.2.1\share\trap.png');
        uncLinkCreated = true;
      } on FileSystemException {
        uncLinkCreated = false;
      }
    }
    if (uncLinkCreated) {
      final sw = Stopwatch()..start();
      final uncLinkRes = await runPull(
        path: 'unc_trap.png',
        workspacePath: workspaceDir.path,
      );
      sw.stop();
      expect(uncLinkRes.uploads, isEmpty);
      expect(
        uncLinkRes.errors.single.payload['statusCode'],
        HttpStatus.forbidden,
      );
      // Must short-circuit immediately without waiting for SMB network timeout.
      expect(sw.elapsedMilliseconds, lessThan(2000));
    }

    // Two-hop symlink indirection (`hop.png -> <workspace>/dir_unc/trap.png`
    // where `dir_unc -> \\192.0.2.1\share`) must ALSO short-circuit with 403
    // before OS directory-symlink traversal touches SMB.
    final uncDirLinkPath = p.join(workspaceDir.path, 'dir_unc');
    final twoHopLinkPath = p.join(workspaceDir.path, 'hop.png');
    var twoHopCreated = false;
    if (Platform.isWindows) {
      final mkDir = Process.runSync('cmd', <String>[
        '/c',
        'mklink',
        '/D',
        uncDirLinkPath,
        r'\\192.0.2.1\share',
      ]);
      final mkHop = mkDir.exitCode == 0
          ? Process.runSync('cmd', <String>[
              '/c',
              'mklink',
              twoHopLinkPath,
              p.join(uncDirLinkPath, 'trap.png'),
            ])
          : null;
      twoHopCreated = mkHop != null && mkHop.exitCode == 0;
    } else {
      try {
        Link(uncDirLinkPath).createSync(r'\\192.0.2.1\share');
        Link(twoHopLinkPath).createSync(p.join(uncDirLinkPath, 'trap.png'));
        twoHopCreated = true;
      } on FileSystemException {
        twoHopCreated = false;
      }
    }
    if (twoHopCreated) {
      final sw2 = Stopwatch()..start();
      final twoHopRes = await runPull(
        path: 'hop.png',
        workspacePath: workspaceDir.path,
      );
      sw2.stop();
      expect(twoHopRes.uploads, isEmpty);
      expect(
        twoHopRes.errors.single.payload['statusCode'],
        HttpStatus.forbidden,
      );
      expect(sw2.elapsedMilliseconds, lessThan(2000));

      // Percent-encoded filename under a UNC directory symlink (`dir_unc/trap%201.png`)
      // must NOT trigger pre-check File.existsSync() in resolveLocalPath.
      final sw3 = Stopwatch()..start();
      final pctUncRes = await runPull(
        path: 'dir_unc/trap%201.png',
        workspacePath: workspaceDir.path,
      );
      sw3.stop();
      expect(pctUncRes.uploads, isEmpty);
      expect(
        pctUncRes.errors.single.payload['statusCode'],
        HttpStatus.forbidden,
      );
      expect(sw3.elapsedMilliseconds, lessThan(2000));

      // Symlink target with `dir_unc\..\hero.png` must NOT be collapsed by
      // lexical p.normalize before inspecting `dir_unc`.
      final heroFile = File(p.join(workspaceDir.path, 'hero.png'))
        ..writeAsBytesSync(_kPngBytes);
      expect(heroFile.existsSync(), isTrue);
      final dotDotLinkPath = p.join(workspaceDir.path, 'dotdot_hop.png');
      var dotDotCreated = false;
      if (Platform.isWindows) {
        final mkDotDot = Process.runSync('cmd', <String>[
          '/c',
          'mklink',
          dotDotLinkPath,
          r'dir_unc\..\hero.png',
        ]);
        dotDotCreated = mkDotDot.exitCode == 0;
      } else {
        try {
          Link(dotDotLinkPath).createSync('dir_unc/../hero.png');
          dotDotCreated = true;
        } on FileSystemException {
          dotDotCreated = false;
        }
      }
      if (dotDotCreated) {
        final sw4 = Stopwatch()..start();
        final dotDotRes = await runPull(
          path: 'dotdot_hop.png',
          workspacePath: workspaceDir.path,
        );
        sw4.stop();
        expect(dotDotRes.uploads, isEmpty);
        expect(
          dotDotRes.errors.single.payload['statusCode'],
          HttpStatus.forbidden,
        );
        expect(sw4.elapsedMilliseconds, lessThan(2000));
      }
    }

    // Percent-encoded NUL byte is rejected upfront with 403.
    final nulRes = await runPull(
      path: 'assets/shot%00.png',
      workspacePath: workspaceDir.path,
    );
    expect(nulRes.uploads, isEmpty);
    expect(nulRes.errors.single.payload['statusCode'], HttpStatus.forbidden);
  });

  test('rejects arbitrary outside-root files, traversal, prefix collisions, and outside non-existent oracle probes with 403', () async {
    final secretKey = File(p.join(outsideSshDir.path, 'id_rsa'))
      ..writeAsStringSync('-----BEGIN OPENSSH PRIVATE KEY-----\nSECRET\n');
    final siblingSecret = File(p.join(siblingEvilDir.path, 'token.txt'))
      ..writeAsStringSync('super-secret');

    // 1. Direct absolute path outside roots (.ssh/id_rsa).
    final directRes = await runPull(path: secretKey.path);
    expect(directRes.uploads, isEmpty);
    expect(directRes.errors.single.payload['statusCode'], HttpStatus.forbidden);
    expect(directRes.errors.single.payload['code'], 'path_outside_workspace');

    // 2. Relative `..` traversal escaping workspace into .ssh/id_rsa.
    final traversalRes = await runPull(
      path: '../.ssh/id_rsa',
      workspacePath: workspaceDir.path,
    );
    expect(traversalRes.uploads, isEmpty);
    expect(
      traversalRes.errors.single.payload['statusCode'],
      HttpStatus.forbidden,
    );

    // 3. Attacker-supplied workspacePath pointing at .ssh must NOT widen roots.
    final forgedWsRes = await runPull(
      path: 'id_rsa',
      workspacePath: outsideSshDir.path,
    );
    expect(forgedWsRes.uploads, isEmpty);
    expect(
      forgedWsRes.errors.single.payload['statusCode'],
      HttpStatus.forbidden,
    );

    // 4. Sibling directory prefix collision (`workspace-evil` vs `workspace`).
    final siblingRes = await runPull(path: siblingSecret.path);
    expect(siblingRes.uploads, isEmpty);
    expect(
      siblingRes.errors.single.payload['statusCode'],
      HttpStatus.forbidden,
    );

    // 5. Non-existent path outside roots returns 403 (no file-existence oracle),
    // while non-existent path inside roots returns 404.
    final missingOutside = await runPull(
      path: p.join(outsideSshDir.path, 'nonexistent_key'),
    );
    expect(
      missingOutside.errors.single.payload['statusCode'],
      HttpStatus.forbidden,
    );
    final missingInside = await runPull(
      path: 'missing.png',
      workspacePath: workspaceDir.path,
    );
    expect(
      missingInside.errors.single.payload['statusCode'],
      HttpStatus.notFound,
    );

    // 6. Symlink inside workspace escaping to .ssh/id_rsa -> 403 Forbidden.
    final escapeLinkPath = p.join(workspaceDir.path, 'innocent.png');
    var symlinkCreated = false;
    try {
      Link(escapeLinkPath).createSync(secretKey.path);
      symlinkCreated = true;
    } on FileSystemException {
      // Windows without Developer Mode may forbid unprivileged symlink creation.
      symlinkCreated = false;
    }
    if (symlinkCreated) {
      final linkRes = await runPull(
        path: 'innocent.png',
        workspacePath: workspaceDir.path,
      );
      expect(linkRes.uploads, isEmpty);
      expect(linkRes.errors.single.payload['statusCode'], HttpStatus.forbidden);
    }
  });

  test('streams valid images inside workspace, scratch, and brain roots cleanly', () async {
    final wsImg = File(p.join(workspaceDir.path, 'assets', 'hero.png'))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(_kPngBytes);
    final scratchImg = File(p.join(scratchDir.path, 'draft.png'))
      ..writeAsBytesSync(_kPngBytes);
    final brainImg = File(p.join(brainDir.path, 'render.png'))
      ..writeAsBytesSync(_kPngBytes);

    final wsRes = await runPull(
      path: 'assets/hero.png',
      workspacePath: workspaceDir.path,
    );
    expect(wsRes.errors, isEmpty);
    expect(wsRes.uploads.single.bytes, _kPngBytes);
    expect(wsRes.uploads.single.contentType, 'image/png');

    final wsUriRes = await runPull(path: Uri.file(wsImg.path).toString());
    expect(wsUriRes.errors, isEmpty);
    expect(wsUriRes.uploads.single.bytes, _kPngBytes);

    final scratchRes = await runPull(path: scratchImg.path);
    expect(scratchRes.errors, isEmpty);
    expect(scratchRes.uploads.single.bytes, _kPngBytes);

    final brainRes = await runPull(path: brainImg.path);
    expect(brainRes.errors, isEmpty);
    expect(brainRes.uploads.single.bytes, _kPngBytes);
  });

  test('exempts multi-frame animated WebP from static downscale when maxWidth is requested', () async {
    final animWebp = File(p.join(workspaceDir.path, 'sticker.webp'))
      ..writeAsBytesSync(_kAnimatedWebp8x8Bytes);

    final res = await runPull(
      path: animWebp.path,
      maxWidth: 4,
    );
    expect(res.errors, isEmpty);
    expect(res.uploads, hasLength(1));
    expect(res.uploads.single.contentType, 'image/webp');
    expect(res.uploads.single.bytes, _kAnimatedWebp8x8Bytes);
  });

  test('rejects legacy flat path/workspacePath pull payload with 400 invalid_payload', () async {
    final errors = <HubEnvelope>[];
    await RelayFileStreamUploader.handlePull(
      envelope: HubEnvelope(
        type: HubMessageType.nodeFileStreamPull,
        nodeId: 'node-desktop-1',
        payload: <String, Object?>{
          'nodeId': 'node-desktop-1',
          'streamId': 'fs_legacy',
          'path': 'assets/hero.png',
          'workspacePath': workspaceDir.path,
        },
      ),
      localNodeId: 'node-desktop-1',
      allowedRoots: <String>[workspaceDir.path],
      uploadStream: ({
        required nodeId,
        required streamId,
        required body,
        required contentType,
        contentLength,
        etag,
      }) async {},
      sendEnvelope: errors.add,
    );
    expect(errors, hasLength(1));
    expect(errors.single.payload['statusCode'], HttpStatus.badRequest);
    expect(errors.single.payload['code'], 'invalid_payload');
  });
}
