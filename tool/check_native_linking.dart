import 'dart:convert';
import 'dart:io';

/// Builds real AOT consumers and checks both exports and runtime behavior.
/// Requires nm (Xcode tools on macOS, binutils on Linux).
Future<void> main() async {
  if (!Platform.isMacOS && !Platform.isLinux) {
    throw UnsupportedError('Native linking checks require macOS or Linux.');
  }
  final root = Directory.fromUri(Platform.script.resolve('../'));
  final output = Directory('${root.path}/build/native-linking');
  final cliRoot = Directory('${root.path}/packages/serverpod_sql_check');
  // Entry points must live under the CLI package so Dart discovers its native
  // dependencies (the private workspace root has no dependencies of its own).
  final fixtures = Directory('${cliRoot.path}/.dart_tool/native_linking');
  await fixtures.create(recursive: true);

  Future<ProcessResult> run(
    String executable,
    List<String> arguments,
    String cwd, {
    int expectedExit = 0,
  }) async {
    final result = await Process.run(
      executable,
      arguments,
      workingDirectory: cwd,
      environment: {'SQL_CHECK_DATABASE_URL': ''},
    );
    if (result.exitCode != expectedExit) {
      throw StateError(
        '$executable ${arguments.join(' ')} failed (${result.exitCode}):\n'
        '${result.stdout}\n${result.stderr}',
      );
    }
    return result;
  }

  final versions = (jsonDecode(
    await File('${root.path}/packages/postgresql_parser/native/versions.json')
        .readAsString(),
  ) as List).cast<int>();
  final report = <String, Object>{};

  Future<void> inspect(
    String name,
    Directory bundle,
    Set<String> suffixes,
  ) async {
    final sizes = <String, int>{};
    final symbols = <String, List<String>>{};
    final libraries = await bundle
        .list(recursive: true)
        .where(
          (entry) =>
              entry is File &&
              RegExp(r'libpg_query_\d+\.(dylib|so)$').hasMatch(entry.path),
        )
        .cast<File>()
        .toList();
    final expectedCount = suffixes.isEmpty ? 0 : versions.length;
    if (libraries.length != expectedCount) {
      throw StateError(
        '$name bundled ${libraries.length} native libraries; expected $expectedCount.',
      );
    }
    for (final library in libraries) {
      final major = int.parse(
        RegExp(r'libpg_query_(\d+)').firstMatch(library.path)![1]!,
      );
      final result = await run('nm', [
        if (Platform.isMacOS) '-gU' else ...['-D', '--defined-only'],
        library.path,
      ], root.path);
      final exported = RegExp(r'^\S+\s+\w\s+(\S+)$', multiLine: true)
          .allMatches(result.stdout.toString())
          .map((match) => match[1]!)
          .map((symbol) => Platform.isMacOS ? symbol.substring(1) : symbol)
          .toSet();
      final expected = {for (final suffix in suffixes) 'pgp${major}_$suffix'};
      if (exported.length != expected.length ||
          !exported.containsAll(expected)) {
        throw StateError(
          '$name PostgreSQL $major exports $exported; expected $expected.',
        );
      }
      sizes['$major'] = await library.length();
      symbols['$major'] = exported.toList()..sort();
    }
    report[name] = {'bytes': sizes, 'symbols': symbols};
    stdout.writeln(
      '$name: ${sizes.values.fold(0, (a, b) => a + b)} native bytes; exports verified.',
    );
  }

  final source = File('${fixtures.path}/check.dart');
  final sql = r'''
import 'package:postgresql_parser/postgresql_parser.dart';
void main() {
  for (final version in PostgresParser.supportedVersions) {
    final parser = PostgresParser(version: version);
    if ((parser.parse('SELECT 1;').tree['stmts'] as List).length != 1) throw StateError('SQL');
    try {
      parser.parse('SELECT FROM;');
      throw StateError('Invalid SQL accepted');
    } on PostgresParseException { /* Expected. */ }
    // PLPGSQL
  }
  print('OK');
}
''';
  final plpgsql = r'''
    if (parser.parsePlpgsql(r'DO $$ BEGIN NULL; END; $$;').tree.length != 1) {
      throw StateError('PL/pgSQL');
    }
    try {
      parser.parsePlpgsql(r'DO $$ BEGIN invalid syntax; END; $$;');
      throw StateError('Invalid PL/pgSQL accepted');
    } on PostgresParseException { /* Expected. */ }
''';
  for (final entry in {
    'sql_only': sql,
    'sql_and_plpgsql': sql.replaceFirst('// PLPGSQL', plpgsql),
    'unused':
        "import 'package:postgresql_parser/postgresql_parser.dart';\n"
        "void main() { print(PostgresParser.supportedVersions.length); }\n",
  }.entries) {
    stdout.writeln('Building ${entry.key}...');
    await source.writeAsString(entry.value);
    final destination = '${output.path}/${entry.key}';
    // Remove prior bundles so an omitted asset cannot survive from an old run.
    final directory = Directory(destination);
    if (directory.existsSync()) await directory.delete(recursive: true);
    await run(Platform.resolvedExecutable, [
      'build',
      'cli',
      '--target=${source.path}',
      '--output=$destination',
    ], cliRoot.path);
    final bundle = Directory('$destination/bundle');
    final execution = await run('${bundle.path}/bin/check', [], cliRoot.path);
    if (execution.stdout.toString().trim() !=
        (entry.key == 'unused' ? '${versions.length}' : 'OK')) {
      throw StateError('${entry.key} did not execute successfully.');
    }
    await inspect(entry.key, bundle, {
      if (entry.key != 'unused') ...['parse', 'free_response'],
      if (entry.key == 'sql_and_plpgsql') 'parse_plpgsql',
    });
  }

  stdout.writeln('Checking source/JIT execution and exports...');
  final jitLibraries = Directory('${output.path}/jit_libraries');
  if (jitLibraries.existsSync()) await jitLibraries.delete(recursive: true);
  await jitLibraries.create(recursive: true);
  // Dart can stage JIT assets in a temporary directory and remove them when
  // the process exits. Copy the libraries from the SDK's actual asset mapping
  // inside the running fixture, rather than inspecting a possibly stale lib/.
  final jit = sql
      .replaceFirst('// PLPGSQL', plpgsql)
      .replaceFirst('void main() {', 'void main(List<String> args) {')
      .replaceFirst("  print('OK');", r'''
  final mapping = jsonDecode(
    File(args[0]).readAsLinesSync()
        .where((line) => !line.trimLeft().startsWith('#'))
        .join('\n'),
  ) as Map;
  for (final target in (mapping['native-assets'] as Map).values) {
    for (final asset in (target as Map).entries) {
      if (!(asset.key as String).startsWith('package:postgresql_parser/')) continue;
      final location = asset.value as List;
      if (location.length != 2 || location[0] != 'absolute') {
        throw StateError('Unexpected JIT asset location: $location');
      }
      final library = File(location[1] as String);
      library.copySync('${args[1]}/${library.uri.pathSegments.last}');
    }
  }
  print('OK');''');
  await source.writeAsString("import 'dart:convert';\nimport 'dart:io';\n$jit");
  await run(Platform.resolvedExecutable, [
    'run',
    source.path,
    '${root.path}/.dart_tool/native_assets.yaml',
    jitLibraries.path,
  ], cliRoot.path);
  await inspect('jit', jitLibraries, {
    'parse',
    'parse_plpgsql',
    'free_response',
  });

  stdout.writeln('Building serverpod_sql_check...');
  // Use the same workspace/cache as the fixtures, with the real CLI target.
  final cliOutput = '${output.path}/cli';
  if (Directory(cliOutput).existsSync())
    await Directory(cliOutput).delete(recursive: true);
  await run(Platform.resolvedExecutable, [
    'build',
    'cli',
    '--target=bin/serverpod_sql_check.dart',
    '--output=$cliOutput',
  ], cliRoot.path);
  final cliBundle = Directory('$cliOutput/bundle');
  final executable = '${cliBundle.path}/bin/serverpod_sql_check';
  final query = File('${output.path}/valid.sql');
  await query.writeAsString('SELECT 1; DO \$\$ BEGIN NULL; END; \$\$;');
  for (final major in versions) {
    await run(executable, [query.path, '--postgres-version=$major'], root.path);
  }
  await query.writeAsString('SELECT FROM;');
  await run(executable, [query.path], root.path, expectedExit: 1);
  await inspect('cli', cliBundle, {'parse', 'parse_plpgsql', 'free_response'});
  final reportFile = File('${output.path}/report.json');
  await reportFile.writeAsString(
    '${const JsonEncoder.withIndent('  ').convert(report)}\n',
  );
  stdout.writeln('Native linking checks passed. Report: ${reportFile.path}');
}
