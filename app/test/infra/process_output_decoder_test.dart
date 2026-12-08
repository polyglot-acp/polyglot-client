import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/infra/process_output_decoder.dart';
import 'package:polyglot/infra/process_runner.dart';

void main() {
  group('ProcessOutputDecoder', () {
    // Exact GBK (CP936) bytes for:
    // "'pwsh' 不是内部或外部命令，也不是可运行的程序\r\n或批处理文件。"
    const gbkCmdErrorBytes = <int>[
      0x27, 0x70, 0x77, 0x73, 0x68, 0x27, 0x20, // "'pwsh' "
      0xB2, 0xBB, 0xCA, 0xC7, 0xC4, 0xDA, 0xB2, 0xBF, // 不是内部
      0xBB, 0xF2, 0xCD, 0xE2, 0xB2, 0xBF, 0xC3, 0xFC, 0xC1, 0xEE, // 或外部命令
      0xA3, 0xAC, 0xD2, 0xB2, 0xB2, 0xBB, 0xCA, 0xC7, // ，也不是
      0xBF, 0xC9, 0xD4, 0xCB, 0xD0, 0xD0, 0xB5, 0xC4, // 可运行的
      0xB3, 0xCC, 0xD0, 0xF2, // 程序
    ];

    test('decodes valid UTF-8 (CJK, emoji, ANSI) without invoking fallback', () {
      var fallbackCalls = 0;
      const sample = '\x1B[32m✓ 你好 Polyglot 🚀\x1B[0m\nsecond line';
      final decoded = decodeProcessOutputBytes(
        utf8.encode(sample),
        fallbackDecoder: (_) {
          fallbackCalls += 1;
          return 'WRONG';
        },
      );
      expect(decoded, sample);
      expect(fallbackCalls, 0);
    });

    test('decodes mixed UTF-8 and non-UTF-8 lines independently in one buffer', () {
      final utf8Line = utf8.encode('UTF-8 line: 简体中文 ✓\n');
      final mixed = <int>[...utf8Line, ...gbkCmdErrorBytes, 0x0A];

      var fallbackCalls = 0;
      final decoded = decodeProcessOutputBytes(
        mixed,
        fallbackDecoder: (bytes) {
          fallbackCalls += 1;
          return 'FALLBACK(${bytes.length})';
        },
      );
      expect(fallbackCalls, 1);
      expect(decoded, 'UTF-8 line: 简体中文 ✓\nFALLBACK(${gbkCmdErrorBytes.length + 1})');
    });

    test(
      'IncrementalProcessOutputDecoder handles split multi-byte UTF-8 and OEM chunks cleanly',
      () {
        final utf8Line = utf8.encode('你好世界\n');
        final fakeOemBytes = <int>[0xB2, 0xBB, 0xCA, 0xC7, 0x0A];
        final streamBytes = <int>[...utf8Line, ...fakeOemBytes];

        final decoder = IncrementalProcessOutputDecoder(
          fallbackDecoder: (bytes) {
            expect(bytes, fakeOemBytes);
            return '不是\n';
          },
        );

        // Feed 1 byte at a time so every multi-byte sequence is split mid-char.
        for (final byte in streamBytes) {
          decoder.add(<int>[byte]);
        }
        expect(decoder.finish(), '你好世界\n不是\n');
      },
    );

    test(
      'Windows kernel32 MultiByteToWideChar decodes CP936 GBK, CP932 Shift-JIS, and live cmd.exe errors cleanly',
      () async {
        // 1. Explicit CP936 (Simplified Chinese GBK)
        final gbkDecoded = decodeWindowsCodePageBytes(
          gbkCmdErrorBytes,
          codePage: 936,
        );
        expect(gbkDecoded, "'pwsh' 不是内部或外部命令，也不是可运行的程序");

        // 2. Explicit CP932 (Japanese Shift-JIS for "テスト")
        final sjisDecoded = decodeWindowsCodePageBytes(
          const <int>[0x83, 0x65, 0x83, 0x58, 0x83, 0x67],
          codePage: 932,
        );
        expect(sjisDecoded, 'テスト');

        // 3. Real cmd.exe error output through IoProcessRunner has zero U+FFFD mojibake!
        const runner = IoProcessRunner();
        final res = await runner.run(
          Platform.environment['COMSPEC'] ?? 'cmd.exe',
          const <String>['/c', '__polyglot_missing_cmd_936_test__'],
          timeout: const Duration(seconds: 5),
        );
        expect(res.exitCode, isNot(0));
        expect(res.stderr, contains('__polyglot_missing_cmd_936_test__'));
        expect(res.stderr.contains('\uFFFD'), isFalse);
      },
      skip: !Platform.isWindows,
    );
  });
}
