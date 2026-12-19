import 'package:web/web.dart' as web;

Future<bool> openExternalUrl(String url) async {
  web.window.location.assign(url);
  return true;
}
