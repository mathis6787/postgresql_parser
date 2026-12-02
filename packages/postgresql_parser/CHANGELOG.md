# Changelog

## 0.2.0

- Require Dart 3.14.0 or newer.
- Update code_assets to 2.2.0, native_toolchain_c to 0.19.6 and test to 1.33.0.
- Generate FFI bindings and recorded-use mappings with ffigen 23.
- Tree-shake native libraries with build/link hooks and ffigen-generated record-use mappings.
- Retain bridge entry points when compiler usage information is unavailable.

## 0.1.0

- Parse SQL and complete PL/pgSQL definitions with PostgreSQL 16, 17 and 18 grammars.
- Expose the upstream JSON trees and versioned parse errors without executing SQL.
- Build pinned libpg_query sources on macOS and Linux through Dart build hooks.
- Generate and commit version-specific FFI bindings with ffigen.

