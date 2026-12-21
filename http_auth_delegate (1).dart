import 'dart:async';
import 'dart:convert';

import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;

import 'auth_delegate.dart';

/// Talks to the Node server in `server/`. Every action goes over HTTP.
///
/// The session token is kept in memory only; add secure storage if you want
/// users to stay logged in across app restarts.
class HttpAuthDelegate implements AuthDelegate {
  HttpAuthDelegate({
    required String baseUrl,
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  })  : _root = baseUrl.endsWith('/')
            ? baseUrl.substring(0, baseUrl.length - 1)
            : baseUrl,
        _client = client ?? http.Client();

  final String _root;
  final http.Client _client;
  final Duration timeout;
  String? _token;

  @override
  Future<AuthUser> login({required String email, required String password}) async {
    final data = await _request('POST', '/auth/login',
        body: {'email': email, 'password': password});
    return _startSession(data);
  }

  @override
  Future<AuthUser> register({
    required String email,
    required String password,
    String? name,
  }) async {
    final data = await _request('POST', '/auth/register', body: {
      'email': email,
      'password': password,
      if (name != null) 'name': name,
    });
    return _startSession(data);
  }

  @override
  Future<void> sendResetCode({required String email}) async {
    await _request('POST', '/auth/send-code', body: {'email': email});
  }

  @override
  Future<bool> verifyResetCode({
    required String email,
    required String code,
  }) async {
    final data = await _request('POST', '/auth/verify-code',
        body: {'email': email, 'code': code});
    if (data['valid'] == true) return true;
    if (data['reason'] == 'expired') {
      throw const AuthException('That code has expired. Request a new one.');
    }
    return false;
  }

  @override
  Future<AuthUser> currentUser() async {
    if (_token == null) throw const AuthException('Please log in again.');
    final data = await _request('GET', '/auth/me', authenticated: true);
    return AuthUser.fromJson(data['user'] as Map<String, dynamic>);
  }

  Future<AuthUser> social(String provider) async {
    final result = await FlutterWebAuth2.authenticate(
        url: '$_root/auth/oauth/$provider', callbackUrlScheme: 'duet');
    final q = Uri.parse(result).queryParameters;
    _token = q['token'];
    if (_token == null) {
      throw AuthException(q['error'] == 'no_email'
          ? 'That account shares no verified email.'
          : 'Social sign-in failed or is not set up.');
    }
    return currentUser();
  }

  @override
  Future<void> logout() async {
    _token = null; // tokens are stateless; the server has nothing to revoke
  }

  AuthUser _startSession(Map<String, dynamic> data) {
    _token = data['token'] as String?;
    return AuthUser.fromJson(data['user'] as Map<String, dynamic>);
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, Object?>? body,
    bool authenticated = false,
  }) async {
    final uri = Uri.parse('$_root$path');
    final headers = <String, String>{
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
      if (authenticated && _token != null) 'Authorization': 'Bearer $_token',
    };

    http.Response res;
    try {
      final call = method == 'GET'
          ? _client.get(uri, headers: headers)
          : _client.post(uri, headers: headers, body: jsonEncode(body ?? const {}));
      res = await call.timeout(timeout);
    } on TimeoutException {
      throw const AuthException('The server took too long to respond. Try again.');
    } catch (_) {
      throw const AuthException(
        "Can't reach the server. Check your connection and the API address.",
      );
    }

    var data = <String, dynamic>{};
    if (res.body.isNotEmpty) {
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map<String, dynamic>) data = decoded;
      } catch (_) {
        // Non-JSON body (proxy error page etc.); handled by the status check.
      }
    }

    if (res.statusCode >= 200 && res.statusCode < 300) return data;
    throw AuthException(
      (data['error'] as String?) ?? 'Request failed (${res.statusCode}).',
    );
  }
}
