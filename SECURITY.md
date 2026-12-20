# Security

tile57 reads chart and tile files that can come from a source that you do not trust. A fault in a reader of these files is a security problem.

## Scope

These parts of tile57 are in scope:

- The readers of untrusted chart and tile input: S-57 and ISO 8211, S-101, ZIP, PMTiles, MVT, MLT, MBTiles, BSB/KAP, and PNG.
- The C API (`include/tile57.h`), the Zig API, the Go binding, and the WebAssembly build.

## Report a vulnerability

Send a private report through the GitHub **Security** tab of [beetlebugorg/tile57](https://github.com/beetlebugorg/tile57/security/advisories/new). Do not file a public issue.

Include these items:

- The smallest file that shows the problem, or the steps to make it.
- The line of `tile57 version`, or the commit of your build, and the system.
- The exact command line or API call.
- What happened, and what you expected.
