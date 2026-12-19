# Errors and lifecycle

This page gives the rules that the other pages of the Zig API use: how a call reports a failure, how long a handle lives, which thread can call it, and how to free bytes.

## Errors

The Zig API uses error unions. A call that can fail gives `!T`. Use `try`, or `catch` to handle the error. The Zig API has no status codes: the `tile57_status` and the `tile57_error` of the [C API](../c-api.md) map these errors. A call that finds nothing does not fail. It gives an empty value or `null`.

```zig
var chart = tile57.Chart.openPmtilesPath(io, "US5MD1MC.pmtiles") catch |err| {
    std.log.err("open failed: {s}", .{@errorName(err)});
    return err;
};
defer chart.deinit();
```

## Lifetime and threading

> [!WARNING]
> A handle has no lock. Do not call one handle from two threads at the same time.

- A handle must stay open while another handle borrows it. The compositor borrows its charts: their mapped readers and their decoded coverage. Call `deinit` on the compositor before the charts.
- A chart that you open from a path maps its file. The file must stay in place while the chart is open.
- Release a `Chart` with `chart.deinit()`, and a `ComposeSource` with `src.deinit()`.

## Warmup and free

```zig
tile57.warmup();
tile57.freeBytes(bytes);
```

`tile57.warmup` fills the global read-only tables of the process: the feature catalogue and the table of complex line styles. Call it one time on the main thread before you open or bake charts from worker threads. More calls have no effect.

`tile57.freeBytes` releases a buffer that the engine gives, such as a tile, a style JSON, or PNG bytes.

## Version

`tile57.version` is the version of the package. It is the same as the version of `build.zig.zon` and of `tile57_version()`. The version is below 1.0, and the API can change.
