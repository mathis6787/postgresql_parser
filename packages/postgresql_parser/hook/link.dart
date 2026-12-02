import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';
import 'package:postgresql_parser/src/native/native_library.dart';
import 'package:postgresql_parser/src/native/record_use_mapping.dart';
import 'package:record_use/record_use.dart';

void main(List<String> args) async {
  await link(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    for (final version in postgresVersions(
      input.packageRoot,
      output.dependencies.add,
    )) {
      final mapping = recordUseMappings[version];
      if (mapping == null) {
        throw BuildError(
          message:
              'Missing PostgreSQL $version record-use mapping. Regenerate with tool/ffigen.dart.',
        );
      }
      final assetId = 'package:postgresql_parser/src/native/pg$version.dart';
      final uses = input.recordedUses;
      // Without compiler usage information, retain every bridge entry point.
      // TODO: Revisit whether this fallback is conservative enough: it assumes
      // the generated mapping covers every required native entry point. We are
      // not certain this is the best policy for all future native changes.
      // The documented alternative passes null to symbolsToKeep when uses are
      // absent, preserving all symbols instead of selecting bridge roots:
      // https://dart.dev/tools/hooks#create-link-hook
      // An empty list with usage information intentionally omits the library.
      final symbols = uses == null
          ? mapping.values
          : uses.calls.keys
                .whereType<Method>()
                .where((method) => method.library.uri == assetId)
                .map(
                  (method) =>
                      mapping[method.name] ??
                      (throw BuildError(
                        message: 'Unknown native method: $method',
                      )),
                );
      final library = parserLibrary(
        input.packageRoot,
        input.config.code.targetOS,
        version,
        output.dependencies.add,
      );
      await library.link(
        input: input,
        output: output,
        linkerOptions: LinkerOptions.treeshake(symbolsToKeep: symbols),
      );
    }
  });
}
