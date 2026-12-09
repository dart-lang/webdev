// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:build_daemon/data/build_status.dart' as daemon;
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';
import 'package:webdev/src/command/configuration.dart';
import 'package:webdev/src/serve/webdev_server.dart';

Future<int> _checkHost(String host, {String hostname = 'localhost'}) async {
  final handler = const Pipeline()
      .addMiddleware(validateHostHeader(hostname))
      .addHandler((_) => Response.ok('ok'));
  final response = await handler(
    Request(
      'GET',
      Uri.parse('http://localhost:8080/'),
      headers: <String, Object>{HttpHeaders.hostHeader: host},
    ),
  );
  return response.statusCode;
}

Future<int> _httpStatus(
  HttpClient client,
  int port,
  String path, {
  required String host,
  String? forwardedHost,
}) async {
  final request = await client.getUrl(Uri.parse('http://127.0.0.1:$port$path'));
  request.headers.set(HttpHeaders.hostHeader, host);
  if (forwardedHost != null) {
    request.headers.set('x-forwarded-host', forwardedHost);
  }
  final response = await request.close();
  await response.drain<void>();
  return response.statusCode;
}

Future<String> _rawStatusLine(int port, String rawRequest) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
  try {
    socket.write(rawRequest);
    await socket.flush();
    return (await utf8.decoder.bind(socket).join()).split('\r\n').first;
  } finally {
    socket.destroy();
  }
}

void main() {
  group('validateHostHeader', () {
    test('allows loopback/IP literals and rejects untrusted/invalid', () async {
      for (final host in const <String>[
        'localhost',
        'localhost:8080',
        'LOCALHOST:8080',
        '127.0.0.1:8080',
        '[::1]:8080',
        '192.168.1.10:8080',
        '[2001:db8::1]:8080',
      ]) {
        expect(await _checkHost(host), HttpStatus.ok, reason: host);
      }
      for (final host in const <String>[
        '',
        'attacker.com',
        'attacker.com:8080',
        'localhost.attacker.com',
        'localhost,evil.com',
        'localhost:abc',
        '::1',
      ]) {
        expect(await _checkHost(host), HttpStatus.forbidden, reason: host);
      }
    });

    test('allows configured custom hostname case-insensitively', () async {
      const custom = 'DevBox.Example.COM';
      for (final host in const <String>[
        'devbox.example.com:8080',
        'DEVBOX.EXAMPLE.COM:8080',
        'localhost:8080',
      ]) {
        expect(
          await _checkHost(host, hostname: custom),
          HttpStatus.ok,
          reason: host,
        );
      }
      for (final host in const <String>[
        'other.example.com:8080',
        'devbox.example.com.attacker.com',
      ]) {
        expect(
          await _checkHost(host, hostname: custom),
          HttpStatus.forbidden,
          reason: host,
        );
      }
    });

    test('bypasses validation on wildcard binds', () async {
      for (final wildcard in const <String>['0.0.0.0', '::', 'any', 'ANY']) {
        expect(
          await _checkHost('attacker.com', hostname: wildcard),
          HttpStatus.ok,
          reason: wildcard,
        );
      }
    });
  });

  test(
    'WebDevServer rejects untrusted, missing, and duplicate Hosts',
    () async {
      final assetServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => assetServer.close(force: true));
      assetServer.listen((request) {
        request.response.statusCode = request.uri.path == '/web/index.html'
            ? HttpStatus.ok
            : HttpStatus.notFound;
        unawaited(request.response.close());
      });

      final server = await WebDevServer.start(
        ServerOptions(
          Configuration(
            canaryFeatures: true,
            enableExpressionEvaluation: false,
          ),
          0,
          'web',
          assetServer.port,
        ),
        const Stream<daemon.BuildResults>.empty(),
      );
      addTearDown(server.stop);

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final port = server.port;

      for (final path in const <String>[
        '/$reloadedSourcesFileName',
        '/index.html',
        '/favicon.ico',
        '/dwds/src/injected/client.js',
      ]) {
        expect(
          await _httpStatus(client, port, path, host: 'localhost:$port'),
          HttpStatus.ok,
          reason: path,
        );
        expect(
          await _httpStatus(client, port, path, host: 'attacker.com:$port'),
          HttpStatus.forbidden,
          reason: path,
        );
      }

      expect(
        await _httpStatus(
          client,
          port,
          '/index.html',
          host: 'attacker.com:$port',
          forwardedHost: 'localhost:$port',
        ),
        HttpStatus.forbidden,
      );

      expect(
        await _rawStatusLine(
          port,
          'GET /$reloadedSourcesFileName HTTP/1.0\r\nConnection: close\r\n\r\n',
        ),
        contains('403'),
      );
      expect(
        await _rawStatusLine(
          port,
          'GET /index.html HTTP/1.1\r\n'
          'Host: localhost:$port\r\n'
          'Host: attacker.com:$port\r\n'
          'Connection: close\r\n\r\n',
        ),
        contains('403'),
      );
    },
  );
}
