import 'dart:io';

/// Safely opens an `http` or `https` URL in the OS default browser.
///
/// Lives strictly inside `app/lib/src/shell/` so `pages/` and `yingzao_ui`
/// retain zero `dart:io` imports. Rejects non-HTTP schemes and control chars.
Future<bool> openExternalHttpUrl(Uri uri) async {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  final url = uri.toString();
  if (url.isEmpty || url.contains('\r') || url.contains('\n')) return false;

  try {
    if (Platform.isWindows) {
      // rundll32 url.dll,FileProtocolHandler opens URLs directly without
      // invoking cmd.exe metacharacter parsing on `&`, `|`, `%`, etc.
      await Process.start(
        'rundll32',
        <String>['url.dll,FileProtocolHandler', url],
        mode: ProcessStartMode.detached,
      );
      return true;
    }
    if (Platform.isMacOS) {
      await Process.start(
        'open',
        <String>[url],
        mode: ProcessStartMode.detached,
      );
      return true;
    }
    await Process.start(
      'xdg-open',
      <String>[url],
      mode: ProcessStartMode.detached,
    );
    return true;
  } catch (_) {
    return false;
  }
}
