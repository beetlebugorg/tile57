<!-- area: Fixes -->
- **The build stops with a Zig other than 0.17.1, and names both versions.** Before, `build.zig.zon` asked for 0.17.0 at least, while the docs and the checks use 0.17.1. A project with tile57 as a package builds it with its own Zig.
