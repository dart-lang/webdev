// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:io';

import 'package:path/path.dart' as p;

import 'util.dart';

/// The version of the Dart SDK that compiled webdev.
///
/// When webdev is installed with `dart install`, this is the SDK that ran
/// `dart install`. [Platform.version] looks like
/// `3.14.3 (stable) (Tue Dec 8 00:01:08 2026 -0800) on "linux_x64"`.
final String compiledSdkVersion = Platform.version.split(' ').first;

/// Thrown when the Dart SDK cannot be validated against [compiledSdkVersion].
sealed class SdkVersionException implements Exception {
  /// The Dart SDK directory that failed validation.
  final String sdkDirectory;

  const SdkVersionException({required this.sdkDirectory});

  String get message;

  @override
  String toString() => message;
}

/// Thrown when the Dart SDK in [sdkDirectory] is missing its `version` file.
final class MissingSdkVersionException extends SdkVersionException {
  /// The path where the SDK `version` file was expected.
  final String versionFilePath;

  const MissingSdkVersionException({
    required super.sdkDirectory,
    required this.versionFilePath,
  });

  @override
  String get message =>
      'A complete Dart SDK directory could not be found at $sdkDirectory.\n'
      'The `version` file is missing (expected $versionFilePath).';
}

/// Thrown when webdev was compiled with a different version of the Dart SDK
/// than the one it uses to build and debug.
final class SdkVersionMismatchException extends SdkVersionException {
  /// The version of the Dart SDK that compiled webdev.
  final String compiledVersion;

  /// The version of the Dart SDK in [sdkDirectory].
  final String currentVersion;

  const SdkVersionMismatchException({
    required this.compiledVersion,
    required this.currentVersion,
    required super.sdkDirectory,
  });

  @override
  String get message =>
      'The Dart SDK version must match the version webdev was installed with.\n'
      '  Installed with: Dart SDK $compiledVersion\n'
      '  Found:          Dart SDK $currentVersion ($sdkDirectory)\n'
      'To fix this, reinstall webdev (`dart install webdev`) or change the\n'
      'discoverable Dart SDK to version $compiledVersion.';
}

/// Validates that the Dart SDK in [sdkDirectory] matches [compiledVersion].
///
/// Reads the SDK version from the `version` file in [sdkDirectory]. Throws a
/// [MissingSdkVersionException] if that file does not exist, or an
/// [SdkVersionMismatchException] if the versions do not match. [sdkDirectory]
/// defaults to the SDK root two levels above [dartPath], and [compiledVersion]
/// defaults to [compiledSdkVersion].
void validateSdkVersion({String? sdkDirectory, String? compiledVersion}) {
  sdkDirectory ??= p.dirname(p.dirname(dartPath));
  compiledVersion ??= compiledSdkVersion;
  final versionFile = File(p.join(sdkDirectory, 'version'));
  if (!versionFile.existsSync()) {
    throw MissingSdkVersionException(
      sdkDirectory: sdkDirectory,
      versionFilePath: versionFile.path,
    );
  }
  final currentVersion = versionFile.readAsStringSync().trim();
  if (currentVersion != compiledVersion) {
    throw SdkVersionMismatchException(
      compiledVersion: compiledVersion,
      currentVersion: currentVersion,
      sdkDirectory: sdkDirectory,
    );
  }
}
