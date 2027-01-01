import 'dart:typed_data';

import 'package:polyglot_core/polyglot_core.dart' as core;
import 'package:polyglot_core/src/hub/hub_protocol_file_types.dart'
    as file_types;
import 'package:polyglot_core/src/hub/hub_protocol_types.dart'
    as protocol_types;
import 'package:test/test.dart';

void main() {
  test('hub_protocol_file_types standalone library & re-export contract', () {
    final read = file_types.HubRemoteFileReadResult.fromJson(
      const <String, Object?>{'path': 'README.md', 'text': '# Polyglot\n'},
    );
    expect(read, isA<protocol_types.HubRemoteFileReadResult>());
    expect(read, isA<core.HubRemoteFileReadResult>());
    expect(read.resolvedPath, 'README.md');
    expect(read.toJson()['text'], '# Polyglot\n');

    final bytesRes = file_types.HubRemoteFileBytesResult(
      bytes: Uint8List.fromList(const <int>[1, 2]),
      mimeType: 'application/octet-stream',
    );
    expect(bytesRes, isA<core.HubRemoteFileBytesResult>());

    final init = file_types.HubFileTransferInitResult.fromJson(
      const <String, Object?>{
        'transferId': 'xfer_01',
        'alreadyCommitted': true,
        'file': <Object?, Object?>{
          'resolvedPath': '/tmp/demo.png',
          'displayName': 'demo.png',
          'byteSize': 256,
          'isImage': true,
        },
      },
    );
    expect(init, isA<protocol_types.HubFileTransferInitResult>());
    expect(init.file, isA<core.HubFileTransferResultFile>());
    expect(init.chunkSize, 512 * 1024);

    final chunk = file_types.HubFileTransferChunkResult.fromJson(
      const <String, Object?>{'transferId': 'xfer_01', 'receivedOffset': 64},
    );
    expect(chunk, isA<core.HubFileTransferChunkResult>());

    final token = core.HubRelayCancellationToken();
    var hits = 0;
    token.addListener(() => hits++);
    token.cancel();
    token.addListener(() => hits++);
    expect(token.isCancelled, isTrue);
    expect(hits, 2);
    expect(
      const protocol_types.HubRelayCancelledException().toString(),
      'HubRelayCancelledException: Upload cancelled',
    );
    expect(protocol_types.generateHubTransferId(), startsWith('xfer_'));
  });
}
