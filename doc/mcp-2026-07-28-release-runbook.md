# MCP 2026-07-28 Day-0 Release Runbook

Use this checklist with an exact, reviewed MCP `2026-07-28` Core commit. Stable
Dart publication may proceed before every upstream project publishes a final
artifact, but it must never follow an unpinned branch.

The final Core tag resolves to
`5f5440bb26a62e2cf3440b92da5a667efa03b267`. That immutable commit is the
reviewed Core input for the coordinated GA release.

## Branch policy

- [PR #306](https://github.com/leehack/mcp_dart/pull/306) merged the MCP
  2026-07-28 implementation line into `main`. Prepare prereleases and the
  eventual stable release on focused branches cut from the latest `main`.
- Keep `dev/2026-07-28-rc` as a read-only archive. Published
  `mcp_dart 2.3.0-dev.0`, `2.3.0-dev.1`, and matching CLI prereleases contain
  documentation URLs for that branch; deleting it would break their metadata.
- The normal `Run MCP 2026-07-28 Interop` schedule now runs from `main`; the
  temporary default-branch monitor and `dev/2026-07-28` branch are retired.
- Before release day, confirm the `RELEASE_PAT` repository secret is valid and
  can push tags. The release workflow uses it so tag pushes start the separate
  pub.dev publish and CLI-binary workflows; a tag pushed with the default
  `GITHUB_TOKEN` would not start those workflows.
- Every pub.dev publication requires the exact release commit to carry the
  `mcp_dart/release/<package>` success status. Only `Create Release` writes
  that status, after latest-`main`, exact-SHA CI, metadata, and publish dry-run
  checks. New tags remain
  `pending` until their PAT-backed push succeeds, and a failed push records
  `failure`. A manually pushed stable or prerelease tag therefore cannot
  bypass the release workflow. CLI binaries additionally require that exact
  authorization and an already-created GitHub release with matching stable or
  prerelease classification; the asset job cannot create a release itself.

## Completed prerelease rehearsal

The coordinated `dev.2` rehearsal completed on 2026-07-15. SDK tag
[`v2.3.0-dev.2`](https://github.com/leehack/mcp_dart/releases/tag/v2.3.0-dev.2)
and CLI tag
[`mcp_dart_cli-v0.2.0-dev.2`](https://github.com/leehack/mcp_dart/releases/tag/mcp_dart_cli-v0.2.0-dev.2)
both resolve to validated commit
`c961c33a8151d32ae605d239124c19657797b0a0`. Both packages were published to
pub.dev with 160/160 scores, and the CLI release contains Linux x64, macOS x64,
macOS arm64, and Windows x64 binaries. Package metadata and README links use
the immutable prerelease tags so they remain valid after source branches are
removed.

Do not dispatch either `dev.2` release again from a newer commit. The release
workflow intentionally rejects an existing tag that does not identify the
selected source commit.

The prerelease is a public workflow rehearsal and interoperability preview. It
does not replace review of the exact inputs selected for a stable release.

## 1. Freeze the reviewed inputs

1. Record the exact Core commit SHA used for the release and note whether
   upstream has attached a final tag.
2. Diff any candidate Core SHA against
   `tool/testing/mcp_2026_07_28_spec_ref.txt`. Update the pin only after the
   candidate's schemas, examples, normative prose, and wire contracts are
   reviewed. Keep the existing reviewed pin when no newer usable artifact is
   available.
3. Record the exact experimental Tasks extension commit SHA, then diff it
   against `tool/testing/mcp_2026_07_28_tasks_spec_ref.txt`. Review
   `specification/draft/tasks.md`, `seps/2663-tasks-extension.md`, and
   `schema/draft/schema.json`. The upstream repository describes Tasks as
   experimental and not an official extension, and it has no independent
   release that the stable Core SDK must wait for. Audit the actual pinned
   checkout contents and their wire contracts; a successful fetch or matching
   commit ID alone is not evidence that the extension is implemented.
4. Review every schema, example, conformance, and normative prose change in
   the Core range and the pinned Tasks checkout; do not rely only on generated
   schema diffs.
5. Keep the experimental Tasks differences explicit:
   - failed-state prose describes a JSON-RPC error shape, the schema accepts a
     generic JSON object, and the SDK exposes `JsonRpcErrorData`;
   - `ttlMs` and `pollIntervalMs` are integer milliseconds in prose, JSON
     numbers in the schema, and mathematically integral `int` values in Dart;
   - the extension draft names `-32003` for
     `MissingRequiredClientCapability`, while Core and the SDK use `-32021`;
   - neither the official conformance package nor a checked-in cross-SDK
     fixture covers Tasks.
   Do not present Tasks as stable, official, or cross-SDK verified. These
   acknowledged experimental differences do not block a stable Core release.
6. Confirm the manifest `MissingRequiredClientCapability` code remains aligned
   with both the pinned Core contract and the SDK implementation.
7. Keep the reviewed Core's server-initiated subscription-termination
   ambiguity
   documented. The SDK sends cancellation before the terminal completion or
   error response on stdio and sends the terminal response only on Streamable
   HTTP. Preserve the transport-specific regressions; set
   `subscriptionTermination.finalTextsAgree` only if later upstream texts
   actually agree.
8. Update the Core or Tasks pin only when its reviewed SHA changes, and keep
   the manifest refs exactly synchronized with the files under `tool/testing/`.
9. Keep final-review fields in
   `tool/release/mcp_2026_07_28_release_metadata.json` truthful. They record
   upstream publication and review status but do not block stable publication.
   The separately enforced Tasks review fields remain required.
10. Pin the latest compatible official conformance package and published
    TypeScript and Python SDK fixtures that pass locally in both supported
    directions. A prerelease fixture is acceptable when it is the latest
    compatible published artifact.
11. Sweep every release-facing surface, including `README.md`, `llms.txt`,
   `CHANGELOG.md`, `example/example.md`, `doc/`, the CLI README/changelog/docs,
   generated templates, package metadata, and public API examples. Remove
   package-prerelease claims, keep upstream maturity facts accurate, and keep
   known peer/referee gaps explicit.
12. Confirm the conformance runner defaults, frozen requirement revisions, SDK
   fixture pins, spec paths, and document/example inventories all point at the
   same reviewed release inputs.

The release is blocked if an input is not immutable, its checked-in metadata
does not match its tests, the pinned Core or Tasks audits are incomplete, or a
required conformance/interoperability suite has an unexplained failure. The
absence of a newer final upstream artifact is not itself a blocker.

## 2. Run the release gate

From the repository root:

```bash
dart pub get
dart pub get --no-precompile -C packages/mcp_dart_cli
dart pub get --no-precompile -C example/anthropic-client
dart pub get --no-precompile -C example/fetch-server
dart pub get --no-precompile -C example/gemini-client
dart pub get --no-precompile -C example/jaspr-client
flutter pub get --no-precompile -C example/flutter_http_client
dart format --output=none --set-exit-if-changed .
dart analyze
dart test
dart tool/validate_release_metadata.dart --package mcp_dart
# For a selected CLI release, also run:
# dart tool/validate_release_metadata.dart --package mcp_dart_cli
SPEC_REF="$(tr -d '[:space:]' < tool/testing/mcp_2026_07_28_spec_ref.txt)"
git clone --filter=blob:none --no-checkout \
  https://github.com/modelcontextprotocol/modelcontextprotocol.git \
  .dart_tool/mcp-spec
git -C .dart_tool/mcp-spec fetch --depth=1 origin "$SPEC_REF"
git -C .dart_tool/mcp-spec checkout --detach FETCH_HEAD
dart run tool/spec_example_audit.dart \
  .dart_tool/mcp-spec/schema/2026-07-28/examples
dart run tool/spec_document_inventory_audit.dart \
  .dart_tool/mcp-spec/docs/specification/2026-07-28
TASKS_SPEC_REF="$(tr -d '[:space:]' \
  < tool/testing/mcp_2026_07_28_tasks_spec_ref.txt)"
git clone --filter=blob:none --no-checkout \
  https://github.com/modelcontextprotocol/ext-tasks.git \
  .dart_tool/mcp-ext-tasks
git -C .dart_tool/mcp-ext-tasks fetch --depth=1 origin "$TASKS_SPEC_REF"
git -C .dart_tool/mcp-ext-tasks checkout --detach FETCH_HEAD
dart run tool/testing/audit_tasks_extension.dart \
  .dart_tool/mcp-ext-tasks
JSON_SCHEMA_SUITE_REF="$(tr -d '[:space:]' \
  < tool/testing/json_schema_test_suite_ref.txt)"
git clone --filter=blob:none --no-checkout \
  https://github.com/json-schema-org/JSON-Schema-Test-Suite.git \
  .dart_tool/json-schema-test-suite
git -C .dart_tool/json-schema-test-suite fetch --depth=1 \
  origin "$JSON_SCHEMA_SUITE_REF"
git -C .dart_tool/json-schema-test-suite checkout --detach FETCH_HEAD
dart run tool/testing/run_json_schema_2020_12_suite.dart \
  .dart_tool/json-schema-test-suite/tests/draft2020-12
dart run tool/testing/run_json_schema_draft7_suite.dart \
  .dart_tool/json-schema-test-suite/tests/draft7
dart run tool/testing/run_json_schema_draft7_format_suite.dart \
  .dart_tool/json-schema-test-suite/tests/draft7/optional/format
dart run test/conformance/run_2025_server_conformance.dart \
  --timeout-seconds 90
CONFORMANCE_VERSION=0.2.0-alpha.11 # Exact version reviewed and used by CI.
npx -y "@modelcontextprotocol/conformance@$CONFORMANCE_VERSION" client \
  --command "dart run test/conformance/mcp_2026_07_28_client.dart" \
  --requirements 2025-11-25 --verbose
dart run test/conformance/run_2026_07_28_server_conformance.dart \
  --timeout-seconds 90
dart run test/conformance/run_2026_07_28_client_conformance.dart \
  --timeout-seconds 90
cd test/interop/ts_2026_07_28 && npm ci && cd ../../..
dart run tool/testing/run_ts_2026_07_28_interop.dart \
  --direction=dart-to-ts
dart run tool/testing/run_ts_2026_07_28_interop.dart \
  --direction=ts-to-dart
python3 -m venv .dart_tool/python-2026-interop
.dart_tool/python-2026-interop/bin/python -m pip install \
  -r test/interop/python_2026_07_28/requirements.txt
MCP_PYTHON=.dart_tool/python-2026-interop/bin/python \
  dart run tool/testing/run_python_2026_07_28_interop.dart \
  --direction=dart-to-python
MCP_PYTHON=.dart_tool/python-2026-interop/bin/python \
  dart run tool/testing/run_python_2026_07_28_interop.dart \
  --direction=python-to-dart
dart run tool/testing/run_browser_2026_07_28_interop.dart
dart run tool/testing/run_flutter_web_example_e2e.dart
dart pub publish --dry-run
```

Resolve every standalone package before the repository-wide format check so
the formatter uses each package's language version and configuration. In
particular, formatting the Flutter example without resolving its
`flutter_lints` include can report false drift.

Run the schema and document audits against the final, versioned paths in the
exact pinned Core checkout. The recorded commit SHA keeps those release
artifacts immutable.

For a single-package follow-up release, skip the other package's metadata
command above. Its published version and compatible dependency constraints
remain unchanged; the release-prep workflow makes the same selection from the
version diff. Still run that package's normal analysis and tests.

Also run the nested example and CLI validation already enforced by CI. Require
the Dart 3.4 minimum-SDK lane and the `dart_apitool` comparison against the
immediately preceding stable SDK to pass. Retain the published `mcp_dart
2.2.2` lane and compile fixtures while that compatibility promise remains in
force. Review any ignored requiredness diagnostics instead of treating the
compatibility tool configuration as blanket approval. The release PR must have
all required checks green and no unresolved review thread.

## 3. Prepare stable SDK metadata

On the final release-prep commit:

- Set the root package version to the selected stable SDK version (`2.4.3` for
  the current follow-up release).
- Restore root `documentation` and all user-facing repository links to `main`.
- Replace older dependency snippets in the README, getting-started,
  quick-reference, and current release docs with `mcp_dart: ^2.4.3`. Preserve
  version-specific historical migration guides.
- Keep the durable `2026-07-28` document, fixture, command, and workflow names;
  update maturity wording only when it matches the reviewed upstream input.
- Keep `stableProtocolVersion` and `defaultProtocolVersion` at the
  `2026-07-28` constant, and keep `latestInitializationProtocolVersion` and
  `legacyProtocolVersions.first` at `2025-11-25`. Run the profile regression
  tests to prove `McpProtocol.legacy` never sends a stateless version through
  `initialize`.
- Preserve the mcp_dart 2.2 values of deprecated `latestProtocolVersion` and
  `supportedProtocolVersions`. Keep the former aliased to
  `latestInitializationProtocolVersion` and the latter to
  `legacyProtocolVersions`; promote `allSupportedProtocolVersions`, not either
  compatibility alias, to the final version.
- Stop presenting `previewProtocolVersion` as the preferred public name. Keep
  it only as a deprecated alias of `stableProtocolVersion` for prerelease
  adopters, and update examples to use the stable/default constants.
- Move the relevant root changelog entries under `## 2.4.3` and remove wording
  that presents the stable package itself as a preview. Keep upstream
  release-candidate facts explicit while they remain true.
- Keep migration and compatibility notes explicit: `McpProtocol.stable`
  selects the current stable protocol while legacy profiles remain opt-in.
  Re-read the 2.2-to-2.3 migration guide against the final package metadata and
  link it from the tagged README and changelog.
- Run `dart pub publish --dry-run` again from a clean checkout of the exact
  release commit. Do not create the release tag until this succeeds.
- Run the shared metadata validator with `--package mcp_dart --tag v2.4.3`.
  It must require substantive notes under the exact `## 2.4.3` changelog
  heading, exact reviewed input versions and pins, and verify that the default
  protocol is `2026-07-28` while the initialization and deprecated compatibility
  aliases remain at `2025-11-25`.
- Verify the tag-triggered publish workflow rejects an SDK or CLI tag whose
  version does not match the selected package `pubspec.yaml`. The release
  workflow derives its candidate tag from that same package version.
- Verify the release workflow finds successful push runs from the exact
  `.github/workflows/test_core.yml` and `.github/workflows/test_cli.yml` files
  for the stable release commit. SDK releases additionally require
  `.github/workflows/interop_2026_07_28.yml`. Display-name matches from another
  workflow do not satisfy the gate, and a missing or unsuccessful run blocks
  any release tag.
- Verify `Create Release` runs repository code and its publish dry run in the
  read-only validation job. Its minimal write job must write
  `mcp_dart/release/mcp_dart` only after the existing tag is verified or the
  new tag push succeeds. The tag-triggered workflow must wait for and require
  that exact-commit status, then repeat the exact-SHA CI lookup before
  requesting pub.dev OIDC.

Create one release prep PR targeting `main`, apply the `release-prep` label,
and merge it only after this commit passes the complete gate. Increasing the
SDK version selects the SDK, increasing the CLI version selects the CLI, and
increasing both selects a coordinated release. Versions with a prerelease
suffix select the dev channel; versions without one select stable. A
coordinated prep cannot mix channels.

## 4. Publish and verify `mcp_dart`

1. Squash-merge or merge the labeled release prep PR in one `main` update.
   `Release Merged Prep` verifies the exact push against the merged PR and its
   pre-merge label, then waits for required push CI on that commit before
   invoking `Create Release` for `mcp_dart`. Every new tag requires the latest
   `main` commit. A retry may
   reuse an existing tag only when that tag resolves to the exact original
   release commit; the workflow never moves it. Manual dispatch is a recovery
   path only.
2. Verify tag `v2.4.3`, the GitHub release, and the `Publish to pub.dev` workflow.
   If GitHub release creation fails after the tag was pushed, use **Re-run all
   jobs** on the original failed `Create Release` run so the workflow retains
   the original release commit. Do not start a fresh dispatch after `main`
   advances; it will correctly reject an existing tag that resolves to a
   different commit. If publication fails after the tag was pushed, rerun the
   failed tag-triggered `Publish to pub.dev` workflow; reusing a tag does not
   emit another push event.
3. Confirm pub.dev shows version `2.4.3`, immutable `v2.4.3` documentation
   links, and a successful package analysis. Checked-in links on `main` remain
   pointed at `main`.
4. Create a clean temporary Dart project, resolve `mcp_dart: ^2.4.3`, and run a
   minimal MCP 2026-07-28 client/server smoke test using only the published
   package. For this release, verify that all three agent skills are included
   in the published archive and can be installed with `dart run skills@ get`.
   Retain public stdio client, stdio server, and IO stream smoke coverage for
   the incoming-message limits introduced in 2.4.2.
   Confirm the published package earns 160/160 under the current Pana.

Do not start a selected CLI release until the published SDK dependency resolves
publicly.

## 5. Prepare and publish `mcp_dart_cli`

Skip this section for the SDK-only 2.4.3 release. The already-published CLI
remains 0.2.1 and its `^2.4.2` SDK constraint accepts 2.4.3.

- Set the CLI version and `packageVersion` constant to `0.2.0`, and set
  `generatedSdkConstraint` to `^2.3.0`.
- Set its SDK dependency to `mcp_dart: ^2.3.0`.
- Restore CLI homepage/documentation links to `main` and update templates and
  dependency snippets that still name prerelease SDK versions.
- Move CLI changelog entries under `## 0.2.0`.
- Run the shared metadata validator with `--package mcp_dart_cli --tag
  mcp_dart_cli-v0.2.0`; it also requires substantive notes under the exact
  `## 0.2.0` heading and verifies `packageVersion`, the generated SDK
  constraint, the SDK dependency, tagged template URL, and stable metadata.
- Validate against pub.dev rather than the monorepo override:

```bash
dart run tool/validate_cli_publish.dart --published-sdk
dart pub global activate pana
cd packages/mcp_dart_cli
dart pub global run pana --no-warning --exit-code-threshold 0
```

When the same prep PR selects both packages, the automation waits until the
selected `mcp_dart` version is visible on pub.dev and then invokes `Create
Release` for the CLI. For a CLI-only prep, it invokes the CLI release directly.
Verify the
`mcp_dart_cli-v0.2.0` publish and the standalone binary workflow and release
assets for every supported platform. If the binary workflow must be dispatched
manually, supply the release tag; both build and asset jobs verify and check out
that exact tag before attaching files.
The standalone build matrix removes the monorepo override and verifies the
declared minimum hosted SDK before compiling each platform binary. `Create
Release` and the tag-triggered publish workflow each repeat that override-free
resolution from a clean candidate, then run the non-interop CLI tests,
analysis, compilation, and smoke test. All three gates therefore exercise the
already-published minimum SDK rather than the monorepo checkout or a newer
compatible 2.3.x release.

## 6. Public day-0 verification

- For an SDK release, resolve the new `mcp_dart` version from pub.dev in a
  clean environment and repeat the public-package Core, compatibility, and
  affected transport smoke tests.
- When the CLI is selected, activate `mcp_dart_cli 0.2.0` from pub.dev in a
  clean environment.
- Generate a project and run its tests. Verify stdio with `mcp_dart inspect`
  from the generated directory. Then start Streamable HTTP with
  `mcp_dart serve --transport http --host 127.0.0.1 --port 3000` and inspect
  `http://localhost:3000/mcp` from a separate process.
- After the official MCP Inspector V2 is published for MCP `2026-07-28`, record
  its exact version and use it to inspect the generated server over both stdio
  and Streamable HTTP. Verify discovery plus tool listing and invocation. The
  classic Inspector V1 `1.0.0` does not count as new-spec interoperability
  evidence.
- Recheck GitHub release links, pub.dev documentation links, installer asset
  resolution, and both stable package versions.
- Confirm the normal `main` interop schedule is active and there is no duplicate
  temporary monitor.

If any public verification fails, stop promotion, document the exact affected
surface, and prepare a patch release. Never move or recreate an already
published tag.
