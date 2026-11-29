import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'auth_provider.dart';
import 'http_retry_wrapper.dart';
import 'observability.dart';
import '../models/api_exception.dart';
import '../models/chat_event.dart';
import '../models/chat_session.dart';
import '../models/subsession.dart';

// ---------------------------------------------------------------------------
// API service
// ---------------------------------------------------------------------------

/// HTTP + SSE client for the robotsix-chat backend.
///
/// Talks to the real chat backend endpoints:
/// - `POST /chat` — send a message, receive an SSE reply stream
/// - `GET /sessions` — list sessions for the current owner
/// - `POST /sessions` — create a session
/// - `DELETE /sessions/{id}` — delete a session
/// - `POST /sessions/{id}/close` — close a session
/// - `GET /history` — fetch transcript for a session
/// - `GET /subsessions` — list a session's background subsessions
/// - `POST /subsessions/{id}/close` — close a running subsession
///
/// Authentication is delegated to a pluggable [AuthProvider] so the
/// concrete token-exchange flow can be swapped in later.
class ApiService {
  static const _baseUrlKey = 'api_base_url';
  static const _ownerIdKey = 'owner_id';

  /// Base URL of the robotsix-chat backend (e.g. https://chat.example.com).
  final String baseUrl;

  final AuthProvider _authProvider;
  final http.Client _client;

  /// Timeout for establishing a connection / awaiting the initial SSE
  /// response frame.
  final Duration _connectionTimeout;

  /// Timeout for reading a (non-streaming) response body.
  final Duration _readTimeout;

  ApiService({
    required this.baseUrl,
    required AuthProvider authProvider,
    http.Client? client,
    Duration connectionTimeout = kConnectionTimeout,
    Duration readTimeout = kReadTimeout,
  }) : _authProvider = authProvider,
       _client = client ?? http.Client(),
       _connectionTimeout = connectionTimeout,
       _readTimeout = readTimeout;

  // ------------------------------------------------------------------
  // Persistent config helpers
  // ------------------------------------------------------------------

  /// Persist the backend base URL to local storage under the key
  /// `api_base_url` so [fromStorage] can find it.
  static Future<void> saveBaseUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_baseUrlKey, url);
  }

  /// Return the stored base URL from the `api_base_url` key, or `null`
  /// if none has been saved.
  static Future<String?> getBaseUrl() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_baseUrlKey);
  }

  /// Return the `owner_id` used to associate conversations with the
  /// current user.
  ///
  /// When the user is authenticated via SSO, the id is derived from the
  /// authenticated subject (the `sub` claim of the signed OIDC token)
  /// so that conversations are attributable to the user across devices
  /// and match the set the web backend associates with the same
  /// subject.  The derived subject is persisted under `owner_id`,
  /// migrating/replacing any previously-generated random per-install id.
  ///
  /// When no SSO identity is available (e.g. before login), a stable
  /// per-install id is generated and reused as a fallback.
  static Future<String> getOwnerId() async {
    final prefs = await SharedPreferences.getInstance();

    final subjectToken = await OidcTokenExchangeAuthProvider.getSubjectToken();
    final subject = OidcTokenExchangeAuthProvider.subjectFromToken(
      subjectToken,
    );
    if (subject != null) {
      // Migrate/replace any locally-generated random id with the
      // authenticated SSO subject.
      if (prefs.getString(_ownerIdKey) != subject) {
        await prefs.setString(_ownerIdKey, subject);
      }
      return subject;
    }

    final existing = prefs.getString(_ownerIdKey);
    if (existing != null) return existing;
    final id = _generateId(16);
    await prefs.setString(_ownerIdKey, id);
    return id;
  }

  static String _generateId(int length) {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final rng = Random();
    return List.generate(
      length,
      (_) => chars[rng.nextInt(chars.length)],
    ).join();
  }

  /// Create an [ApiService] from previously-stored credentials.
  ///
  /// Throws [StateError] when no base URL has been saved.
  static Future<ApiService> fromStorage() async {
    final baseUrl = await getBaseUrl();
    if (baseUrl == null) {
      throw StateError('No base URL configured. Open Settings to configure.');
    }
    final token = await OidcTokenExchangeAuthProvider.getSubjectToken();
    return ApiService(
      baseUrl: baseUrl,
      authProvider: OidcTokenExchangeAuthProvider(
        baseUrl: baseUrl,
        subjectToken: token,
      ),
    );
  }

  /// Clear the persisted subject token after a 401/403 — but only when
  /// this client actually holds credentials.
  ///
  /// A stale client that was initialised before login has no token to
  /// exchange, so a 401 from it must not wipe a credential that a newer
  /// auth flow saved to storage.
  Future<void> _clearSubjectTokenIfAuthenticated() async {
    final provider = _authProvider;
    if (provider is OidcTokenExchangeAuthProvider && provider.isLoggedIn) {
      await OidcTokenExchangeAuthProvider.clearSubjectToken();
    }
  }

  /// Validate an HTTP [response] against the shared status contract.
  ///
  /// On 401/403 the stale subject token is cleared (when authenticated)
  /// and an [AuthException] is thrown; any other non-200 status raises
  /// an [ApiException].  Centralised here so every endpoint applies
  /// consistent auth/error handling.
  Future<void> _checkResponse(http.Response response) async {
    if (response.statusCode == 401 || response.statusCode == 403) {
      await _clearSubjectTokenIfAuthenticated();
      throw AuthException(response.statusCode, response.body);
    }
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, response.body);
    }
  }

  /// Send an authenticated JSON request and hand the decoded response to
  /// [parse].
  ///
  /// Centralises the shape shared by every non-streaming endpoint: URI
  /// construction from [path] and [query], auth headers from
  /// [_authProvider], the [_readTimeout] read timeout, transient-failure
  /// retries via [withRetry], status validation via [_checkResponse] and
  /// JSON decoding.  An empty response body is decoded to `null`, so
  /// endpoints that discard the body stay trivially expressible with
  /// `parse: (_) {}`.  When [body] is provided it is JSON-encoded and
  /// sent with `Content-Type: application/json`.
  ///
  /// Pass `decodeBody: false` for void endpoints that never read the
  /// response body: any body (even non-empty, non-JSON text such as a
  /// plain `OK`) is then accepted untouched, matching the pre-refactor
  /// behaviour where those endpoints skipped decoding entirely.
  Future<T> _requestJson<T>({
    required String method,
    required String path,
    Map<String, String>? query,
    Object? body,
    required T Function(dynamic json) parse,
    required String label,
    bool decodeBody = true,
  }) async {
    var uri = Uri.parse('$baseUrl$path');
    if (query != null && query.isNotEmpty) {
      uri = uri.replace(queryParameters: query);
    }

    final headers = <String, String>{
      ...await _authProvider.requestHeaders(),
      if (body != null) 'Content-Type': 'application/json',
    };

    return withRetry(() async {
      final Future<http.Response> request;
      switch (method) {
        case 'GET':
          request = _client.get(uri, headers: headers);
          break;
        case 'DELETE':
          request = _client.delete(uri, headers: headers);
          break;
        case 'POST':
          request = _client.post(
            uri,
            headers: headers,
            // Guard against a null body: jsonEncode(null) would otherwise
            // send the literal body 'null'.  All current call sites pass a
            // map, but keep the branch coherent with the Content-Type guard
            // above (a null body sends no body at all).
            body: body == null ? null : jsonEncode(body),
          );
          break;
        default:
          throw ArgumentError.value(
            method,
            'method',
            'unsupported HTTP method',
          );
      }
      final response = await request.timeout(_readTimeout);
      await _checkResponse(response);
      final json = !decodeBody || response.body.isEmpty
          ? null
          : jsonDecode(response.body);
      return parse(json);
    }, label: label);
  }

  // ------------------------------------------------------------------
  // Chat — POST /chat returns an SSE stream
  // ------------------------------------------------------------------

  /// Send a chat message and stream the agent's reply via SSE.
  ///
  /// POSTs to `$baseUrl/chat` with `{message, session_id, owner_id,
  /// message_id}`.  The response body is `text/event-stream`; each
  /// SSE frame is parsed and yielded as a [ChatEvent].
  ///
  /// Omit [sessionId] on the very first message of a conversation —
  /// the backend creates one and returns it in the [DoneEvent].
  /// Pass it on every subsequent message.
  Stream<ChatEvent> sendMessage({
    required String message,
    String? sessionId,
    String? messageId,
  }) async* {
    final uri = Uri.parse('$baseUrl/chat');
    final ownerId = await getOwnerId();

    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream',
      'Cache-Control': 'no-cache',
      ...await _authProvider.requestHeaders(),
    };

    final body = <String, dynamic>{'message': message, 'owner_id': ownerId};
    if (sessionId != null) body['session_id'] = sessionId;
    if (messageId != null) body['message_id'] = messageId;

    // Retry the connection handshake on transient failures.  A fresh
    // [http.Request] is built per attempt because a request may only be
    // sent once.  5xx responses are surfaced as a transient [ApiException]
    // so the wrapper retries them; other statuses are handled below.
    final response = await withRetry(() async {
      final request = http.Request('POST', uri);
      request.headers.addAll(headers);
      request.body = jsonEncode(body);
      final resp = await _client.send(request).timeout(_connectionTimeout);
      if (resp.statusCode >= 500) {
        throw ApiException(resp.statusCode, await resp.stream.bytesToString());
      }
      return resp;
    }, label: 'sendMessage');

    // Correlate any crash report for this request with the session it
    // belongs to.
    await Observability.setCustomKey('sessionId', sessionId ?? 'none');

    if (response.statusCode == 401 || response.statusCode == 403) {
      final errorBody = await response.stream.bytesToString();
      await _clearSubjectTokenIfAuthenticated();
      final error = AuthException(response.statusCode, errorBody);
      await Observability.recordError(
        error,
        StackTrace.current,
        reason: 'chat auth failure',
      );
      throw error;
    }
    if (response.statusCode != 200) {
      final errorBody = await response.stream.bytesToString();
      final error = ApiException(response.statusCode, errorBody);
      await Observability.recordError(
        error,
        StackTrace.current,
        reason: 'chat request failed',
      );
      throw error;
    }

    yield* _parseSseStream(response.stream);
  }

  /// Parse an SSE byte-stream into [ChatEvent]s.
  Stream<ChatEvent> _parseSseStream(http.ByteStream stream) async* {
    String buffer = '';
    await for (final chunk in stream.transform(utf8.decoder)) {
      buffer += chunk;
      while (buffer.contains('\n')) {
        final newlineIdx = buffer.indexOf('\n');
        final line = buffer.substring(0, newlineIdx);
        buffer = buffer.substring(newlineIdx + 1);

        final trimmed = line.trim();
        // SSE comments (heartbeats like ": keepalive") — skip.
        if (trimmed.isEmpty || trimmed.startsWith(':')) continue;

        if (trimmed.startsWith('data: ')) {
          final data = trimmed.substring(6).trim();
          if (data.isEmpty) continue;

          try {
            final json = jsonDecode(data) as Map<String, dynamic>;
            final type = json['type'] as String?;
            switch (type) {
              case 'token':
                yield TokenEvent((json['content'] as String?) ?? '');
              case 'done':
                yield DoneEvent(
                  sessionId: (json['session_id'] as String?) ?? '',
                  timestamp: (json['timestamp'] as num?)?.toDouble() ?? 0.0,
                );
              case 'error':
                final errorEvent = ErrorEvent(
                  message: (json['message'] as String?) ?? 'Unknown error',
                  code: (json['code'] as String?) ?? 'unknown',
                  correlationId: json['correlation_id'] as String?,
                );
                await Observability.setCustomKey(
                  'correlationId',
                  errorEvent.correlationId ?? 'none',
                );
                await Observability.recordError(
                  StateError(
                    'SSE error frame [${errorEvent.code}]: '
                    '${errorEvent.message}',
                  ),
                  StackTrace.current,
                  reason: 'SSE error event',
                );
                yield errorEvent;
            }
          } on FormatException catch (error, stackTrace) {
            // Malformed JSON frame — skip emitting an event but report
            // the parse failure so silent frame corruption is visible.
            await Observability.recordError(
              error,
              stackTrace,
              reason: 'SSE frame parse error',
            );
          }
        }
      }
    }
  }

  // ------------------------------------------------------------------
  // Sessions
  // ------------------------------------------------------------------

  /// List sessions for the current owner.
  Future<List<ChatSession>> listSessions() async {
    final ownerId = await getOwnerId();
    return _requestJson<List<ChatSession>>(
      method: 'GET',
      path: '/sessions',
      query: {'owner_id': ownerId},
      // GET /sessions returns a Map ({"sessions": [...], "active_session_id": ...}),
      // not a bare List. Cast to Map and read the "sessions" key; casting the
      // response directly to List crashes the sessions page (see PR #62).
      parse: (json) {
        final decoded = json as Map<String, dynamic>;
        final list = decoded['sessions'] as List<dynamic>? ?? const <dynamic>[];
        return list
            .map((e) => ChatSession.fromJson(e as Map<String, dynamic>))
            .toList();
      },
      label: 'listSessions',
    );
  }

  /// Create a new session.
  Future<ChatSession> createSession() async {
    final ownerId = await getOwnerId();
    return _requestJson<ChatSession>(
      method: 'POST',
      path: '/sessions',
      body: {'owner_id': ownerId},
      parse: (json) => ChatSession.fromJson(json as Map<String, dynamic>),
      label: 'createSession',
    );
  }

  /// Delete a session.
  Future<void> deleteSession(String sessionId) async {
    final ownerId = await getOwnerId();
    await _requestJson<void>(
      method: 'DELETE',
      path: '/sessions/$sessionId',
      query: {'owner_id': ownerId},
      parse: (_) {},
      label: 'deleteSession',
      decodeBody: false,
    );
  }

  /// Close a session.
  Future<void> closeSession(String sessionId) async {
    final ownerId = await getOwnerId();
    await _requestJson<void>(
      method: 'POST',
      path: '/sessions/$sessionId/close',
      body: {'owner_id': ownerId},
      parse: (_) {},
      label: 'closeSession',
      decodeBody: false,
    );
  }

  /// Fetch chat history (transcript) for a session.
  ///
  /// The backend returns an object of the form `{"turns": [...]}` where each
  /// turn is a `[user, assistant]` message pair (newest last).  Those pairs
  /// are flattened into `{role, content}` maps in transcript order so the
  /// chat screen can render them directly.  A turn that already arrives as a
  /// `{role, content}` map (legacy shape) is passed through unchanged.
  Future<List<Map<String, dynamic>>> getHistory(String sessionId) async {
    return _requestJson<List<Map<String, dynamic>>>(
      method: 'GET',
      path: '/history',
      query: {'session_id': sessionId},
      parse: (json) {
        final decoded = json as Map<String, dynamic>;
        final turns = decoded['turns'] as List<dynamic>? ?? const <dynamic>[];

        final messages = <Map<String, dynamic>>[];
        for (final turn in turns) {
          if (turn is List && turn.length == 2) {
            final user = turn[0]?.toString() ?? '';
            final assistant = turn[1]?.toString() ?? '';
            messages.add({'role': 'user', 'content': user});
            messages.add({'role': 'assistant', 'content': assistant});
          } else if (turn is Map<String, dynamic>) {
            messages.add(turn);
          }
        }
        return messages;
      },
      label: 'getHistory',
    );
  }

  // ------------------------------------------------------------------
  // Subsessions
  // ------------------------------------------------------------------

  /// List the background subsessions owned by [sessionId].
  ///
  /// `GET /subsessions?session_id=...` returns
  /// `{"subsessions": [snapshot, ...]}` — every subsession (all kinds,
  /// all depths) sorted oldest-first, without transcripts.
  Future<List<Subsession>> listSubsessions(String sessionId) async {
    return _requestJson<List<Subsession>>(
      method: 'GET',
      path: '/subsessions',
      query: {'session_id': sessionId},
      parse: (json) {
        final decoded = json as Map<String, dynamic>;
        final list =
            decoded['subsessions'] as List<dynamic>? ?? const <dynamic>[];
        return list
            .map((e) => Subsession.fromJson(e as Map<String, dynamic>))
            .toList();
      },
      label: 'listSubsessions',
    );
  }

  /// Close a running subsession from the UI.
  ///
  /// `POST /subsessions/{id}/close` cancels the worker and delivers a
  /// best-effort summary to its parent conversation.  Idempotent for an
  /// already-terminal subsession.
  Future<void> closeSubsession(String subsessionId) async {
    await _requestJson<void>(
      method: 'POST',
      path: '/subsessions/$subsessionId/close',
      body: <String, dynamic>{},
      parse: (_) {},
      label: 'closeSubsession',
      decodeBody: false,
    );
  }
}
