# Legacy TypeScript interoperability fixtures

These private fixtures exercise the initialization-era MCP SDK and published
filesystem server. They are test inputs, not dependencies of the published
Dart SDK or CLI. Keep their versions separate from the modern TypeScript
fixtures in `../ts_2026_07_28/`.

## Security overrides

The manifest pins these transitive security fixes:

- `@hono/node-server 2.1.8` addresses
  [GHSA-rmxm-3fg6-px4f](https://github.com/advisories/GHSA-rmxm-3fg6-px4f).
- `glob 15.0.14` includes fixes for
  [GHSA-3g3m-2fjr-6pw4](https://github.com/advisories/GHSA-3g3m-2fjr-6pw4),
  [GHSA-qxr8-q827-836c](https://github.com/advisories/GHSA-qxr8-q827-836c),
  [GHSA-hp5p-9wvv-f553](https://github.com/advisories/GHSA-hp5p-9wvv-f553),
  [GHSA-c2rc-mfgr-7g6v](https://github.com/advisories/GHSA-c2rc-mfgr-7g6v),
  [GHSA-ph72-6qx5-m2gq](https://github.com/advisories/GHSA-ph72-6qx5-m2gq),
  [GHSA-w4g8-mp59-hhc3](https://github.com/advisories/GHSA-w4g8-mp59-hhc3).
- `minimatch 11.0.26` satisfies glob's `^11.0.26` requirement and includes fixes for
  [GHSA-g3hv-75wg-m249](https://github.com/advisories/GHSA-g3hv-75wg-m249),
  [GHSA-c859-jr93-m5j4](https://github.com/advisories/GHSA-c859-jr93-m5j4),
  [GHSA-hqmv-qgp3-jx75](https://github.com/advisories/GHSA-hqmv-qgp3-jx75),
  [GHSA-p9q2-3w37-w9wr](https://github.com/advisories/GHSA-p9q2-3w37-w9wr),
  [GHSA-2mvf-44v5-7m6v](https://github.com/advisories/GHSA-2mvf-44v5-7m6v),
  [GHSA-49wm-jrhm-7jr8](https://github.com/advisories/GHSA-49wm-jrhm-7jr8).

The lockfile also resolves `hono 4.13.28` within the SDK's existing range for
Hono security fixes, including the mount-prefix middleware bypass described in
[GHSA-4m76-xfj5-7975](https://github.com/honojs/hono/security/advisories/GHSA-4m76-xfj5-7975).

Both TypeScript fixture lockfiles resolve `cross-spawn 7.1.2` within existing
dependency ranges to fix Windows batch-file command injection in
[GHSA-ghv9-86vm-4v8m](https://github.com/advisories/GHSA-ghv9-86vm-4v8m).

The minimatch pin satisfies ESLint 10.17.0's declared range (`^11.0.5`).
`@modelcontextprotocol/server-filesystem 2026.8.31` declares glob `^13.0.6`
and minimatch `^10.0.1`, so both overrides cross its declared major ranges.
These overrides are specific to
this Node 24 fixture; tests cover matching behavior, filesystem tool calls,
and lint file selection. Minimatch depends on the BlueOak-1.0.0-licensed
transitive package `@isaacs/nonrecursive-glob-match`.

Remove an override only after all affected parents resolve a fixed version
without it and the same compatibility checks pass. Do not silence audit
findings or weaken interoperability expectations to accommodate an update.

## Verification

From this directory:

```bash
npm ci
npm run build
npm run lint
npm run format:check
npm run test:dependency-compat
npm audit
```

From `packages/mcp_dart_cli/`, run the public CLI filesystem regressions with
missing fixtures treated as failures:

```bash
CI=true dart test test/e2e/cli_interop_e2e_test.dart --name filesystem
```

Also run the root Dart tests and the tagged legacy interoperability suites.
`npm audit` covers the resolved dependency graph; it is not proof that bundled
upstream source contains no vulnerable third-party code.
