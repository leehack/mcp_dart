import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:mcp_dart/mcp_dart.dart';
import 'package:test/test.dart';

class _SseEvent {
  final String? id;
  final String data;

  const _SseEvent({this.id, required this.data});

  Map<String, dynamic> get json => jsonDecode(data) as Map<String, dynamic>;
}

Future<_SseEvent> _readSseEvent(StreamIterator<String> lines) async {
  String? id;
  final dataLines = <String>[];

  while (await lines.moveNext().timeout(const Duration(seconds: 3))) {
    final line = lines.current;
    if (line.isEmpty) {
      if (id != null || dataLines.isNotEmpty) {
        return _SseEvent(id: id, data: dataLines.join('\n'));
      }
      continue;
    }

    if (line.startsWith(':')) {
      continue;
    }

    final colonIndex = line.indexOf(':');
    if (colonIndex < 0) {
      continue;
    }

    final field = line.substring(0, colonIndex);
    final valueStart = colonIndex +
        1 +
        (line.length > colonIndex + 1 && line[colonIndex + 1] == ' ' ? 1 : 0);
    final value = line.substring(valueStart);

    switch (field) {
      case 'id':
        id = value;
        break;
      case 'data':
        dataLines.add(value);
        break;
    }
  }

  throw StateError('SSE stream ended before an event was received');
}

Future<_SseEvent> _readSseJsonEvent(StreamIterator<String> lines) async {
  while (true) {
    final event = await _readSseEvent(lines);
    if (event.data.isNotEmpty) {
      return event;
    }
  }
}

List<Map<String, dynamic>> _decodeSseJsonMessages(String body) {
  final messages = <Map<String, dynamic>>[];
  for (final event in body.trim().split('\n\n')) {
    final data = event
        .split('\n')
        .where((line) => line.startsWith('data: '))
        .map((line) => line.substring('data: '.length))
        .join('\n');
    if (data.isNotEmpty) {
      messages.add(jsonDecode(data) as Map<String, dynamic>);
    }
  }
  return messages;
}

void main() {
  test('reads fixed and templated resources through the SDK', () async {
    const fixedUri = 'file:///docs/index.txt';
    const templateUri = 'file:///docs/team%20notes.txt';
    final server = StreamableMcpServer(
      serverFactory: (_) {
        final endpoint = McpServer(
          const Implementation(name: 'resource-test', version: '1.0.0'),
        );
        endpoint.registerResource(
          'Index',
          fixedUri,
          null,
          (uri, extra) async => const ReadResourceResult(
            contents: [
              TextResourceContents(uri: fixedUri, text: 'Index'),
            ],
          ),
        );
        endpoint.registerResourceTemplate(
          'Document',
          ResourceTemplateRegistration(
            'file:///docs/{name}.txt',
            listCallback: null,
          ),
          null,
          (uri, variables, extra) async => ReadResourceResult(
            contents: [
              TextResourceContents(
                uri: uri.toString(),
                text: variables['name'] as String,
              ),
            ],
          ),
        );
        return endpoint;
      },
      host: '127.0.0.1',
      port: 0,
    );
    await server.start();
    addTearDown(server.stop);

    final client = McpClient(
      const Implementation(name: 'resource-client', version: '1.0.0'),
    );
    addTearDown(client.close);
    await client.connect(
      StreamableHttpClientTransport(
        Uri.parse('http://127.0.0.1:${server.boundPort}/mcp'),
      ),
    );

    final fixed = await client.readResource(
      const ReadResourceRequest(uri: fixedUri),
    );
    expect((fixed.contents.single as TextResourceContents).text, 'Index');
    final templated = await client.readResource(
      const ReadResourceRequest(uri: templateUri),
    );
    expect(
      (templated.contents.single as TextResourceContents).text,
      'team notes',
    );
  });

  test('OAuthBearerChallenge builds insufficient-scope challenge', () {
    final challenge = OAuthBearerChallenge.insufficientScope(
      resourceMetadata: Uri.parse(
        'https://mcp.example.com/.well-known/oauth-protected-resource/mcp',
      ),
      scope: 'tools:read',
      errorDescription: 'Need tools:read',
    ).toHeaderValue();

    expect(challenge, startsWith('Bearer '));
    expect(
      challenge,
      contains(
        'resource_metadata="https://mcp.example.com/.well-known/oauth-protected-resource/mcp"',
      ),
    );
    expect(challenge, contains('scope="tools:read"'));
    expect(challenge, contains('error="insufficient_scope"'));
    expect(challenge, contains('error_description="Need tools:read"'));
  });

  test('OAuthBearerChallenge escapes quoted-string values', () {
    final challenge = const OAuthBearerChallenge(
      scope: r'tools:"read"\admin',
      errorDescription: r'Need "read" scope \ admin',
    ).toHeaderValue();

    expect(challenge, startsWith('Bearer '));
    expect(challenge, contains(r'scope="tools:\"read\"\\admin"'));
    expect(
      challenge,
      contains(r'error_description="Need \"read\" scope \\ admin"'),
    );
  });

  Map<String, dynamic> statelessMeta() => buildProtocolRequestMeta(
        protocolVersion: stableProtocolVersion,
        clientInfo: const Implementation(name: 'Client', version: '1.0'),
        clientCapabilities: const ClientCapabilities(),
      );

  group('StreamableMcpServer', () {
    late StreamableMcpServer server;
    late int port;
    late String baseUrl;
    // Keep the listener and clients on one address family so concurrent test
    // servers cannot share the same numeric ephemeral port on another family.
    const host = '127.0.0.1';

    Future<http.Response> postPingWithSession(String sessionId) {
      return http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(const JsonRpcRequest(id: 2, method: 'ping').toJson()),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'mcp-session-id': sessionId,
        },
      );
    }

    Future<http.Response> postInitializeWithHeaders({
      Map<String, String> headers = const {},
    }) {
      final mergedHeaders = {
        'Content-Type': 'application/json',
        'Accept': 'application/json, text/event-stream',
        ...headers,
      };
      return http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcRequest(
            id: 1,
            method: 'initialize',
            params: const InitializeRequestParams(
              protocolVersion: latestInitializationProtocolVersion,
              capabilities: ClientCapabilities(),
              clientInfo: Implementation(name: 'Client', version: '1.0'),
            ).toJson(),
          ).toJson(),
        ),
        headers: mergedHeaders,
      );
    }

    Future<http.Response> postInitialize({String? sessionId}) {
      return postInitializeWithHeaders(
        headers: {
          if (sessionId != null) 'mcp-session-id': sessionId,
        },
      );
    }

    Future<http.Response> getSseWithSession(String sessionId) async {
      final client = http.Client();
      addTearDown(client.close);
      final req = http.Request('GET', Uri.parse(baseUrl));
      req.headers['Accept'] = 'text/event-stream';
      req.headers['mcp-session-id'] = sessionId;
      final streamedRes = await client.send(req);
      return http.Response.fromStream(streamedRes);
    }

    Future<http.Response> deleteSession(String sessionId) async {
      final client = http.Client();
      addTearDown(client.close);
      final req = http.Request('DELETE', Uri.parse(baseUrl));
      req.headers['mcp-session-id'] = sessionId;
      final streamedRes = await client.send(req);
      return http.Response.fromStream(streamedRes);
    }

    setUp(() async {
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          return McpServer(
            const Implementation(name: 'TestServer', version: '1.0.0'),
          );
        },
        host: host,
        port: 0,
      );
      await server.start();
      port = server.boundPort;
      baseUrl = 'http://$host:$port/mcp';
    });

    tearDown(() async {
      await server.stop();
    });

    test('log handler exceptions do not alter protocol responses', () async {
      final attemptedLogs = <String>[];
      setMcpLogHandler((loggerName, level, message) {
        attemptedLogs.add(message);
        throw StateError('log handler failed');
      });
      addTearDown(resetMcpLogHandler);

      final client = http.Client();
      addTearDown(client.close);
      final res = await client.post(
        Uri.parse(baseUrl),
        body: '{',
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
        },
      );

      expect(res.statusCode, HttpStatus.badRequest);
      expect(res.headers['content-type'], startsWith('application/json'));
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['jsonrpc'], jsonRpcVersion);
      expect(body['id'], isNull);
      expect(body['error']['code'], ErrorCode.parseError.value);
      expect(body['error']['message'], 'Parse error');
      expect(
        attemptedLogs,
        contains(startsWith('JSON-RPC error response: HTTP 400')),
      );

      final init = await postInitialize();
      expect(init.statusCode, HttpStatus.ok);
      expect(init.headers['mcp-session-id'], isNotNull);
      expect(attemptedLogs, contains('Session initialized'));
    });

    test('JSON-RPC error log omits request id without changing wire response',
        () async {
      final logs = <String>[];
      setMcpLogHandler((loggerName, level, message) {
        if (loggerName == 'StreamableMcpServer' && level == LogLevel.warn) {
          logs.add(message);
        }
      });
      addTearDown(resetMcpLogHandler);

      final client = http.Client();
      addTearDown(client.close);
      const requestId = 'private@example.com\r\nid\u0085nel\u2028ls\u2029ps';
      final res = await client.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          const JsonRpcRequest(id: requestId, method: 'ping').toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'mcp-session-id': 'nonexistent-session',
        },
      );

      expect(res.statusCode, HttpStatus.notFound);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['id'], requestId);
      expect(body['error']['code'], ErrorCode.connectionClosed.value);
      expect(body['error']['message'], 'Session not found');
      expect(logs, hasLength(1));
      expect(logs.single.split('\n'), hasLength(1));
      expect(logs.single, isNot(contains('\r')));
      expect(logs.single, isNot(contains('\u0085')));
      expect(logs.single, isNot(contains('\u2028')));
      expect(logs.single, isNot(contains('\u2029')));
      expect(logs.single, isNot(contains('private@example.com')));
      expect(logs.single, isNot(contains(' id=')));
      expect(logs.single, contains(' message="Session not found"'));
    });

    test('default logs omit client and session identifiers', () async {
      final logs = <String>[];
      final deleteAccessLogged = Completer<void>();
      setMcpLogHandler((loggerName, level, message) {
        if (loggerName == 'StreamableMcpServer' && level == LogLevel.info) {
          logs.add(message);
          if (message == 'HTTP DELETE -> 200 OK' &&
              !deleteAccessLogged.isCompleted) {
            deleteAccessLogged.complete();
          }
        }
      });
      addTearDown(resetMcpLogHandler);

      final init = await postInitialize();
      expect(init.statusCode, HttpStatus.ok);
      final sessionId = init.headers['mcp-session-id'];
      expect(sessionId, isNotNull);
      final ping = await postPingWithSession(sessionId!);
      expect(ping.statusCode, HttpStatus.ok);
      final unmatched = await http.get(
        Uri.parse('http://$host:$port/private-user@example.com'),
      );
      expect(unmatched.statusCode, HttpStatus.notFound);
      final deleted = await deleteSession(sessionId);
      expect(deleted.statusCode, HttpStatus.ok);
      await deleteAccessLogged.future.timeout(const Duration(seconds: 5));

      final accessLogs =
          logs.where((message) => message.startsWith('HTTP ')).toList();
      expect(accessLogs, isNotEmpty);
      expect(accessLogs, contains('HTTP POST -> 200 OK'));
      expect(accessLogs, contains('HTTP GET -> 404 Not Found'));
      expect(accessLogs, contains('HTTP DELETE -> 200 OK'));
      expect(logs, contains('Session initialized'));
      expect(logs, contains('Session closed'));
      expect(logs.join('\n'), isNot(contains(sessionId)));
      expect(logs.join('\n'), isNot(contains(host)));
      expect(logs.join('\n'), isNot(contains('private-user@example.com')));
      expect(logs.join('\n'), isNot(contains('session=')));
      expect(logs.join('\n'), isNot(contains('from=')));
    });

    test('handle OPTIONS request (CORS)', () async {
      // http.read throws if status is not 200, and by default it sends GET.
      // We want to test OPTIONS method.

      final client = http.Client();
      try {
        final req = http.Request('OPTIONS', Uri.parse(baseUrl));
        final streamedRes = await client.send(req);
        final res = await http.Response.fromStream(streamedRes);

        expect(res.statusCode, HttpStatus.ok);
        expect(res.headers['access-control-allow-origin'], '*');
        expect(res.headers['access-control-allow-credentials'], isNull);
        expect(res.headers['access-control-allow-methods'], contains('POST'));
      } finally {
        client.close();
      }
    });

    test('CORS preflight allows stateless routing and parameter headers',
        () async {
      final client = http.Client();
      try {
        final req = http.Request('OPTIONS', Uri.parse(baseUrl))
          ..headers['Access-Control-Request-Method'] = 'POST'
          ..headers['Access-Control-Request-Headers'] =
              'Mcp-Method, Mcp-Name, Mcp-Param-Region';
        final streamedRes = await client.send(req);
        final res = await http.Response.fromStream(streamedRes);
        final allowedHeaders =
            res.headers['access-control-allow-headers']!.toLowerCase();

        expect(res.statusCode, HttpStatus.ok);
        expect(allowedHeaders, contains('mcp-method'));
        expect(allowedHeaders, contains('mcp-name'));
        expect(allowedHeaders, contains('mcp-param-region'));
        final vary = res.headers[HttpHeaders.varyHeader]!.toLowerCase();
        expect(vary, contains('origin'));
        expect(vary, contains('access-control-request-headers'));
      } finally {
        client.close();
      }
    });

    test('initialize session flow', () async {
      final initRequest = JsonRpcRequest(
        id: 1,
        method: 'initialize',
        params: const InitializeRequestParams(
          protocolVersion: latestInitializationProtocolVersion,
          capabilities: ClientCapabilities(),
          clientInfo: Implementation(name: 'Client', version: '1.0'),
        ).toJson(),
      );

      final client = HttpClient();
      try {
        // 1. Send initialization request
        final req = await client.postUrl(Uri.parse(baseUrl));
        req.headers.contentType = ContentType.json;
        req.headers.add('Accept', 'application/json, text/event-stream');
        req.write(jsonEncode(initRequest.toJson()));
        final res = await req.close();

        expect(res.statusCode, HttpStatus.ok);
        final sessionId = res.headers.value('mcp-session-id');
        expect(sessionId, isNotNull);
        await res.drain();
      } finally {
        client.close(force: true);
      }
    });

    test('initialize session accepts multiple Accept header values', () async {
      final initRequest = JsonRpcRequest(
        id: 1,
        method: 'initialize',
        params: const InitializeRequestParams(
          protocolVersion: latestInitializationProtocolVersion,
          capabilities: ClientCapabilities(),
          clientInfo: Implementation(name: 'Client', version: '1.0'),
        ).toJson(),
      );

      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse(baseUrl));
        req.headers.contentType = ContentType.json;
        req.headers.add(
          HttpHeaders.acceptHeader,
          'application/json, text/event-stream',
        );
        req.headers.add(HttpHeaders.acceptHeader, 'text/event-stream');
        req.write(jsonEncode(initRequest.toJson()));

        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        expect(res.headers.value('mcp-session-id'), isNotNull);
        await res.drain();
      } finally {
        client.close(force: true);
      }
    });

    test('media preflight errors preserve a pre-parsed request ID', () async {
      Future<Map<String, dynamic>> post({
        required String id,
        required String accept,
        required ContentType contentType,
        required int expectedStatus,
      }) async {
        final client = HttpClient();
        try {
          final request = await client.postUrl(Uri.parse(baseUrl));
          request.headers
            ..contentType = contentType
            ..set(HttpHeaders.acceptHeader, accept);
          request.write(
            jsonEncode(
              JsonRpcRequest(
                id: id,
                method: Method.initialize,
                params: const InitializeRequestParams(
                  protocolVersion: latestInitializationProtocolVersion,
                  capabilities: ClientCapabilities(),
                  clientInfo: Implementation(
                    name: 'Client',
                    version: '1.0',
                  ),
                ).toJson(),
              ).toJson(),
            ),
          );

          final response = await request.close();
          expect(response.statusCode, expectedStatus);
          return jsonDecode(await utf8.decodeStream(response))
              as Map<String, dynamic>;
        } finally {
          client.close(force: true);
        }
      }

      final notAcceptable = await post(
        id: 'bad-accept',
        accept: 'application/json',
        contentType: ContentType.json,
        expectedStatus: HttpStatus.notAcceptable,
      );
      expect(notAcceptable['id'], 'bad-accept');

      final unsupportedMediaType = await post(
        id: 'bad-content-type',
        accept: 'application/json, text/event-stream',
        contentType: ContentType.text,
        expectedStatus: HttpStatus.unsupportedMediaType,
      );
      expect(unsupportedMediaType['id'], 'bad-content-type');
    });

    test('media preflight errors precede malformed JSON bodies', () async {
      Future<Map<String, dynamic>> post({
        required String accept,
        required ContentType contentType,
        required int expectedStatus,
      }) async {
        final client = HttpClient();
        try {
          final request = await client.postUrl(Uri.parse(baseUrl));
          request.headers
            ..contentType = contentType
            ..set(HttpHeaders.acceptHeader, accept);
          request.write('{');

          final response = await request.close();
          expect(response.statusCode, expectedStatus);
          return jsonDecode(await utf8.decodeStream(response))
              as Map<String, dynamic>;
        } finally {
          client.close(force: true);
        }
      }

      final notAcceptable = await post(
        accept: 'application/json',
        contentType: ContentType.json,
        expectedStatus: HttpStatus.notAcceptable,
      );
      expect(notAcceptable['id'], isNull);
      expect(notAcceptable['error']['code'], ErrorCode.connectionClosed.value);
      expect(notAcceptable['error']['message'], contains('Not Acceptable'));

      final unsupportedMediaType = await post(
        accept: 'application/json, text/event-stream',
        contentType: ContentType.text,
        expectedStatus: HttpStatus.unsupportedMediaType,
      );
      expect(unsupportedMediaType['id'], isNull);
      expect(
        unsupportedMediaType['error']['code'],
        ErrorCode.connectionClosed.value,
      );
      expect(
        unsupportedMediaType['error']['message'],
        contains('Unsupported Media Type'),
      );

      final jsonSubtype = await post(
        accept: 'application/json, text/event-stream',
        contentType: ContentType('application', 'json-patch+json'),
        expectedStatus: HttpStatus.unsupportedMediaType,
      );
      expect(
        jsonSubtype['error']['message'],
        contains('Unsupported Media Type'),
      );
    });

    test('rejects POST without session ID for non-init request', () async {
      final req = const JsonRpcRequest(id: 1, method: 'ping');

      final res = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(req.toJson()),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
        },
      );

      expect(res.statusCode, HttpStatus.badRequest);
    });

    test('handles 2026 stateless request without session ID', () async {
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          final mcpServer = McpServer(
            const Implementation(name: 'StatelessServer', version: '1.0.0'),
            options: const McpServerOptions(
              protocol: McpProtocol.stable,
            ),
          );
          mcpServer.registerTool(
            'echo',
            inputSchema: const ToolInputSchema(),
            callback: (args, extra) async => const CallToolResult(content: []),
          );
          return mcpServer;
        },
        host: host,
        port: port,
      );
      await server.start();

      final response = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcListToolsRequest(id: 1, meta: statelessMeta()).toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'Origin': 'http://localhost:8080',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.toolsList,
        },
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers['mcp-session-id'], isNull);
      expect(
        response.headers['access-control-allow-origin'],
        'http://localhost:8080',
      );
      expect(response.headers['access-control-allow-credentials'], 'true');
      expect(response.headers['vary'], contains('Origin'));
      final messages = _decodeSseJsonMessages(response.body);
      expect(messages.single['result']['tools'][0]['name'], 'echo');
    });

    test('can return JSON responses for stateless requests', () async {
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          final mcpServer = McpServer(
            const Implementation(name: 'JsonStatelessServer', version: '1.0.0'),
            options: const McpServerOptions(
              protocol: McpProtocol.stable,
            ),
          );
          mcpServer.registerTool(
            'echo',
            inputSchema: const ToolInputSchema(),
            callback: (args, extra) async => const CallToolResult(content: []),
          );
          return mcpServer;
        },
        host: host,
        port: port,
        enableJsonResponse: true,
      );
      await server.start();

      final response = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcListToolsRequest(id: 3, meta: statelessMeta()).toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.toolsList,
        },
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers['content-type'], startsWith('application/json'));
      final message = jsonDecode(response.body) as Map<String, dynamic>;
      expect(message['id'], 3);
      expect(message['result']['tools'][0]['name'], 'echo');
    });

    test('can return JSON errors for stateless request handlers', () async {
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          final mcpServer = McpServer(
            const Implementation(name: 'JsonStatelessServer', version: '1.0.0'),
            options: const McpServerOptions(
              protocol: McpProtocol.stable,
            ),
          );
          mcpServer.registerTool(
            'echo',
            inputSchema: const ToolInputSchema(),
            callback: (args, extra) async => const CallToolResult(content: []),
          );
          return mcpServer;
        },
        host: host,
        port: port,
        enableJsonResponse: true,
      );
      await server.start();

      final response = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcCallToolRequest(
            id: 4,
            params: const {
              'name': 'missing_tool',
              'arguments': <String, dynamic>{},
            },
            meta: statelessMeta(),
          ).toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.toolsCall,
          'Mcp-Name': 'missing_tool',
        },
      );

      expect(response.statusCode, HttpStatus.badRequest);
      expect(response.headers['content-type'], startsWith('application/json'));
      final message = jsonDecode(response.body) as Map<String, dynamic>;
      expect(message['id'], 4);
      expect(message['error']['code'], ErrorCode.invalidParams.value);
      expect(message['error']['message'], contains('missing_tool'));
    });

    test('returns JSON tool errors for stateless input validation', () async {
      var callbackCalled = false;
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          final mcpServer = McpServer(
            const Implementation(name: 'JsonStatelessServer', version: '1.0.0'),
            options: const McpServerOptions(
              protocol: McpProtocol.stable,
            ),
          );
          mcpServer.registerStatelessTool(
            'validated_tool',
            inputSchema: const ToolInputSchema(
              properties: {'count': JsonInteger()},
              required: ['count'],
            ),
            callback: (args, extra) async {
              callbackCalled = true;
              return const CallToolResult(content: []);
            },
          );
          return mcpServer;
        },
        host: host,
        port: port,
        enableJsonResponse: true,
      );
      await server.start();

      final response = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcCallToolRequest(
            id: 'invalid-input',
            params: const {
              'name': 'validated_tool',
              'arguments': {'count': 'many'},
            },
            meta: statelessMeta(),
          ).toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.toolsCall,
          'Mcp-Name': 'validated_tool',
        },
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers['content-type'], startsWith('application/json'));
      final message = jsonDecode(response.body) as Map<String, dynamic>;
      expect(message, isNot(contains('error')));
      expect(message['id'], 'invalid-input');
      expect(message['result']['resultType'], resultTypeComplete);
      expect(message['result']['isError'], isTrue);
      expect(callbackCalled, isFalse);
    });

    test('rejects unsupported stateless version before session routing',
        () async {
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          return McpServer(
            const Implementation(name: 'VersionServer', version: '1.0.0'),
          );
        },
        host: host,
        port: port,
        enableJsonResponse: true,
      );
      await server.start();

      final meta = statelessMeta()..[McpMetaKey.protocolVersion] = 'v999.0.0';
      final response = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode({
          'jsonrpc': jsonRpcVersion,
          'id': 'discover-unsupported',
          'method': Method.serverDiscover,
          'params': {'_meta': meta},
        }),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': 'v999.0.0',
          'Mcp-Method': Method.serverDiscover,
        },
      );

      expect(response.statusCode, HttpStatus.badRequest);
      final message = jsonDecode(response.body) as Map<String, dynamic>;
      expect(
        message['error']['code'],
        ErrorCode.unsupportedProtocolVersion.value,
      );
      expect(message['id'], 'discover-unsupported');
      expect(message['error']['data']['requested'], 'v999.0.0');
    });

    test('rejects discover without required body protocol metadata', () async {
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          return McpServer(
            const Implementation(name: 'DiscoverServer', version: '1.0.0'),
          );
        },
        host: host,
        port: port,
        enableJsonResponse: true,
      );
      await server.start();

      Future<Map<String, dynamic>> postDiscover(
        Map<String, dynamic> body,
      ) async {
        final response = await http.post(
          Uri.parse(baseUrl),
          body: jsonEncode(body),
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json, text/event-stream',
            'MCP-Protocol-Version': stableProtocolVersion,
            'Mcp-Method': Method.serverDiscover,
          },
        );

        expect(response.statusCode, HttpStatus.badRequest);
        return jsonDecode(response.body) as Map<String, dynamic>;
      }

      var message = await postDiscover({
        'jsonrpc': jsonRpcVersion,
        'id': 101,
        'method': Method.serverDiscover,
        'params': <String, dynamic>{},
      });
      expect(message['id'], 101);
      expect(message['error']['code'], ErrorCode.invalidParams.value);
      expect(message['error']['message'], contains(McpMetaKey.protocolVersion));

      message = await postDiscover({
        'jsonrpc': jsonRpcVersion,
        'id': 102,
        'method': Method.serverDiscover,
        'params': {'_meta': <String, dynamic>{}},
      });
      expect(message['id'], 102);
      expect(message['error']['code'], ErrorCode.invalidParams.value);
      expect(message['error']['message'], contains(McpMetaKey.protocolVersion));
    });

    test('adds cache hints to stateless server discover responses', () async {
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          return McpServer(
            const Implementation(name: 'DiscoverServer', version: '1.0.0'),
            options: const McpServerOptions(
              protocol: McpProtocol.stable,
            ),
          );
        },
        host: host,
        port: port,
        enableJsonResponse: true,
      );
      await server.start();

      final response = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode({
          'jsonrpc': jsonRpcVersion,
          'id': 'discover-cache',
          'method': Method.serverDiscover,
          'params': {'_meta': statelessMeta()},
        }),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.serverDiscover,
        },
      );

      expect(response.statusCode, HttpStatus.ok);
      final message = jsonDecode(response.body) as Map<String, dynamic>;
      final result = message['result'] as Map<String, dynamic>;
      expect(result['resultType'], resultTypeComplete);
      expect(result['ttlMs'], 0);
      expect(result['cacheScope'], CacheScope.private);
    });

    test('disables caching for stateless MRTR retry results over HTTP',
        () async {
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          final mcpServer = McpServer(
            const Implementation(name: 'RetryServer', version: '1.0.0'),
            options: const McpServerOptions(protocol: McpProtocol.stable),
          );
          mcpServer.registerStatelessResource(
            'private-resource',
            'file:///private.txt',
            null,
            (uri, extra) async => const ReadResourceResult(
              contents: [
                TextResourceContents(
                  uri: 'file:///private.txt',
                  text: 'private',
                ),
              ],
              ttlMs: 300000,
              cacheScope: CacheScope.public,
            ),
          );
          return mcpServer;
        },
        host: host,
        port: port,
        enableJsonResponse: true,
      );
      await server.start();

      final response = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcReadResourceRequest(
            id: 'read-retry',
            readParams: const ReadResourceRequest(
              uri: 'file:///private.txt',
              inputResponses: {},
              requestState: 'opaque-state',
            ),
            meta: statelessMeta(),
          ).toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.resourcesRead,
          'Mcp-Name': 'file:///private.txt',
        },
      );

      expect(response.statusCode, HttpStatus.ok);
      final message = jsonDecode(response.body) as Map<String, dynamic>;
      final result = message['result'] as Map<String, dynamic>;
      expect(result['resultType'], resultTypeComplete);
      expect(result['ttlMs'], 0);
      expect(result['cacheScope'], CacheScope.private);
    });

    test('rejects removed stateless request methods before legacy parsing',
        () async {
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          return McpServer(
            const Implementation(name: 'RemovedMethodsServer', version: '1.0'),
          );
        },
        host: host,
        port: port,
        enableJsonResponse: true,
      );
      await server.start();

      final methods = [
        Method.initialize,
        Method.ping,
        Method.loggingSetLevel,
        Method.resourcesSubscribe,
        Method.resourcesUnsubscribe,
      ];
      for (var i = 0; i < methods.length; i++) {
        final method = methods[i];
        final id = 200 + i;
        final response = await http.post(
          Uri.parse(baseUrl),
          body: jsonEncode({
            'jsonrpc': jsonRpcVersion,
            'id': id,
            'method': method,
            'params': {
              '_meta': statelessMeta(),
              if (method == Method.loggingSetLevel) 'level': 'info',
              if (method == Method.resourcesSubscribe ||
                  method == Method.resourcesUnsubscribe)
                'uri': 'file:///tmp/example.txt',
            },
          }),
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json, text/event-stream',
            'MCP-Protocol-Version': stableProtocolVersion,
            'Mcp-Method': method,
          },
        );

        expect(response.statusCode, HttpStatus.notFound);
        final message = jsonDecode(response.body) as Map<String, dynamic>;
        expect(message['id'], id);
        expect(message['error']['code'], ErrorCode.methodNotFound.value);
        expect(message['error']['message'], contains(method));
      }
    });

    test('handles 2026 stateless request with unknown session ID', () async {
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          final mcpServer = McpServer(
            const Implementation(name: 'StatelessServer', version: '1.0.0'),
            options: const McpServerOptions(
              protocol: McpProtocol.stable,
            ),
          );
          mcpServer.registerTool(
            'echo',
            inputSchema: const ToolInputSchema(),
            callback: (args, extra) async => const CallToolResult(content: []),
          );
          return mcpServer;
        },
        host: host,
        port: port,
      );
      await server.start();

      final response = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcListToolsRequest(id: 2, meta: statelessMeta()).toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.toolsList,
          'mcp-session-id': 'unknown-legacy-session',
        },
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers['mcp-session-id'], isNull);
      final messages = _decodeSseJsonMessages(response.body);
      expect(messages.single['id'], 2);
      expect(messages.single['result']['tools'][0]['name'], 'echo');
    });

    test('handles stateless task lookup across independent requests', () async {
      const taskId = 'task-http-1';
      final tasks = <String, TaskExtensionTask>{};
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          final mcpServer = McpServer(
            const Implementation(name: 'StatelessServer', version: '1.0.0'),
            options: const McpServerOptions(
              protocol: McpProtocol.stable,
              capabilities: ServerCapabilities(
                tools: ServerCapabilitiesTools(),
                extensions: {mcpTasksExtensionId: <String, dynamic>{}},
              ),
            ),
          );
          mcpServer.server.setRequestHandler<JsonRpcCallToolRequest>(
            Method.toolsCall,
            (request, extra) async {
              final task = TaskExtensionTask(
                taskId: taskId,
                status: TaskStatus.working,
                createdAt: DateTime.utc(2026, 7, 28).toIso8601String(),
                lastUpdatedAt: DateTime.utc(2026, 7, 28).toIso8601String(),
                ttlMs: 60000,
              );
              tasks[task.taskId] = task;
              return CreateTaskExtensionResult(task: task);
            },
            (id, params, meta) => JsonRpcCallToolRequest.fromJson({
              'jsonrpc': jsonRpcVersion,
              'id': id,
              'method': Method.toolsCall,
              'params': params,
              if (meta != null) '_meta': meta,
            }),
          );
          mcpServer.server.setRequestHandler<JsonRpcGetTaskRequest>(
            Method.tasksGet,
            (request, extra) async {
              final task = tasks[request.getParams.taskId];
              if (task == null) {
                throw McpError(
                  ErrorCode.invalidParams.value,
                  'Task not found',
                );
              }
              return GetTaskExtensionResult(task: task);
            },
            (id, params, meta) => JsonRpcGetTaskRequest.fromJson({
              'jsonrpc': jsonRpcVersion,
              'id': id,
              'method': Method.tasksGet,
              'params': params,
              if (meta != null) '_meta': meta,
            }),
          );
          return mcpServer;
        },
        host: host,
        port: port,
      );
      await server.start();

      final meta = buildProtocolRequestMeta(
        protocolVersion: stableProtocolVersion,
        clientInfo: const Implementation(name: 'Client', version: '1.0'),
        clientCapabilities: const ClientCapabilities(
          extensions: {mcpTasksExtensionId: <String, dynamic>{}},
        ),
      );
      final createResponse = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcCallToolRequest(
            id: 'call-task',
            params: const CallToolRequest(name: 'long').toJson(),
            meta: meta,
          ).toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.toolsCall,
          'Mcp-Name': 'long',
        },
      );

      expect(createResponse.statusCode, HttpStatus.ok);
      expect(createResponse.headers['mcp-session-id'], isNull);
      final createMessages = _decodeSseJsonMessages(createResponse.body);
      expect(createMessages.single['result']['resultType'], resultTypeTask);
      expect(createMessages.single['result']['taskId'], taskId);

      final lookupResponse = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcGetTaskRequest(
            id: 'get-task',
            getParams: const GetTaskRequest(taskId: taskId),
            meta: meta,
          ).toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.tasksGet,
          'Mcp-Name': taskId,
          'mcp-session-id': 'unknown-legacy-session',
        },
      );

      expect(lookupResponse.statusCode, HttpStatus.ok);
      expect(lookupResponse.headers['mcp-session-id'], isNull);
      final lookupMessages = _decodeSseJsonMessages(lookupResponse.body);
      expect(lookupMessages.single['id'], 'get-task');
      expect(lookupMessages.single['result']['resultType'], resultTypeComplete);
      expect(lookupMessages.single['result']['taskId'], taskId);
      expect(
        lookupMessages.single['result']['status'],
        TaskStatus.working.name,
      );
      expect(lookupMessages.single['result']['ttlMs'], 60000);
    });

    test('preserves task output contracts across stateless POSTs', () async {
      const taskId = 'validated-task-http-1';
      var taskCompleted = false;
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          final mcpServer = McpServer(
            const Implementation(name: 'StatelessServer', version: '1.0.0'),
            options: const McpServerOptions(
              protocol: McpProtocol.stable,
              capabilities: ServerCapabilities(
                tools: ServerCapabilitiesTools(),
                extensions: {mcpTasksExtensionId: <String, dynamic>{}},
              ),
            ),
          );
          mcpServer.registerStatelessTool(
            'validated_task',
            outputJsonSchema: JsonSchema.array(items: JsonSchema.string()),
            callback: (args, extra) async => const CreateTaskExtensionResult(
              task: TaskExtensionTask(
                taskId: taskId,
                status: TaskStatus.working,
                createdAt: '2026-07-28T00:00:00Z',
                lastUpdatedAt: '2026-07-28T00:00:00Z',
                ttlMs: null,
              ),
            ),
          );
          mcpServer.server.setRequestHandler<JsonRpcGetTaskRequest>(
            Method.tasksGet,
            (request, extra) async => taskCompleted
                ? GetTaskExtensionResult(
                    task: TaskExtensionTask(
                      taskId: request.getParams.taskId,
                      status: TaskStatus.completed,
                      createdAt: '2026-07-28T00:00:00Z',
                      lastUpdatedAt: '2026-07-28T00:01:00Z',
                      ttlMs: null,
                      result: CallToolResult.fromStructuredArray([1]).toJson(),
                    ),
                  )
                : GetTaskExtensionResult(
                    task: TaskExtensionTask(
                      taskId: request.getParams.taskId,
                      status: TaskStatus.working,
                      createdAt: '2026-07-28T00:00:00Z',
                      lastUpdatedAt: '2026-07-28T00:00:00Z',
                      ttlMs: null,
                    ),
                  ),
            (id, params, meta) => JsonRpcGetTaskRequest.fromJson({
              'jsonrpc': jsonRpcVersion,
              'id': id,
              'method': Method.tasksGet,
              'params': params,
              if (meta != null) '_meta': meta,
            }),
          );
          return mcpServer;
        },
        host: host,
        port: port,
        enableJsonResponse: true,
      );
      await server.start();

      final meta = buildProtocolRequestMeta(
        protocolVersion: stableProtocolVersion,
        clientInfo: const Implementation(name: 'Client', version: '1.0'),
        clientCapabilities: const ClientCapabilities(
          extensions: {mcpTasksExtensionId: <String, dynamic>{}},
        ),
      );
      final createResponse = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcCallToolRequest(
            id: 'create-validated-task',
            params: const CallToolRequest(name: 'validated_task').toJson(),
            meta: meta,
          ).toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.toolsCall,
          'Mcp-Name': 'validated_task',
        },
      );
      expect(createResponse.statusCode, HttpStatus.ok);
      expect(
        (jsonDecode(createResponse.body) as Map<String, dynamic>)['result']
            ['taskId'],
        taskId,
      );
      taskCompleted = true;

      final lookupResponse = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcGetTaskRequest(
            id: 'get-validated-task',
            getParams: const GetTaskRequest(taskId: taskId),
            meta: meta,
          ).toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.tasksGet,
          'Mcp-Name': taskId,
        },
      );

      expect(lookupResponse.statusCode, HttpStatus.badRequest);
      final message = jsonDecode(lookupResponse.body) as Map<String, dynamic>;
      expect(message['id'], 'get-validated-task');
      expect(message['error']['code'], ErrorCode.internalError.value);
      expect(
        message['error']['message'],
        contains("Tool 'validated_task' returned structured content"),
      );
    });

    test('detects stateless requests from nested metadata before top-level',
        () async {
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          final mcpServer = McpServer(
            const Implementation(name: 'StatelessServer', version: '1.0.0'),
            options: const McpServerOptions(
              protocol: McpProtocol.stable,
            ),
          );
          mcpServer.registerTool(
            'echo',
            inputSchema: const ToolInputSchema(),
            callback: (args, extra) async => const CallToolResult(content: []),
          );
          return mcpServer;
        },
        host: host,
        port: port,
      );
      await server.start();

      final request = JsonRpcListToolsRequest(
        id: 11,
        meta: statelessMeta(),
      ).toJson()
        ..['_meta'] = const {
          McpMetaKey.protocolVersion: defaultProtocolVersion,
        };

      final response = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(request),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.toolsList,
        },
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(response.headers['mcp-session-id'], isNull);
      final messages = _decodeSseJsonMessages(response.body);
      expect(messages.single['result']['tools'][0]['name'], 'echo');
    });

    test('detects 2026 stateless requests from body metadata', () async {
      final response = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcListToolsRequest(id: 10, meta: statelessMeta()).toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'Mcp-Method': Method.toolsList,
        },
      );

      expect(response.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      expect(body['error']['code'], ErrorCode.headerMismatch.value);
      expect(
        body['error']['message'],
        contains('MCP-Protocol-Version header is required'),
      );
    });

    test('uses top-level metadata only as missing-header fallback', () async {
      final request = const JsonRpcListToolsRequest(id: 12).toJson()
        ..['_meta'] = const {
          McpMetaKey.protocolVersion: stableProtocolVersion,
        };
      final response = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(request),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'Mcp-Method': Method.toolsList,
        },
      );

      expect(response.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      expect(body['error']['code'], ErrorCode.headerMismatch.value);
      expect(
        body['error']['message'],
        contains('MCP-Protocol-Version header is required'),
      );

      final placementResponse = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(request),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': stableProtocolVersion,
          'Mcp-Method': Method.toolsList,
        },
      );

      expect(placementResponse.statusCode, HttpStatus.badRequest);
      final placementBody =
          jsonDecode(placementResponse.body) as Map<String, dynamic>;
      expect(
        placementBody['error']['code'],
        ErrorCode.invalidParams.value,
      );
      expect(
        placementBody['error']['message'],
        contains(McpMetaKey.protocolVersion),
      );
    });

    test('routes 2026 stateless non-POST methods without a session ID',
        () async {
      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final getRequest = await client.getUrl(Uri.parse(baseUrl));
      getRequest.headers.set(
        'MCP-Protocol-Version',
        stableProtocolVersion,
      );
      final getResponse = await getRequest.close();
      expect(getResponse.statusCode, HttpStatus.methodNotAllowed);
      expect(getResponse.headers.value(HttpHeaders.allowHeader), 'POST');
      await getResponse.drain<void>();

      final deleteRequest = await client.deleteUrl(Uri.parse(baseUrl));
      deleteRequest.headers.set(
        'MCP-Protocol-Version',
        stableProtocolVersion,
      );
      final deleteResponse = await deleteRequest.close();
      expect(deleteResponse.statusCode, HttpStatus.methodNotAllowed);
      expect(deleteResponse.headers.value(HttpHeaders.allowHeader), 'POST');
      await deleteResponse.drain<void>();

      final patchRequest = await client.openUrl('PATCH', Uri.parse(baseUrl));
      patchRequest.headers.set(
        'MCP-Protocol-Version',
        stableProtocolVersion,
      );
      final patchResponse = await patchRequest.close();
      expect(patchResponse.statusCode, HttpStatus.methodNotAllowed);
      expect(patchResponse.headers.value(HttpHeaders.allowHeader), 'POST');
      await patchResponse.drain<void>();
    });

    test('rejects unsupported MCP-Protocol-Version header by default',
        () async {
      final initRequest = JsonRpcRequest(
        id: 1,
        method: 'initialize',
        params: const InitializeRequestParams(
          protocolVersion: latestInitializationProtocolVersion,
          capabilities: ClientCapabilities(),
          clientInfo: Implementation(name: 'Client', version: '1.0'),
        ).toJson(),
      );

      final res = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(initRequest.toJson()),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': '1900-01-01',
        },
      );

      expect(res.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['error']['code'], ErrorCode.unsupportedProtocolVersion.value);
    });

    test('rejects unsupported protocol before parsing a malformed body',
        () async {
      final res = await http.post(
        Uri.parse(baseUrl),
        body: '{',
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'MCP-Protocol-Version': '1900-01-01',
        },
      );

      expect(res.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['id'], isNull);
      expect(body['error']['code'], ErrorCode.unsupportedProtocolVersion.value);
      expect(body['error']['data']['requested'], '1900-01-01');
      expect(
        body['error']['data']['supported'],
        contains(stableProtocolVersion),
      );
    });

    test('advertises only versions enabled by the configured profile',
        () async {
      Future<Map<String, dynamic>> postWithProfile(
        McpProtocol protocol,
        String headerVersion,
        JsonRpcRequest request,
      ) async {
        await server.stop();
        server = StreamableMcpServer(
          serverFactory: (sessionId) => McpServer(
            const Implementation(name: 'ProfileServer', version: '1.0.0'),
            options: McpServerOptions(protocol: protocol),
          ),
          host: host,
          port: port,
          protocol: protocol,
          enableJsonResponse: true,
        );
        await server.start();

        final response = await http.post(
          Uri.parse(baseUrl),
          body: jsonEncode(request.toJson()),
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json, text/event-stream',
            'MCP-Protocol-Version': headerVersion,
          },
        );
        expect(response.statusCode, HttpStatus.badRequest);
        return jsonDecode(response.body) as Map<String, dynamic>;
      }

      final require2026 = await postWithProfile(
        McpProtocol.require2026,
        latestInitializationProtocolVersion,
        JsonRpcRequest(
          id: 'require-2026',
          method: Method.initialize,
          params: const InitializeRequestParams(
            protocolVersion: latestInitializationProtocolVersion,
            capabilities: ClientCapabilities(),
            clientInfo: Implementation(name: 'Client', version: '1.0'),
          ).toJson(),
        ),
      );
      expect(require2026['id'], 'require-2026');
      expect(
        require2026['error']['data']['supported'],
        statelessProtocolVersions,
      );

      final legacy = await postWithProfile(
        McpProtocol.legacy,
        stableProtocolVersion,
        JsonRpcServerDiscoverRequest(
          id: 'legacy-only',
          meta: statelessMeta(),
        ),
      );
      expect(legacy['id'], 'legacy-only');
      expect(legacy['error']['data']['supported'], legacyProtocolVersions);
    });

    test(
      'allows unsupported MCP-Protocol-Version when strict validation is disabled',
      () async {
        await server.stop();

        server = StreamableMcpServer(
          serverFactory: (sid) => McpServer(
            const Implementation(
              name: 'CompatServer',
              version: '1.0',
            ),
          ),
          host: host,
          port: port,
          strictProtocolVersionHeaderValidation: false,
        );
        await server.start();

        final initRequest = JsonRpcRequest(
          id: 1,
          method: 'initialize',
          params: const InitializeRequestParams(
            protocolVersion: latestInitializationProtocolVersion,
            capabilities: ClientCapabilities(),
            clientInfo: Implementation(name: 'Client', version: '1.0'),
          ).toJson(),
        );

        final res = await http.post(
          Uri.parse(baseUrl),
          body: jsonEncode(initRequest.toJson()),
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json, text/event-stream',
            'MCP-Protocol-Version': '1900-01-01',
          },
        );

        expect(res.statusCode, HttpStatus.ok);
        expect(res.headers['mcp-session-id'], isNotNull);
      },
    );

    test('rejects batch JSON-RPC payloads with 400', () async {
      final initRequest = JsonRpcRequest(
        id: 1,
        method: 'initialize',
        params: const InitializeRequestParams(
          protocolVersion: latestInitializationProtocolVersion,
          capabilities: ClientCapabilities(),
          clientInfo: Implementation(name: 'Client', version: '1.0'),
        ).toJson(),
      );

      final initRes = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(initRequest.toJson()),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
        },
      );
      expect(initRes.statusCode, HttpStatus.ok);

      final sessionId = initRes.headers['mcp-session-id'];
      expect(sessionId, isNotNull);

      final batchRes = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode([
          const JsonRpcRequest(id: 2, method: 'ping').toJson(),
          const JsonRpcNotification(method: 'notifications/initialized')
              .toJson(),
        ]),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'mcp-session-id': sessionId!,
        },
      );

      expect(batchRes.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(batchRes.body) as Map<String, dynamic>;
      expect(body['error']['code'], ErrorCode.invalidRequest.value);
    });

    test('accepts batch JSON-RPC payloads when rejection is disabled',
        () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) => McpServer(
          const Implementation(
            name: 'CompatServer',
            version: '1.0',
          ),
        ),
        host: host,
        port: port,
        rejectBatchJsonRpcPayloads: false,
      );
      await server.start();

      final initRequest = JsonRpcRequest(
        id: 1,
        method: 'initialize',
        params: const InitializeRequestParams(
          protocolVersion: latestInitializationProtocolVersion,
          capabilities: ClientCapabilities(),
          clientInfo: Implementation(name: 'Client', version: '1.0'),
        ).toJson(),
      );

      final initRes = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(initRequest.toJson()),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
        },
      );
      expect(initRes.statusCode, HttpStatus.ok);

      final sessionId = initRes.headers['mcp-session-id'];
      expect(sessionId, isNotNull);

      final batchRes = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode([
          const JsonRpcNotification(method: 'test/notify-1').toJson(),
          const JsonRpcNotification(method: 'test/notify-2').toJson(),
        ]),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'mcp-session-id': sessionId!,
        },
      );

      expect(batchRes.statusCode, HttpStatus.accepted);
    });

    test('rejects empty batch payloads even when batch rejection is disabled',
        () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) => McpServer(
          const Implementation(
            name: 'CompatServer',
            version: '1.0',
          ),
        ),
        host: host,
        port: port,
        rejectBatchJsonRpcPayloads: false,
      );
      await server.start();

      final initRequest = JsonRpcRequest(
        id: 1,
        method: 'initialize',
        params: const InitializeRequestParams(
          protocolVersion: latestInitializationProtocolVersion,
          capabilities: ClientCapabilities(),
          clientInfo: Implementation(name: 'Client', version: '1.0'),
        ).toJson(),
      );

      final initRes = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(initRequest.toJson()),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
        },
      );
      expect(initRes.statusCode, HttpStatus.ok);

      final sessionId = initRes.headers['mcp-session-id'];
      expect(sessionId, isNotNull);

      final batchRes = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode([]),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'mcp-session-id': sessionId!,
        },
      );

      expect(batchRes.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(batchRes.body) as Map<String, dynamic>;
      expect(body['error']['code'], ErrorCode.invalidRequest.value);
    });

    test('rejects GET without session ID', () async {
      final res = await http.get(Uri.parse(baseUrl));
      expect(res.statusCode, HttpStatus.badRequest);
    });

    test('returns 404 for unknown session IDs', () async {
      final postRes = await postPingWithSession('unknown-session-id');
      expect(postRes.statusCode, HttpStatus.notFound);
      expect(postRes.body, contains('Session not found'));
      expect(
        (jsonDecode(postRes.body) as Map<String, dynamic>)['id'],
        2,
      );

      final malformedPostRes = await http.post(
        Uri.parse(baseUrl),
        body: 'not json',
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'mcp-session-id': 'unknown-session-id',
        },
      );
      expect(malformedPostRes.statusCode, HttpStatus.notFound);
      expect(malformedPostRes.body, contains('Session not found'));

      final initRes = await postInitialize(sessionId: 'unknown-session-id');
      expect(initRes.statusCode, HttpStatus.notFound);
      expect(initRes.body, contains('Session not found'));

      final getRes = await getSseWithSession('unknown-session-id');
      expect(getRes.statusCode, HttpStatus.notFound);
      expect(getRes.body, contains('Session not found'));

      final deleteRes = await deleteSession('unknown-session-id');
      expect(deleteRes.statusCode, HttpStatus.notFound);
      expect(deleteRes.body, contains('Session not found'));
    });

    test('session routing errors preserve readable JSON-RPC request IDs',
        () async {
      final response = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          const JsonRpcRequest(id: 'missing-session', method: 'ping').toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
        },
      );

      expect(response.statusCode, HttpStatus.badRequest);
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      expect(body['id'], 'missing-session');
      expect(body['error']['code'], ErrorCode.connectionClosed.value);
    });

    test('invalid UTF-8 request bodies return a JSON-RPC parse error',
        () async {
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.postUrl(Uri.parse(baseUrl));
      request.headers
        ..contentType = ContentType.json
        ..set(
          HttpHeaders.acceptHeader,
          'application/json, text/event-stream',
        );
      request.add(const [0xFF]);

      final response = await request.close();
      expect(response.statusCode, HttpStatus.badRequest);
      expect(response.headers.contentType?.mimeType, 'application/json');
      final body =
          jsonDecode(await utf8.decodeStream(response)) as Map<String, dynamic>;
      expect(body['id'], isNull);
      expect(body['error']['code'], ErrorCode.parseError.value);
    });

    test('returns 404 for requests after session termination', () async {
      final initRes = await postInitialize();
      expect(initRes.statusCode, HttpStatus.ok);
      final sessionId = initRes.headers['mcp-session-id'];
      expect(sessionId, isNotNull);

      final deleteRes = await deleteSession(sessionId!);
      expect(deleteRes.statusCode, HttpStatus.ok);

      final postRes = await postPingWithSession(sessionId);
      expect(postRes.statusCode, HttpStatus.notFound);
      expect(postRes.body, contains('Session not found'));

      final initAfterDelete = await postInitialize(sessionId: sessionId);
      expect(initAfterDelete.statusCode, HttpStatus.notFound);
      expect(initAfterDelete.body, contains('Session not found'));

      final getRes = await getSseWithSession(sessionId);
      expect(getRes.statusCode, HttpStatus.notFound);
      expect(getRes.body, contains('Session not found'));

      final deleteAfterDelete = await deleteSession(sessionId);
      expect(deleteAfterDelete.statusCode, HttpStatus.notFound);
      expect(deleteAfterDelete.body, contains('Session not found'));
    });

    test('session termination releases the session exactly once', () async {
      await server.stop();

      var closeCount = 0;
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          final mcpServer = McpServer(
            const Implementation(name: 'CloseServer', version: '1.0'),
          );
          mcpServer.server.onclose = () => closeCount++;
          return mcpServer;
        },
        host: host,
        port: port,
      );
      await server.start();

      final initRes = await postInitialize();
      expect(initRes.statusCode, HttpStatus.ok);
      final sessionId = initRes.headers['mcp-session-id'];
      expect(sessionId, isNotNull);

      final deleteRes = await deleteSession(sessionId!);
      expect(deleteRes.statusCode, HttpStatus.ok);
      expect(closeCount, 1);

      await server.stop();
      expect(closeCount, 1);
    });

    test('E2E GET Last-Event-ID replay is stream-scoped over HTTP', () async {
      await server.stop();

      final servers = <String, McpServer>{};
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          final mcpServer = McpServer(
            const Implementation(name: 'ReplayE2EServer', version: '1.0'),
          );
          servers[sessionId] = mcpServer;
          return mcpServer;
        },
        host: host,
        port: port,
        eventStore: InMemoryEventStore(),
      );
      await server.start();

      Future<HttpClientResponse> openGetSse(
        String sessionId, {
        String? lastEventId,
      }) async {
        final client = HttpClient();
        addTearDown(() => client.close(force: true));
        final req = await client.getUrl(Uri.parse(baseUrl));
        req.headers
          ..set(HttpHeaders.acceptHeader, 'text/event-stream')
          ..set('mcp-session-id', sessionId);
        if (lastEventId != null) {
          req.headers.set('Last-Event-ID', lastEventId);
        }
        return req.close();
      }

      Future<void> sendServerNotification(
        McpServer mcpServer,
        Map<String, Object> params,
      ) async {
        await mcpServer.server.notification(
          JsonRpcNotification(
            method: 'notifications/custom',
            params: params,
          ),
        );
      }

      final initRes = await postInitialize();
      expect(initRes.statusCode, HttpStatus.ok);
      final sessionId = initRes.headers['mcp-session-id'];
      expect(sessionId, isNotNull);

      final initializedRes = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          const JsonRpcNotification(
            method: 'notifications/initialized',
          ).toJson(),
        ),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'mcp-session-id': sessionId!,
        },
      );
      expect(initializedRes.statusCode, HttpStatus.accepted);

      final mcpServer = servers[sessionId];
      expect(mcpServer, isNotNull);

      final stream = await openGetSse(sessionId).timeout(
        const Duration(seconds: 3),
      );
      expect(stream.statusCode, HttpStatus.ok);
      expect(stream.headers.contentType?.mimeType, 'text/event-stream');

      final lines = StreamIterator(
        stream.transform(utf8.decoder).transform(const LineSplitter()),
      );
      addTearDown(lines.cancel);

      final initialReady = await _readSseEvent(lines);
      expect(initialReady.id, isNotNull);
      expect(initialReady.data, isEmpty);

      await sendServerNotification(mcpServer!, {'seq': 1});
      await sendServerNotification(mcpServer, {'seq': 2});
      final first = await _readSseJsonEvent(lines);
      final second = await _readSseJsonEvent(lines);
      expect(first.id, isNotNull);
      expect(second.id, isNotNull);
      expect(first.json['params'], containsPair('seq', 1));
      expect(second.json['params'], containsPair('seq', 2));

      final replay = await openGetSse(
        sessionId,
        lastEventId: initialReady.id,
      );
      expect(replay.statusCode, HttpStatus.ok);
      expect(replay.headers.contentType?.mimeType, 'text/event-stream');
      final replayLines = StreamIterator(
        replay.transform(utf8.decoder).transform(const LineSplitter()),
      );
      addTearDown(replayLines.cancel);

      final replayedFirst = await _readSseJsonEvent(replayLines);
      expect(replayedFirst.id, first.id);
      expect(replayedFirst.json['params'], containsPair('seq', 1));

      await sendServerNotification(mcpServer, {'seq': 'during-replay'});

      final replayedSecond = await _readSseJsonEvent(replayLines);
      expect(replayedSecond.id, second.id);
      expect(replayedSecond.json['params'], containsPair('seq', 2));

      // React immediately to the replayed JSON event. The transport must have
      // attached the resumed response before this event became observable.
      await sendServerNotification(mcpServer, {'seq': 3});

      final duringReplay = await _readSseJsonEvent(replayLines);
      expect(duringReplay.json['params'], containsPair('seq', 'during-replay'));
      final replayThird = await _readSseJsonEvent(replayLines);
      expect(replayThird.json['params'], containsPair('seq', 3));

      final deleteRes = await deleteSession(sessionId);
      expect(deleteRes.statusCode, HttpStatus.ok);
      expect(
        await lines.moveNext().timeout(const Duration(seconds: 3)),
        isFalse,
      );
      expect(
        await replayLines.moveNext().timeout(const Duration(seconds: 3)),
        isFalse,
      );
    });

    test('authentication', () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) =>
            McpServer(const Implementation(name: 'AuthServer', version: '1.0')),
        host: host,
        port: port,
        authenticator: (req) =>
            req.headers.value('Authorization') == 'Bearer secret',
      );
      await server.start();

      // 1. Fail without auth
      final resFail = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          const JsonRpcRequest(
            id: 1,
            method: 'initialize',
          ).toJson(),
        ),
      );
      expect(resFail.statusCode, HttpStatus.forbidden);

      // 2. Pass with auth
      final resPass = await http.post(
        Uri.parse(baseUrl),
        body: jsonEncode(
          JsonRpcRequest(
            id: 1,
            method: 'initialize',
            params: const InitializeRequestParams(
              protocolVersion: latestInitializationProtocolVersion,
              capabilities: ClientCapabilities(),
              clientInfo: Implementation(name: 'test', version: '1.0'),
            ).toJson(),
          ).toJson(),
        ),
        headers: {
          'Authorization': 'Bearer secret',
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
        },
      );
      expect(resPass.statusCode, HttpStatus.ok);
    });

    test('authentication remains forbidden without OAuth metadata', () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) => McpServer(
          const Implementation(name: 'LegacyAuthServer', version: '1.0'),
        ),
        host: host,
        port: port,
        authenticator: (req) => false,
      );
      await server.start();

      final res = await postInitialize();

      expect(res.statusCode, HttpStatus.forbidden);
      expect(res.headers, isNot(contains(HttpHeaders.wwwAuthenticateHeader)));
    });

    test('serves OAuth protected-resource metadata endpoints', () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) => McpServer(
          const Implementation(name: 'OAuthMetadataServer', version: '1.0'),
        ),
        host: host,
        port: port,
        oauthProtectedResource: OAuthProtectedResourceOptions(
          metadata: OAuthProtectedResourceMetadata(
            resource: Uri.parse(baseUrl),
            authorizationServers: [Uri.parse('https://auth.example.com')],
            scopesSupported: const ['tools:read'],
          ),
          scope: 'tools:read',
        ),
      );
      await server.start();

      final endpointMetadata = await http.get(
        Uri.parse(
          'http://$host:$port/.well-known/oauth-protected-resource/mcp',
        ),
      );
      final rootMetadata = await http.get(
        Uri.parse('http://$host:$port/.well-known/oauth-protected-resource'),
      );

      for (final response in [endpointMetadata, rootMetadata]) {
        expect(response.statusCode, HttpStatus.ok);
        expect(
          response.headers[HttpHeaders.contentTypeHeader],
          contains('json'),
        );
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        expect(body['resource'], baseUrl);
        expect(body['authorization_servers'], ['https://auth.example.com']);
        expect(body['bearer_methods_supported'], ['header']);
        expect(body['scopes_supported'], ['tools:read']);
      }
    });

    test('failed OAuth protected-resource auth returns bearer challenge',
        () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) => McpServer(
          const Implementation(name: 'OAuthChallengeServer', version: '1.0'),
        ),
        host: host,
        port: port,
        authenticator: (req) =>
            req.headers.value(HttpHeaders.authorizationHeader) ==
            'Bearer secret',
        oauthProtectedResource: OAuthProtectedResourceOptions(
          metadata: OAuthProtectedResourceMetadata(
            resource: Uri.parse(baseUrl),
            authorizationServers: [Uri.parse('https://auth.example.com')],
            scopesSupported: const ['tools:read'],
          ),
          scope: 'tools:read',
        ),
      );
      await server.start();

      final denied = await postInitialize();

      expect(denied.statusCode, HttpStatus.unauthorized);
      expect(denied.body, 'Unauthorized');
      final challenge = denied.headers[HttpHeaders.wwwAuthenticateHeader];
      expect(challenge, isNotNull);
      expect(challenge, startsWith('Bearer '));
      expect(
        challenge,
        contains(
          'resource_metadata="http://$host:$port/.well-known/oauth-protected-resource/mcp"',
        ),
      );
      expect(challenge, contains('scope="tools:read"'));

      final allowed = await postInitializeWithHeaders(
        headers: {
          HttpHeaders.authorizationHeader: 'Bearer secret',
        },
      );
      expect(allowed.statusCode, HttpStatus.ok);
    });

    test('OAuth insufficient-scope auth returns forbidden bearer challenge',
        () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) => McpServer(
          const Implementation(name: 'OAuthScopeServer', version: '1.0'),
        ),
        host: host,
        port: port,
        authenticationHandler: (req) {
          final authorization =
              req.headers.value(HttpHeaders.authorizationHeader);
          if (authorization == 'Bearer good') {
            return const StreamableMcpAuthenticationResult.allow();
          }
          if (authorization == 'Bearer missing-scope') {
            return const StreamableMcpAuthenticationResult.insufficientScope(
              scope: 'tools:write',
              errorDescription: 'Need tools:write',
            );
          }
          return const StreamableMcpAuthenticationResult.unauthorized();
        },
        oauthProtectedResource: OAuthProtectedResourceOptions(
          metadata: OAuthProtectedResourceMetadata(
            resource: Uri.parse(baseUrl),
            authorizationServers: [Uri.parse('https://auth.example.com')],
            scopesSupported: const ['tools:read', 'tools:write'],
          ),
          scope: 'tools:read',
        ),
      );
      await server.start();

      final missingScope = await postInitializeWithHeaders(
        headers: {
          HttpHeaders.authorizationHeader: 'Bearer missing-scope',
        },
      );

      expect(missingScope.statusCode, HttpStatus.forbidden);
      expect(missingScope.body, 'Forbidden');
      final scopeChallenge =
          missingScope.headers[HttpHeaders.wwwAuthenticateHeader];
      expect(scopeChallenge, contains('error="insufficient_scope"'));
      expect(scopeChallenge, contains('scope="tools:write"'));
      expect(scopeChallenge, contains('error_description="Need tools:write"'));
      expect(
        scopeChallenge,
        contains(
          'resource_metadata="http://$host:$port/.well-known/oauth-protected-resource/mcp"',
        ),
      );

      final unauthorized = await postInitialize();
      expect(unauthorized.statusCode, HttpStatus.unauthorized);
      expect(
        unauthorized.headers[HttpHeaders.wwwAuthenticateHeader],
        isNot(contains('insufficient_scope')),
      );

      final allowed = await postInitializeWithHeaders(
        headers: {
          HttpHeaders.authorizationHeader: 'Bearer good',
        },
      );
      expect(allowed.statusCode, HttpStatus.ok);
    });

    test('OAuth challenge can use configured public metadata URL', () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) => McpServer(
          const Implementation(name: 'PublicOAuthServer', version: '1.0'),
        ),
        host: host,
        port: port,
        authenticator: (req) => false,
        oauthProtectedResource: OAuthProtectedResourceOptions(
          metadata: OAuthProtectedResourceMetadata(
            resource: Uri.parse('https://mcp.example.com/mcp'),
            authorizationServers: [Uri.parse('https://auth.example.com')],
            scopesSupported: const ['tools:read'],
          ),
          metadataUri: Uri.parse(
            'https://mcp.example.com/.well-known/oauth-protected-resource/mcp',
          ),
          scope: 'tools:read',
        ),
      );
      await server.start();

      final denied = await postInitialize();

      expect(denied.statusCode, HttpStatus.unauthorized);
      final challenge = denied.headers[HttpHeaders.wwwAuthenticateHeader];
      expect(
        challenge,
        contains(
          'resource_metadata="https://mcp.example.com/.well-known/oauth-protected-resource/mcp"',
        ),
      );
      expect(
        challenge,
        isNot(contains('http://$host:$port')),
      );
    });

    test('dns rebinding protection blocks disallowed host header', () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) =>
            McpServer(const Implementation(name: 'DnsServer', version: '1.0')),
        host: host,
        port: port,
        enableDnsRebindingProtection: true,
        allowedHosts: {host},
      );
      await server.start();

      final initRequest = JsonRpcRequest(
        id: 1,
        method: 'initialize',
        params: const InitializeRequestParams(
          protocolVersion: latestInitializationProtocolVersion,
          capabilities: ClientCapabilities(),
          clientInfo: Implementation(name: 'Client', version: '1.0'),
        ).toJson(),
      );

      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse(baseUrl));
        req.headers.contentType = ContentType.json;
        req.headers.set(HttpHeaders.hostHeader, 'evil.example');
        req.headers.set('Accept', 'application/json, text/event-stream');
        req.write(jsonEncode(initRequest.toJson()));

        final res = await req.close();
        expect(res.statusCode, HttpStatus.forbidden);
        await res.drain();
      } finally {
        client.close(force: true);
      }
    });

    test('dns rebinding protection is enabled by default', () async {
      final initRequest = JsonRpcRequest(
        id: 1,
        method: 'initialize',
        params: const InitializeRequestParams(
          protocolVersion: latestInitializationProtocolVersion,
          capabilities: ClientCapabilities(),
          clientInfo: Implementation(name: 'Client', version: '1.0'),
        ).toJson(),
      );

      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse(baseUrl));
        req.headers.contentType = ContentType.json;
        req.headers.set(HttpHeaders.hostHeader, 'evil.example');
        req.headers.set('Accept', 'application/json, text/event-stream');
        req.write(jsonEncode(initRequest.toJson()));

        final res = await req.close();
        expect(res.statusCode, HttpStatus.forbidden);
        await res.drain();
      } finally {
        client.close(force: true);
      }
    });

    test('dns rebinding protection allows configured origin', () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) =>
            McpServer(const Implementation(name: 'DnsServer', version: '1.0')),
        host: host,
        port: port,
        enableDnsRebindingProtection: true,
        allowedHosts: {host},
        allowedOrigins: {'http://localhost:$port'},
      );
      await server.start();

      final res = await postInitializeWithHeaders(
        headers: {'Origin': 'http://localhost:$port'},
      );

      expect(res.statusCode, HttpStatus.ok);
      expect(
        res.headers['access-control-allow-origin'],
        'http://localhost:$port',
      );
      expect(res.headers['access-control-allow-credentials'], 'true');
      expect(res.headers[HttpHeaders.varyHeader], contains('Origin'));
    });

    test('default CORS credentials are limited to loopback requests', () async {
      final res = await postInitializeWithHeaders(
        headers: const {'Origin': 'http://localhost:5173'},
      );

      expect(res.statusCode, HttpStatus.ok);
      expect(
        res.headers['access-control-allow-origin'],
        'http://localhost:5173',
      );
      expect(res.headers['access-control-allow-credentials'], 'true');
    });

    test('default CORS credentials support IPv6 loopback origins', () async {
      final initRequest = JsonRpcRequest(
        id: 1,
        method: 'initialize',
        params: const InitializeRequestParams(
          protocolVersion: latestInitializationProtocolVersion,
          capabilities: ClientCapabilities(),
          clientInfo: Implementation(name: 'Client', version: '1.0'),
        ).toJson(),
      );

      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse(baseUrl));
        req.headers.contentType = ContentType.json;
        req.headers.set(HttpHeaders.hostHeader, '[::1]:$port');
        req.headers.set('Origin', 'http://[::1]:5173');
        req.headers.set('Accept', 'application/json, text/event-stream');
        req.write(jsonEncode(initRequest.toJson()));

        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        expect(
          res.headers.value('access-control-allow-origin'),
          'http://[::1]:5173',
        );
        expect(
          res.headers.value('access-control-allow-credentials'),
          'true',
        );
        await res.drain();
      } finally {
        client.close(force: true);
      }
    });

    test('disabled DNS protection does not imply credentialed loopback CORS',
        () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) =>
            McpServer(const Implementation(name: 'CorsServer', version: '1.0')),
        host: host,
        port: port,
        enableDnsRebindingProtection: false,
      );
      await server.start();

      final res = await postInitializeWithHeaders(
        headers: const {'Origin': 'http://localhost:5173'},
      );

      expect(res.statusCode, HttpStatus.ok);
      expect(res.headers['access-control-allow-origin'], '*');
      expect(res.headers['access-control-allow-credentials'], isNull);
    });

    test('explicit CORS origins apply when DNS protection is disabled',
        () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) =>
            McpServer(const Implementation(name: 'CorsServer', version: '1.0')),
        host: host,
        port: port,
        enableDnsRebindingProtection: false,
        allowedOrigins: {'http://localhost:5173'},
      );
      await server.start();

      final res = await postInitializeWithHeaders(
        headers: const {'Origin': 'http://localhost:5173'},
      );

      expect(res.statusCode, HttpStatus.ok);
      expect(
        res.headers['access-control-allow-origin'],
        'http://localhost:5173',
      );
      expect(res.headers['access-control-allow-credentials'], 'true');
    });

    test('configured CORS origins are snapshotted at construction', () async {
      await server.stop();

      final configuredOrigins = {'http://localhost:5173'};
      server = StreamableMcpServer(
        serverFactory: (sid) =>
            McpServer(const Implementation(name: 'CorsServer', version: '1.0')),
        host: host,
        port: port,
        enableDnsRebindingProtection: false,
        allowedOrigins: configuredOrigins,
      );
      configuredOrigins
        ..clear()
        ..add('https://untrusted.example');
      await server.start();

      final res = await postInitializeWithHeaders(
        headers: const {'Origin': 'http://localhost:5173'},
      );

      expect(res.statusCode, HttpStatus.ok);
      expect(
        res.headers['access-control-allow-origin'],
        'http://localhost:5173',
      );
      expect(res.headers['access-control-allow-credentials'], 'true');
      expect(
        () => server.allowedOrigins!.add('https://another.example'),
        throwsUnsupportedError,
      );
    });

    test('public host requires an explicit origin for credentialed CORS',
        () async {
      await server.stop();

      server = StreamableMcpServer(
        serverFactory: (sid) =>
            McpServer(const Implementation(name: 'DnsServer', version: '1.0')),
        host: host,
        port: port,
        enableDnsRebindingProtection: true,
        allowedHosts: {'mcp.example.com'},
      );
      await server.start();

      final initRequest = JsonRpcRequest(
        id: 1,
        method: 'initialize',
        params: const InitializeRequestParams(
          protocolVersion: latestInitializationProtocolVersion,
          capabilities: ClientCapabilities(),
          clientInfo: Implementation(name: 'Client', version: '1.0'),
        ).toJson(),
      );

      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse(baseUrl));
        req.headers.contentType = ContentType.json;
        req.headers.set(HttpHeaders.hostHeader, 'mcp.example.com');
        req.headers.set('Origin', 'https://mcp.example.com:444');
        req.headers.set('Accept', 'application/json, text/event-stream');
        req.write(jsonEncode(initRequest.toJson()));

        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        expect(res.headers.value('access-control-allow-origin'), '*');
        expect(
          res.headers.value('access-control-allow-credentials'),
          isNull,
        );
        await res.drain();
      } finally {
        client.close(force: true);
      }
    });

    test('rejects PUT request with 405 Method Not Allowed', () async {
      final client = http.Client();
      try {
        final req = http.Request('PUT', Uri.parse(baseUrl));
        req.headers['Content-Type'] = 'application/json';
        req.body = jsonEncode({'data': 'test'});
        final streamedRes = await client.send(req);
        final res = await http.Response.fromStream(streamedRes);

        expect(res.statusCode, HttpStatus.methodNotAllowed);
      } finally {
        client.close();
      }
    });

    test('rejects PATCH request with 405 Method Not Allowed', () async {
      final client = http.Client();
      try {
        final req = http.Request('PATCH', Uri.parse(baseUrl));
        req.headers['Content-Type'] = 'application/json';
        req.body = jsonEncode({'data': 'test'});
        final streamedRes = await client.send(req);
        final res = await http.Response.fromStream(streamedRes);

        expect(res.statusCode, HttpStatus.methodNotAllowed);
      } finally {
        client.close();
      }
    });

    test('DELETE request requires valid session ID', () async {
      final client = http.Client();
      try {
        final req = http.Request('DELETE', Uri.parse(baseUrl));
        final streamedRes = await client.send(req);
        final res = await http.Response.fromStream(streamedRes);

        // Should fail without session ID
        expect(res.statusCode, HttpStatus.badRequest);
      } finally {
        client.close();
      }
    });

    test('DELETE request with valid session closes session', () async {
      // First, initialize a session
      final initRequest = JsonRpcRequest(
        id: 1,
        method: 'initialize',
        params: const InitializeRequestParams(
          protocolVersion: latestInitializationProtocolVersion,
          capabilities: ClientCapabilities(),
          clientInfo: Implementation(name: 'Client', version: '1.0'),
        ).toJson(),
      );

      final httpClient = HttpClient();
      String? sessionId;

      try {
        // Initialize session
        final initReq = await httpClient.postUrl(Uri.parse(baseUrl));
        initReq.headers.contentType = ContentType.json;
        initReq.headers.add('Accept', 'application/json, text/event-stream');
        initReq.write(jsonEncode(initRequest.toJson()));
        final initRes = await initReq.close();
        sessionId = initRes.headers.value('mcp-session-id');
        await initRes.drain();

        expect(sessionId, isNotNull);

        // Now send DELETE with the session ID
        final deleteReq = await httpClient.deleteUrl(Uri.parse(baseUrl));
        deleteReq.headers.add('mcp-session-id', sessionId!);
        final deleteRes = await deleteReq.close();

        expect(deleteRes.statusCode, HttpStatus.ok);
        await deleteRes.drain();
      } finally {
        httpClient.close(force: true);
      }
    });

    test('rejects requests to invalid paths', () async {
      final invalidUrl = 'http://$host:$port/invalid';
      final res = await http.get(Uri.parse(invalidUrl));

      expect(res.statusCode, HttpStatus.notFound);
    });

    for (final responseMode in const [
      (name: 'SSE', enableJsonResponse: false),
      (name: 'JSON', enableJsonResponse: true),
    ]) {
      test(
        'stop closes pending stateless ${responseMode.name} transports',
        () async {
          await server.stop();
          final requestStarted = Completer<void>();
          final cancellationObserved = Completer<void>();
          server = StreamableMcpServer(
            serverFactory: (sessionId) {
              final mcpServer = McpServer(
                const Implementation(
                  name: 'PendingStatelessServer',
                  version: '1.0.0',
                ),
                options: const McpServerOptions(
                  protocol: McpProtocol.stable,
                ),
              );
              mcpServer.server.setRequestHandler<JsonRpcRequest>(
                'test/pending',
                (request, extra) async {
                  final abortSubscription = extra.signal.onAbort.listen((_) {
                    if (!cancellationObserved.isCompleted) {
                      cancellationObserved.complete();
                    }
                  });
                  if (!requestStarted.isCompleted) {
                    requestStarted.complete();
                  }
                  try {
                    await cancellationObserved.future;
                  } finally {
                    await abortSubscription.cancel();
                  }
                  return const EmptyResult();
                },
                (id, params, meta) => JsonRpcRequest(
                  id: id,
                  method: 'test/pending',
                  params: params,
                  meta: meta,
                ),
              );
              return mcpServer;
            },
            host: host,
            port: port,
            enableJsonResponse: responseMode.enableJsonResponse,
          );
          await server.start();

          final socket = await Socket.connect(host, port);
          addTearDown(socket.destroy);
          final socketClosed = Completer<void>();
          final socketSubscription = socket.listen(
            null,
            onDone: socketClosed.complete,
            onError: (Object _) {
              if (!socketClosed.isCompleted) {
                socketClosed.complete();
              }
            },
            cancelOnError: true,
          );
          addTearDown(socketSubscription.cancel);
          final body = jsonEncode(
            JsonRpcRequest(
              id: 'pending-${responseMode.name.toLowerCase()}',
              method: 'test/pending',
              params: {'_meta': statelessMeta()},
            ).toJson(),
          );
          final bodyBytes = utf8.encode(body);
          socket.add(
            utf8.encode(
              'POST /mcp HTTP/1.1\r\n'
              'Host: $host:$port\r\n'
              'Content-Type: application/json\r\n'
              'Accept: application/json, text/event-stream\r\n'
              'MCP-Protocol-Version: $stableProtocolVersion\r\n'
              'Mcp-Method: test/pending\r\n'
              'Content-Length: ${bodyBytes.length}\r\n'
              '\r\n',
            ),
          );
          socket.add(bodyBytes);
          await socket.flush();
          await requestStarted.future.timeout(const Duration(seconds: 3));

          await server.stop().timeout(const Duration(seconds: 3));

          await socketClosed.future.timeout(const Duration(seconds: 3));
          await cancellationObserved.future.timeout(
            const Duration(seconds: 3),
          );
        },
      );
    }

    test('stop prevents a tracked stateless request from starting late',
        () async {
      await server.stop();
      final serverCreated = Completer<void>();
      var shutdownStarted = false;
      var lateHandlerCalls = 0;
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          if (!serverCreated.isCompleted) {
            serverCreated.complete();
          }
          final mcpServer = McpServer(
            const Implementation(
              name: 'StoppingStatelessServer',
              version: '1.0.0',
            ),
            options: const McpServerOptions(protocol: McpProtocol.stable),
          );
          mcpServer.server.setRequestHandler<JsonRpcRequest>(
            'test/stop-race',
            (request, extra) async {
              if (shutdownStarted) {
                lateHandlerCalls++;
              }
              return const EmptyResult();
            },
            (id, params, meta) => JsonRpcRequest(
              id: id,
              method: 'test/stop-race',
              params: params,
              meta: meta,
            ),
          );
          return mcpServer;
        },
        host: host,
        port: port,
        enableJsonResponse: true,
      );
      await server.start();

      final socket = await Socket.connect(host, port);
      addTearDown(socket.destroy);
      final body = jsonEncode(
        JsonRpcRequest(
          id: 'stop-race',
          method: 'test/stop-race',
          params: {'_meta': statelessMeta()},
        ).toJson(),
      );
      final bodyBytes = utf8.encode(body);
      socket.add(
        utf8.encode(
          'POST /mcp HTTP/1.1\r\n'
          'Host: $host:$port\r\n'
          'Content-Type: application/json\r\n'
          'Accept: application/json, text/event-stream\r\n'
          'MCP-Protocol-Version: $stableProtocolVersion\r\n'
          'Mcp-Method: test/stop-race\r\n'
          'Content-Length: ${bodyBytes.length}\r\n'
          '\r\n',
        ),
      );
      socket.add(bodyBytes);
      await socket.flush();
      await serverCreated.future.timeout(const Duration(seconds: 3));

      // A fast platform may enter the handler before the test resumes from
      // serverCreated; that is not work starting after shutdown. Only count
      // dispatch that begins after stop() is invoked below.
      shutdownStarted = true;
      await server.stop().timeout(const Duration(seconds: 3));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(lateHandlerCalls, 0);
    });

    test('completed stateless transports leave the active stop set', () async {
      await server.stop();
      var transportCloseCallbacks = 0;
      server = StreamableMcpServer(
        serverFactory: (sessionId) {
          final mcpServer = McpServer(
            const Implementation(
              name: 'CompletedStatelessServer',
              version: '1.0.0',
            ),
            options: const McpServerOptions(protocol: McpProtocol.stable),
          );
          mcpServer.server.onclose = () {
            transportCloseCallbacks++;
          };
          mcpServer.registerTool(
            'echo',
            inputSchema: const ToolInputSchema(),
            callback: (arguments, extra) async =>
                const CallToolResult(content: []),
          );
          return mcpServer;
        },
        host: host,
        port: port,
        enableJsonResponse: true,
      );
      await server.start();

      for (var id = 0; id < 3; id++) {
        final response = await http.post(
          Uri.parse(baseUrl),
          body: jsonEncode(
            JsonRpcListToolsRequest(
              id: 'completed-$id',
              meta: statelessMeta(),
            ).toJson(),
          ),
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json, text/event-stream',
            'MCP-Protocol-Version': stableProtocolVersion,
            'Mcp-Method': Method.toolsList,
          },
        );
        expect(response.statusCode, HttpStatus.ok);
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));

      await server.stop();

      expect(transportCloseCallbacks, 0);
    });

    test('server can be stopped and restarted', () async {
      await server.stop();
      await server.start();
      port = server.boundPort;
      baseUrl = 'http://$host:$port/mcp';

      // Should be able to handle OPTIONS request after restart
      final client = http.Client();
      try {
        final req = http.Request('OPTIONS', Uri.parse(baseUrl));
        final streamedRes = await client.send(req);
        final res = await http.Response.fromStream(streamedRes);

        expect(res.statusCode, HttpStatus.ok);
      } finally {
        client.close();
      }
    });

    test('server port is exposed correctly', () async {
      expect(server.port, equals(0));
      expect(server.boundPort, equals(port));
    });

    test('bound port exposes OS-assigned port', () async {
      await server.stop();
      server = StreamableMcpServer(
        serverFactory: (sid) =>
            McpServer(const Implementation(name: 'PortServer', version: '1.0')),
        host: host,
        port: 0,
      );
      await server.start();

      expect(server.port, equals(0));
      expect(server.boundPort, isNot(0));
    });
  });
}
