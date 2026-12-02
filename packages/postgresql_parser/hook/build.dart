import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:postgresql_parser/src/native/native_library.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    for (final version in postgresVersions(
      input.packageRoot,
      output.dependencies.add,
    )) {
      final library = parserLibrary(
        input.packageRoot,
        input.config.code.targetOS,
        version,
        output.dependencies.add,
        standalone: !input.config.linkingEnabled,
      );
      await library.build(input: input, output: output);
    }
  });
}
