// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:webdev/src/sdk_version.dart';

void main() {
  late Directory sdkDirectory;

  setUp(() {
    sdkDirectory = Directory.systemTemp.createTempSync('sdk_version_test');
  });

  tearDown(() {
    sdkDirectory.deleteSync(recursive: true);
  });

  void writeVersionFile(String contents) {
    File(p.join(sdkDirectory.path, 'version')).writeAsStringSync(contents);
  }

  test('allows the SDK that is running the test', validateSdkVersion);

  test('allows an SDK with the same version', () {
    writeVersionFile('3.14.3\n');
    validateSdkVersion(
      sdkDirectory: sdkDirectory.path,
      compiledVersion: '3.14.3',
    );
  });

  test('rejects an SDK with a different version', () {
    writeVersionFile('3.15.0-106.0.dev\n');
    expect(
      () => validateSdkVersion(
        sdkDirectory: sdkDirectory.path,
        compiledVersion: '3.14.3',
      ),
      throwsA(
        isA<SdkVersionMismatchException>()
            .having((e) => e.compiledVersion, 'compiledVersion', '3.14.3')
            .having(
              (e) => e.currentVersion,
              'currentVersion',
              '3.15.0-106.0.dev',
            )
            .having((e) => e.sdkDirectory, 'sdkDirectory', sdkDirectory.path)
            .having(
              (e) => e.message,
              'message',
              contains('dart install webdev'),
            ),
      ),
    );
  });

  test('rejects an SDK without a version file', () {
    final expectedVersionFile = p.join(sdkDirectory.path, 'version');
    expect(
      () => validateSdkVersion(
        sdkDirectory: sdkDirectory.path,
        compiledVersion: '3.14.3',
      ),
      throwsA(
        isA<MissingSdkVersionException>()
            .having((e) => e.sdkDirectory, 'sdkDirectory', sdkDirectory.path)
            .having(
              (e) => e.versionFilePath,
              'versionFilePath',
              expectedVersionFile,
            )
            .having(
              (e) => e.message,
              'message',
              allOf(
                contains('complete Dart SDK directory'),
                contains('`version` file is missing'),
              ),
            ),
      ),
    );
  });
}
