import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

/// Callback used to decode non-UTF-8 byte sequences (for example Windows OEM
/// code-page output such as CP936/GBK, CP932/Shift-JIS, CP950/Big5, or CP1252).
typedef ProcessOutputFallbackDecoder = String? Function(List<int> bytes);

/// Lazy Win32 `kernel32.dll` bridge converting OEM/ANSI code-page bytes into
/// UTF-16 Dart strings via `MultiByteToWideChar` with zero extra dependencies.
final class _WindowsCodePageBridge {
  _WindowsCodePageBridge._(ffi.DynamicLibrary kernel32)
    : _getProcessHeap = kernel32
          .lookupFunction<
            ffi.Pointer<ffi.Void> Function(),
            ffi.Pointer<ffi.Void> Function()
          >('GetProcessHeap'),
      _heapAlloc = kernel32
          .lookupFunction<
            ffi.Pointer<ffi.Void> Function(
              ffi.Pointer<ffi.Void>,
              ffi.Uint32,
              ffi.IntPtr,
            ),
            ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>, int, int)
          >('HeapAlloc'),
      _heapFree = kernel32
          .lookupFunction<
            ffi.Int32 Function(
              ffi.Pointer<ffi.Void>,
              ffi.Uint32,
              ffi.Pointer<ffi.Void>,
            ),
            int Function(ffi.Pointer<ffi.Void>, int, ffi.Pointer<ffi.Void>)
          >('HeapFree'),
      _getOemCp = kernel32.lookupFunction<ffi.Uint32 Function(), int Function()>(
        'GetOEMCP',
      ),
      _getAcp = kernel32.lookupFunction<ffi.Uint32 Function(), int Function()>(
        'GetACP',
      ),
      _multiByteToWideChar = kernel32
          .lookupFunction<
            ffi.Int32 Function(
              ffi.Uint32,
              ffi.Uint32,
              ffi.Pointer<ffi.Uint8>,
              ffi.Int32,
              ffi.Pointer<ffi.Uint16>,
              ffi.Int32,
            ),
            int Function(
              int,
              int,
              ffi.Pointer<ffi.Uint8>,
              int,
              ffi.Pointer<ffi.Uint16>,
              int,
            )
          >('MultiByteToWideChar');

  static const int _cpUtf8 = 65001;

  static _WindowsCodePageBridge? _instance;
  static bool _initAttempted = false;

  static _WindowsCodePageBridge? get instance {
    if (!Platform.isWindows) return null;
    if (_initAttempted) return _instance;
    _initAttempted = true;
    try {
      _instance = _WindowsCodePageBridge._(
        ffi.DynamicLibrary.open('kernel32.dll'),
      );
    } catch (_) {
      _instance = null;
    }
    return _instance;
  }

  final ffi.Pointer<ffi.Void> Function() _getProcessHeap;
  final ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>, int, int)
  _heapAlloc;
  final int Function(ffi.Pointer<ffi.Void>, int, ffi.Pointer<ffi.Void>)
  _heapFree;
  final int Function() _getOemCp;
  final int Function() _getAcp;
  final int Function(
    int,
    int,
    ffi.Pointer<ffi.Uint8>,
    int,
    ffi.Pointer<ffi.Uint16>,
    int,
  )
  _multiByteToWideChar;

  int resolveFallbackCodePage() {
    final oem = _getOemCp();
    if (oem != 0 && oem != _cpUtf8) return oem;
    final acp = _getAcp();
    if (acp != 0 && acp != _cpUtf8) return acp;
    return 0;
  }

  String? decode(List<int> bytes, {int? codePage}) {
    if (bytes.isEmpty) return '';
    final cp = codePage ?? resolveFallbackCodePage();
    if (cp <= 0 || cp == _cpUtf8) return null;

    final heap = _getProcessHeap();
    if (heap == ffi.nullptr) return null;

    final src = _heapAlloc(heap, 0, bytes.length).cast<ffi.Uint8>();
    if (src == ffi.nullptr) return null;
    ffi.Pointer<ffi.Uint16> dst = ffi.nullptr;
    try {
      src.asTypedList(bytes.length).setAll(0, bytes);
      final wideLen = _multiByteToWideChar(
        cp,
        0,
        src,
        bytes.length,
        ffi.nullptr,
        0,
      );
      if (wideLen <= 0) return null;

      dst = _heapAlloc(heap, 0, wideLen * 2).cast<ffi.Uint16>();
      if (dst == ffi.nullptr) return null;

      final written = _multiByteToWideChar(
        cp,
        0,
        src,
        bytes.length,
        dst,
        wideLen,
      );
      if (written <= 0) return null;
      return String.fromCharCodes(dst.asTypedList(written));
    } finally {
      if (dst != ffi.nullptr) {
        _heapFree(heap, 0, dst.cast<ffi.Void>());
      }
      _heapFree(heap, 0, src.cast<ffi.Void>());
    }
  }
}

/// Decodes [bytes] using a Windows code page (`GetOEMCP()` by default) via
/// Win32 `MultiByteToWideChar`. Returns `null` on non-Windows platforms or if
/// conversion fails.
String? decodeWindowsCodePageBytes(List<int> bytes, {int? codePage}) =>
    _WindowsCodePageBridge.instance?.decode(bytes, codePage: codePage);

/// Decodes a single line (or short segment) of subprocess output:
/// 1. Tries strict UTF-8 first (zero overhead on ASCII and UTF-8 tools such as
///    `git`, `flutter`, `dart`, `node`, `gh`).
/// 2. On Windows, falls back automatically to the active OEM/ANSI code page
///    (`CP936` GBK, `CP932` Shift-JIS, `CP950` Big5, `CP1252`, etc.) so native
///    tools (`cmd.exe`, `ipconfig`, `ping`, `dir`, `msbuild`) never mojibake.
String decodeProcessOutputLine(
  List<int> bytes, {
  ProcessOutputFallbackDecoder? fallbackDecoder,
}) {
  if (bytes.isEmpty) return '';
  try {
    return utf8.decode(bytes, allowMalformed: false);
  } on FormatException {
    final decoded = fallbackDecoder != null
        ? fallbackDecoder(bytes)
        : decodeWindowsCodePageBytes(bytes);
    if (decoded != null) return decoded;
    return utf8.decode(bytes, allowMalformed: true);
  }
}

/// Decodes a complete subprocess byte buffer line-by-line so mixed UTF-8 and
/// Windows OEM code-page lines within the same command both decode losslessly.
String decodeProcessOutputBytes(
  List<int> bytes, {
  ProcessOutputFallbackDecoder? fallbackDecoder,
}) {
  if (bytes.isEmpty) return '';
  final out = StringBuffer();
  var lineStart = 0;
  for (var i = 0; i < bytes.length; i++) {
    if (bytes[i] == 0x0A) {
      out.write(
        decodeProcessOutputLine(
          bytes.sublist(lineStart, i + 1),
          fallbackDecoder: fallbackDecoder,
        ),
      );
      lineStart = i + 1;
    }
  }
  if (lineStart < bytes.length) {
    out.write(
      decodeProcessOutputLine(
        lineStart == 0 ? bytes : bytes.sublist(lineStart),
        fallbackDecoder: fallbackDecoder,
      ),
    );
  }
  return out.toString();
}

/// Streaming line-aware decoder for live `stdout` / `stderr` byte streams.
///
/// Keeps the trailing incomplete line as raw bytes until `\n` or [finish] so
/// multi-byte UTF-8 or GBK/Shift-JIS characters split across pipe chunks never
/// corrupt permanently while still allowing live [snapshot] reads.
final class IncrementalProcessOutputDecoder {
  IncrementalProcessOutputDecoder({this.fallbackDecoder});

  final ProcessOutputFallbackDecoder? fallbackDecoder;
  final StringBuffer _committed = StringBuffer();
  final BytesBuilder _pendingLine = BytesBuilder(copy: false);

  void add(List<int> chunk) {
    if (chunk.isEmpty) return;
    var start = 0;
    for (var i = 0; i < chunk.length; i++) {
      if (chunk[i] == 0x0A) {
        if (_pendingLine.isEmpty) {
          _committed.write(
            decodeProcessOutputLine(
              chunk.sublist(start, i + 1),
              fallbackDecoder: fallbackDecoder,
            ),
          );
        } else {
          _pendingLine.add(chunk.sublist(start, i + 1));
          _committed.write(
            decodeProcessOutputLine(
              _pendingLine.takeBytes(),
              fallbackDecoder: fallbackDecoder,
            ),
          );
        }
        start = i + 1;
      }
    }
    if (start < chunk.length) {
      _pendingLine.add(start == 0 ? chunk : chunk.sublist(start));
    }
  }

  /// Returns all committed lines plus a non-destructive decode of the current
  /// trailing partial line for live streaming UI cards.
  String snapshot() {
    if (_pendingLine.isEmpty) return _committed.toString();
    final trailing = decodeProcessOutputLine(
      _pendingLine.toBytes(),
      fallbackDecoder: fallbackDecoder,
    );
    return '${_committed.toString()}$trailing';
  }

  /// Flushes any remaining trailing bytes and returns the complete decoded text.
  String finish() {
    if (_pendingLine.isNotEmpty) {
      _committed.write(
        decodeProcessOutputLine(
          _pendingLine.takeBytes(),
          fallbackDecoder: fallbackDecoder,
        ),
      );
    }
    return _committed.toString();
  }
}

/// Consumes a subprocess byte stream using [IncrementalProcessOutputDecoder].
Future<String> decodeProcessOutputStream(
  Stream<List<int>> stream, {
  ProcessOutputFallbackDecoder? fallbackDecoder,
}) async {
  final decoder = IncrementalProcessOutputDecoder(
    fallbackDecoder: fallbackDecoder,
  );
  await for (final chunk in stream) {
    decoder.add(chunk);
  }
  return decoder.finish();
}
