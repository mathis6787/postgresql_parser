import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

/// Reads the version registry shared by the build and link hooks.
List<int> postgresVersions(Uri packageRoot, void Function(Uri) addDependency) {
  final file = File.fromUri(packageRoot.resolve('native/versions.json'));
  addDependency(file.uri);
  return (jsonDecode(file.readAsStringSync()) as List).cast<int>();
}

/// The same native configuration is used to compile and link each grammar.
CLibrary parserLibrary(
  Uri packageRoot,
  OS os,
  int version,
  void Function(Uri) addDependency, {
  bool standalone = false,
}) {
  if (os != OS.macOS && os != OS.linux) {
    throw UnsupportedError('postgresql_parser supports macOS and Linux only.');
  }
  final base = 'native/pg$version/libpg_query';
  final root = packageRoot.toFilePath();
  final sourceDirs = ['$base/src', '$base/src/postgres'];
  final sources = <String>[
    'native/pg$version/bridge.c',
    '$base/vendor/xxhash/xxhash.c',
  ];
  final upb = File.fromUri(packageRoot.resolve('$base/vendor/upb/upb.c'));
  final includes = <String>[
    base,
    '$base/vendor',
    '$base/src/include',
    '$base/src/postgres/include',
  ];
  if (upb.existsSync()) {
    sources.addAll([
      '$base/vendor/upb/upb.c',
      '$base/vendor/upb/third_party/utf8_range/utf8_range.c',
      '$base/protobuf/pg_query.upb_minitable.c',
    ]);
    includes.addAll([
      '$base/vendor/upb',
      '$base/vendor/upb/third_party/utf8_range',
    ]);
  } else {
    sources.addAll([
      '$base/vendor/protobuf-c/protobuf-c.c',
      '$base/protobuf/pg_query.pb-c.c',
    ]);
  }

  for (final relativeDir in sourceDirs) {
    final directory = Directory.fromUri(packageRoot.resolve('$relativeDir/'));
    addDependency(directory.uri);
    sources.addAll(
      directory
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.c'))
          .map((file) => file.path.substring(root.length)),
    );
  }
  sources.sort();

  // JIT/source builds do not run a link hook. Preserve their original export
  // boundary; AOT exports must instead be selected by the recorded-use linker.
  final exports = <String>[];
  if (standalone) {
    if (os == OS.macOS) {
      exports.addAll([
        '-Wl,-exported_symbol,_pgp${version}_parse',
        '-Wl,-exported_symbol,_pgp${version}_parse_plpgsql',
        '-Wl,-exported_symbol,_pgp${version}_free_response',
      ]);
    } else {
      final script = packageRoot.resolve('native/pg$version/exports.map');
      addDependency(script);
      exports.add('-Wl,--version-script=${script.toFilePath()}');
    }
  }

  return CLibrary(
    name: 'pg_query_$version',
    assetName: 'src/native/pg$version.dart',
    sources: sources,
    includes: includes,
    flags: [
      '-fno-strict-aliasing',
      '-fwrapv',
      '-fvisibility=hidden',
      // ELF garbage collection needs individual sections within each object.
      if (os == OS.linux) ...['-ffunction-sections', '-fdata-sections'],
      ...exports,
    ],
    buildModeDefine: false,
    libraries: os == OS.linux ? const ['m'] : const [],
  );
}
