import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Constant shortcuts must preserve SQL coverage, origins, and parameter keys.
void constSqlFastPathTests(
  Directory Function() fixture,
  Future<ProcessResult> Function(Directory, List<String>) run,
) {
  Future<ProcessResult> check(String source) {
    expect(
      parseString(content: source, throwIfDiagnostics: false).errors,
      isEmpty,
      reason: 'The fixture must be syntactically valid Dart:\n$source',
    );
    final file = File(p.join(fixture().path, 'endpoint.dart'));
    file.writeAsStringSync(source);
    return run(fixture(), ['--root=${fixture().path}', '--verbose', file.path]);
  }

  void sqlResult(
    ProcessResult result, {
    required int count,
    int failures = 0,
    int skipped = 0,
  }) {
    final output = '${result.stdout}\n${result.stderr}';
    expect(result.exitCode, failures == 0 ? 0 : 1, reason: output);
    expect(
      result.stdout,
      contains(
        'Checked $count SQL variants; $failures failed; '
        '$skipped dynamic queries/templates skipped.',
      ),
      reason: output,
    );
  }

  void bindingResult(ProcessResult result, {int failures = 0}) {
    expect(
      result.stdout,
      contains(
        'Checked 1 named parameter sets; $failures missing bindings; '
        '0 binding checks skipped.',
      ),
      reason: '${result.stdout}\n${result.stderr}',
    );
  }

  group('constant SQL references', () {
    test(
      'local const aliases retain fixed keys after unrelated flow',
      () async {
        final result = await check(r'''
void example(dynamic session, List<dynamic> rows, dynamic value) {
  const statement = 'SELECT ' '@id;';
  const alias = (statement);
  for (final row in rows) consume(row);
  session.db.unsafeQuery(alias, parameters: QueryParameters.named({'id': value}));
}
''');
        sqlResult(result, count: 2);
        bindingResult(result);
      },
    );

    test(
      'invalid const aliases preserve the original literal location',
      () async {
        final result = await check(r'''
void example(dynamic session) {
  const statement = 'SELECT ' 'FROM;';
  const alias = (statement);
  session.db.unsafeQuery(alias);
}
''');
        sqlResult(result, count: 2, failures: 2);
        expect(result.stderr, contains('FAIL endpoint.dart:2:'));
      },
    );

    test('missing bindings remain errors for const aliases', () async {
      final result = await check(r'''
void example(dynamic session, dynamic value) {
  const statement = 'SELECT ' '@id;';
  session.db.unsafeQuery(statement, parameters: QueryParameters.named({'other': value}));
}
''');
      expect(result.exitCode, 1);
      expect(
        result.stdout,
        contains('Checked 2 SQL variants; 0 failed; 0 dynamic'),
      );
      bindingResult(result, failures: 1);
      expect(
        result.stderr,
        contains('missing named parameter binding for @id'),
      );
    });

    test('imported prefixed const aliases retain parameter keys', () async {
      File(p.join(fixture().path, 'queries.dart')).writeAsStringSync(r'''
const statement = 'SELECT ' '@id;';
const alias = statement;
''');
      final result = await check(r'''
import 'queries.dart' as q;
void example(dynamic session, dynamic value) {
  session.db.unsafeQuery(q.alias, parameters: QueryParameters.named({'id': value}));
}
''');
      sqlResult(result, count: 1);
      bindingResult(result);
    });

    test('static const fields retain their lexical class scope', () async {
      final result = await check(r'''
class Statements {
  static const statement = 'SELECT ' '@id;';
}
void example(dynamic session, dynamic value) {
  session.db.unsafeQuery(Statements.statement, parameters: QueryParameters.named({'id': value}));
}
''');
      sqlResult(result, count: 2);
      bindingResult(result);
    });

    test('a parameter shadowing a const does not inherit its SQL', () async {
      final result = await check(r'''
const statement = 'SELECT 1;';
void example(dynamic session, String statement) {
  session.db.unsafeQuery(statement);
}
''');
      sqlResult(result, count: 1, skipped: 1);
      expect(result.stdout, contains('SKIP endpoint.dart:'));
    });

    test('non-const final aliases retain normal extraction', () async {
      final result = await check(r'''
void example(dynamic session, dynamic value) {
  const head = 'SELECT';
  final statement = head + ' @id;';
  final alias = statement;
  session.db.unsafeQuery(alias, parameters: QueryParameters.named({'id': value}));
}
''');
      sqlResult(result, count: 1);
      bindingResult(result);
    });

    test('mutable SQL still retains valid and invalid branches', () async {
      final result = await check(r'''
void example(dynamic session, bool flag) {
  const head = 'SELECT';
  var statement = head + ' 1;';
  if (flag) statement = head + ' FROM;';
  session.db.unsafeQuery(statement);
}
''');
      sqlResult(result, count: 2, failures: 1);
    });

    test('final collection aliases still observe later mutation', () async {
      final result = await check(r'''
void example(dynamic session) {
  final parts = ['SELECT', '1'];
  final alias = parts;
  alias[1] = 'FROM;';
  session.db.unsafeQuery(parts.join(' '));
}
''');
      sqlResult(result, count: 1, failures: 1);
    });
  });

  group('standalone interpolation coverage', () {
    for (final sink in ['file.writeAsString', 'log']) {
      test('SQL passed to $sink remains checked', () async {
        final result = await check('''
const head = 'SELECT';
const fragment = head + ' FROM;';
void example(dynamic session, dynamic file) {
  session.db.unsafeQuery('SELECT 1;');
  $sink('\$fragment');
}
''');
        sqlResult(result, count: 2, failures: 1);
      });
    }

    test('an interpolated SQL template needs no raw call', () async {
      final result = await check(r'''
const head = 'SELECT';
const tail = ' FROM;';
const sql = '$head$tail';
''');
      sqlResult(result, count: 1, failures: 1);
    });
  });
}
