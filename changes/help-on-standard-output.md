<!-- area: Fixes -->
- **`tile57 help` and `tile57 version` write to standard output.** They wrote to the error stream, so a pipe such as `tile57 help | grep bake` got no line, and `$(tile57 version)` was empty. Now a pipe gets the text, and the message of an error stays on the error stream.
