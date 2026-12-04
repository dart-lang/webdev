// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:build_daemon/data/build_status.dart' as daemon;
import 'package:logging/logging.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:webdev/src/command/configuration.dart';
import 'package:webdev/src/serve/webdev_server.dart';

const _xForwardedHostHeader = 'x-forwarded-host';
const _indexHtmlBody = '<html>ok</html>';
const _dwdsClientPath = '/dwds/src/injected/client.js';

Handler _createValidatedHandler(String hostname) => const Pipeline()
    .addMiddleware(validateHostHeader(hostname))
    .addHandler((_) => Response.ok('ok'));

Future<Response> _sendMiddlewareRequest(
  Handler handler, {
  Object? host,
  Map<String, Object>? extraHeaders,
}) async {
  final headers = <String, Object>{
    if (host != null) HttpHeaders.hostHeader: host,
    ...?extraHeaders,
  };
  final request = Request(
    'GET',
    Uri.parse('http://localhost:8080/index.html'),
    headers: headers,
  );
  return handler(request);
}

Future<String> _sendRawHttpRequest(int port, String rawRequest) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
  try {
    socket.write(rawRequest);
    await socket.flush();
    final response = await utf8.decoder.bind(socket).join();
    return response.split('\r\n').first;
  } finally {
    socket.destroy();
  }
}

Future<({int statusCode, String body})> _sendHttpRequest(
  HttpClient client,
  int port,
  String path, {
  String? host,
  Map<String, String>? extraHeaders,
}) async {
  final request = await client.getUrl(Uri.parse('http://127.0.0.1:$port$path'));
  if (host != null) {
    request.headers.set(HttpHeaders.hostHeader, host);
  }
  if (extraHeaders != null) {
    for (final MapEntry(:key, :value) in extraHeaders.entries) {
      request.headers.set(key, value);
    }
  }
  final response = await request.close();
  final body = await response
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  return (statusCode: response.statusCode, body: body);
}

void main() {
  group('validateHostHeader', () {
    test('allows loopback and IP literal hosts on localhost bind', () async {
      final handler = _createValidatedHandler('localhost');
      for (final host in const <String>[
        'localhost',
        'localhost:8080',
        'LOCALHOST:8080',
        'localhost:80',
        '127.0.0.1',
        '127.0.0.1:8080',
        '[::1]',
        '[::1]:8080',
        '192.168.1.10:8080',
        '[2001:db8::1]:8080',
      ]) {
        final response = await _sendMiddlewareRequest(handler, host: host);
        expect(response.statusCode, HttpStatus.ok, reason: 'Host: $host');
      }
    });

    test(
      'rejects DNS-rebound, missing, duplicate, and invalid hosts',
      () async {
        final handler = _createValidatedHandler('localhost');

        final missingResponse = await _sendMiddlewareRequest(handler);
        expect(missingResponse.statusCode, HttpStatus.forbidden);

        final duplicateResponse = await _sendMiddlewareRequest(
          handler,
          host: const <String>['localhost:8080', 'attacker.com:8080'],
        );
        expect(duplicateResponse.statusCode, HttpStatus.forbidden);

        final forwardedBypassResponse = await _sendMiddlewareRequest(
          handler,
          host: 'attacker.com:8080',
          extraHeaders: const <String, Object>{
            _xForwardedHostHeader: 'localhost:8080',
          },
        );
        expect(forwardedBypassResponse.statusCode, HttpStatus.forbidden);

        for (final host in const <String>[
          '',
          'attacker.com',
          'attacker.com:8080',
          'localhost.attacker.com',
          'localhost.attacker.com:8080',
          'localhost,evil.com',
          'localhost:abc',
          '::1',
        ]) {
          final response = await _sendMiddlewareRequest(handler, host: host);
          expect(
            response.statusCode,
            HttpStatus.forbidden,
            reason: 'Host: "$host"',
          );
        }
      },
    );

    test('logs a warning with --hostname hint when rejecting', () async {
      final handler = _createValidatedHandler('localhost');
      final records = <LogRecord>[];
      final sub = Logger('WebDevServer').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      final response = await _sendMiddlewareRequest(
        handler,
        host: 'attacker.com:8080',
      );
      expect(response.statusCode, HttpStatus.forbidden);
      expect(
        records,
        contains(
          isA<LogRecord>()
              .having((r) => r.level, 'level', Level.WARNING)
              .having(
                (r) => r.message,
                'message',
                allOf(contains('attacker.com'), contains('--$hostnameFlag')),
              ),
        ),
      );
    });

    test('allows configured custom hostname case-insensitively', () async {
      final handler = _createValidatedHandler('DevBox.Example.COM');

      for (final host in const <String>[
        'devbox.example.com',
        'devbox.example.com:8080',
        'DEVBOX.EXAMPLE.COM:8080',
        'localhost:8080',
        '127.0.0.1:8080',
        '[::1]:8080',
      ]) {
        final response = await _sendMiddlewareRequest(handler, host: host);
        expect(response.statusCode, HttpStatus.ok, reason: 'Host: $host');
      }

      for (final host in const <String>[
        'other.example.com',
        'other.example.com:8080',
        'devbox.example.com.attacker.com',
      ]) {
        final response = await _sendMiddlewareRequest(handler, host: host);
        expect(
          response.statusCode,
          HttpStatus.forbidden,
          reason: 'Host: $host',
        );
      }
    });

    for (final wildcard in const <String>[
      '0.0.0.0',
      '::',
      '[::]',
      'any',
      'ANY',
    ]) {
      test('wildcard bind ($wildcard) allows any host', () async {
        final handler = _createValidatedHandler(wildcard);

        for (final host in const <String>[
          'localhost:8080',
          'attacker.com',
          'devbox.example.com:8080',
          '192.168.1.10:8080',
          '[::1]:8080',
        ]) {
          final response = await _sendMiddlewareRequest(handler, host: host);
          expect(response.statusCode, HttpStatus.ok, reason: 'Host: $host');
        }
      });
    }
  });

  group('WebDevServer Host header integration', () {
    late HttpServer assetServer;
    late HttpClient client;

    setUp(() async {
      assetServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      assetServer.listen((request) {
        if (request.uri.path == '/web/index.html') {
          request.response
            ..statusCode = HttpStatus.ok
            ..write(_indexHtmlBody);
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        unawaited(request.response.close());
      });
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await assetServer.close(force: true);
    });

    test('rejects DNS-rebound and missing Host headers on served endpoints', () async {
      final server = await WebDevServer.start(
        ServerOptions(
          Configuration(
            autoRun: false,
            canaryFeatures: true,
            debug: false,
            debugExtension: false,
            enableExpressionEvaluation: false,
            enableInjectedClient: true,
            hostname: 'localhost',
          ),
          0,
          'web',
          assetServer.port,
        ),
        const Stream<daemon.BuildResults>.empty(),
      );
      addTearDown(server.stop);

      final port = server.port;
      const servedPaths = <String>[
        '/$reloadedSourcesFileName',
        '/index.html',
        '/favicon.ico',
        _dwdsClientPath,
      ];

      for (final path in servedPaths) {
        final okResponse = await _sendHttpRequest(
          client,
          port,
          path,
          host: 'localhost:$port',
        );
        expect(okResponse.statusCode, HttpStatus.ok, reason: path);
        if (path == '/$reloadedSourcesFileName') {
          expect(okResponse.body, '[]');
        } else if (path == '/index.html') {
          expect(okResponse.body, _indexHtmlBody);
        }

        final rejectedResponse = await _sendHttpRequest(
          client,
          port,
          path,
          host: 'attacker.com:$port',
        );
        expect(rejectedResponse.statusCode, HttpStatus.forbidden, reason: path);
      }

      // X-Forwarded-Host must not bypass Host validation.
      final forwardedBypass = await _sendHttpRequest(
        client,
        port,
        '/index.html',
        host: 'attacker.com:$port',
        extraHeaders: <String, String>{
          _xForwardedHostHeader: 'localhost:$port',
        },
      );
      expect(forwardedBypass.statusCode, HttpStatus.forbidden);

      // Missing Host header on HTTP/1.0 and duplicate Host headers on HTTP/1.1.
      final missingHostStatus = await _sendRawHttpRequest(
        port,
        'GET /$reloadedSourcesFileName HTTP/1.0\r\n'
        'Connection: close\r\n'
        '\r\n',
      );
      expect(missingHostStatus, contains('403'));

      final duplicateHostStatus = await _sendRawHttpRequest(
        port,
        'GET /index.html HTTP/1.1\r\n'
        'Host: localhost:$port\r\n'
        'Host: attacker.com:$port\r\n'
        'Connection: close\r\n'
        '\r\n',
      );
      expect(duplicateHostStatus, contains('403'));
    });
  });
}
