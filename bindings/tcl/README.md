# tile57 for Tcl

The commands `tile57::` open charts, draw them, and tell what is at a place. The
binding is Zig code for the [ztcl](https://beetlebug.org/ztcl/) interpreter, so
`tclsh` cannot load it: a program has the interpreter and the binding in it.

**Your first chart:** [Use the bindings](../../docs/docs/guides/bindings.md#tcl)
goes from an empty folder to a picture, with the script and the small program of
[`examples/first-chart`](examples/first-chart/).

```tcl
set chart [tile57::chart open -bytes [tile57::bake chart US5MD1MC.000]]
set png [$chart png -at {-76.48 38.974} -zoom 15 -size {800 600} -mariner {scheme night}]
set found [$chart query -at {-76.4725278 38.9471111} -zoom 16]
$chart close
```

The top of [`src/tile57.tcl`](src/tile57.tcl) lists each command, and
[`src/binding.zig`](src/binding.zig) has the errors: the code is `{TILE57 KIND}`.

## Use it in your program

The package gives the modules `tile57_tcl` and `tile57`. Your program adds its own
ztcl, so that the two have one interpreter:
[`build.zig`](examples/first-chart/build.zig) of the example shows it. Call
`register` one time for each interpreter, and `unregister` before you free it.

## Tests

At the top of the checkout:

```sh
zig build test-tcl
```
