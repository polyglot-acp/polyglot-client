import 'dart:convert';
import 'dart:typed_data';

/// Pure-Dart SHA-256 (FIPS 180-4) and HMAC-SHA256 (RFC 2104) utilities used by
/// ADR 0008 M3 for webhook signatures (`X-Polyglot-Signature`) and workspace
/// `hooks.json` content fingerprinting without adding extra pub dependencies.
abstract final class HookCrypto {
  static const List<int> _k = <int>[
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1,
    0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
    0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786,
    0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
    0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
    0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b,
    0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a,
    0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ];

  /// Computes raw 32-byte SHA-256 digest for [data].
  static Uint8List sha256Bytes(List<int> data) {
    final bitLen = data.length * 8;
    final rem = (data.length + 9) % 64;
    final padZeros = rem == 0 ? 0 : 64 - rem;
    final totalLen = data.length + 1 + padZeros + 8;
    final msg = Uint8List(totalLen);
    msg.setRange(0, data.length, data);
    msg[data.length] = 0x80;
    final lenView = ByteData.sublistView(msg, totalLen - 8, totalLen);
    // Write 64-bit big-endian bit length safely across JS/VM ints.
    final high = (bitLen ~/ 0x100000000) & 0xffffffff;
    final low = bitLen & 0xffffffff;
    lenView.setUint32(0, high, Endian.big);
    lenView.setUint32(4, low, Endian.big);

    var h0 = 0x6a09e667;
    var h1 = 0xbb67ae85;
    var h2 = 0x3c6ef372;
    var h3 = 0xa54ff53a;
    var h4 = 0x510e527f;
    var h5 = 0x9b05688c;
    var h6 = 0x1f83d9ab;
    var h7 = 0x5be0cd19;

    final w = Uint32List(64);
    final view = ByteData.sublistView(msg);

    for (var offset = 0; offset < totalLen; offset += 64) {
      for (var i = 0; i < 16; i++) {
        w[i] = view.getUint32(offset + i * 4, Endian.big);
      }
      for (var i = 16; i < 64; i++) {
        final w15 = w[i - 15];
        final s0 = _rotr(w15, 7) ^ _rotr(w15, 18) ^ (w15 >>> 3);
        final w2 = w[i - 2];
        final s1 = _rotr(w2, 17) ^ _rotr(w2, 19) ^ (w2 >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
      }

      var a = h0;
      var b = h1;
      var c = h2;
      var d = h3;
      var e = h4;
      var f = h5;
      var g = h6;
      var h = h7;

      for (var i = 0; i < 64; i++) {
        final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
        final ch = (e & f) ^ ((~e & 0xffffffff) & g);
        final temp1 = (h + s1 + ch + _k[i] + w[i]) & 0xffffffff;
        final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xffffffff;

        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xffffffff;
      }

      h0 = (h0 + a) & 0xffffffff;
      h1 = (h1 + b) & 0xffffffff;
      h2 = (h2 + c) & 0xffffffff;
      h3 = (h3 + d) & 0xffffffff;
      h4 = (h4 + e) & 0xffffffff;
      h5 = (h5 + f) & 0xffffffff;
      h6 = (h6 + g) & 0xffffffff;
      h7 = (h7 + h) & 0xffffffff;
    }

    final out = Uint8List(32);
    final outView = ByteData.sublistView(out);
    outView.setUint32(0, h0, Endian.big);
    outView.setUint32(4, h1, Endian.big);
    outView.setUint32(8, h2, Endian.big);
    outView.setUint32(12, h3, Endian.big);
    outView.setUint32(16, h4, Endian.big);
    outView.setUint32(20, h5, Endian.big);
    outView.setUint32(24, h6, Endian.big);
    outView.setUint32(28, h7, Endian.big);
    return out;
  }

  /// Lowercase hexadecimal SHA-256 digest for UTF-8 [input].
  static String sha256Hex(String input) =>
      _toHex(sha256Bytes(utf8.encode(input)));

  /// Computes raw 32-byte RFC 2104 HMAC-SHA256 digest for [messageBytes] using
  /// [keyBytes].
  static Uint8List hmacSha256Bytes(List<int> keyBytes, List<int> messageBytes) {
    const blockSize = 64;
    var key = keyBytes;
    if (key.length > blockSize) {
      key = sha256Bytes(key);
    }
    final keyBlock = Uint8List(blockSize);
    keyBlock.setRange(0, key.length, key);

    final oKeyPad = Uint8List(blockSize);
    final iKeyPad = Uint8List(blockSize);
    for (var i = 0; i < blockSize; i++) {
      oKeyPad[i] = keyBlock[i] ^ 0x5c;
      iKeyPad[i] = keyBlock[i] ^ 0x36;
    }

    final innerInput = Uint8List(blockSize + messageBytes.length)
      ..setRange(0, blockSize, iKeyPad)
      ..setRange(blockSize, blockSize + messageBytes.length, messageBytes);
    final innerHash = sha256Bytes(innerInput);

    final outerInput = Uint8List(blockSize + innerHash.length)
      ..setRange(0, blockSize, oKeyPad)
      ..setRange(blockSize, blockSize + innerHash.length, innerHash);
    return sha256Bytes(outerInput);
  }

  /// Computes RFC 2104 HMAC-SHA256 hex digest for [message] using [secret].
  static String hmacSha256Hex({
    required String secret,
    required String message,
  }) => _toHex(hmacSha256Bytes(utf8.encode(secret), utf8.encode(message)));

  static int _rotr(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xffffffff;

  static String _toHex(Uint8List bytes) {
    final buf = StringBuffer();
    for (final b in bytes) {
      buf.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }
}
