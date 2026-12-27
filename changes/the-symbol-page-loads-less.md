<!-- area: App -->
- **The page of the symbology app loads 1 MB less.** `ztk.wasm` goes from 5.7 to 4.7 MB compressed. The build for a browser leaves out the parts of ztcl and ztk that the app does not use, as the build for a desktop does.
