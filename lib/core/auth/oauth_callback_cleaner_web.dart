// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use

import 'dart:html' as html;

const _authQueryKeys = <String>{
  'code',
  'state',
  'error',
  'error_code',
  'error_description',
  'access_token',
  'refresh_token',
  'provider_token',
  'provider_refresh_token',
  'expires_at',
  'expires_in',
  'token_type',
};

bool hasOAuthCallbackParameters() {
  final uri = Uri.base;
  return _authQueryKeys.any(uri.queryParameters.containsKey) ||
      uri.fragment.contains('access_token') ||
      uri.fragment.contains('refresh_token') ||
      uri.fragment.contains('error_description');
}

String cleanOAuthRedirectUrl() {
  final uri = Uri.base;
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path.isEmpty ? '/' : uri.path,
  ).toString();
}

void clearOAuthCallbackParameters() {
  final uri = Uri.base;
  if (!hasOAuthCallbackParameters()) {
    return;
  }

  final nextQuery = Map<String, String>.from(uri.queryParameters)
    ..removeWhere((key, _) => _authQueryKeys.contains(key));
  final nextUri = Uri(
    path: uri.path,
    queryParameters: nextQuery.isEmpty ? null : nextQuery,
  );

  html.window.history.replaceState(
    html.window.history.state,
    html.document.title,
    nextUri.toString(),
  );
}
