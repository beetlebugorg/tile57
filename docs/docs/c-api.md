# Use the C API

The library `libtile57.a` has the whole engine behind a C ABI: the header [`include/tile57.h`](https://github.com/beetlebugorg/tile57/blob/main/include/tile57.h), with the prefix `tile57_`. The C API is a layer over the [Zig API](zig-api.md), and the two have the same shape: bake, then compose (or bake, then render).

The [API reference](https://beetlebug.org/tile57/reference/c-bake/) has each function. Choose the tab C of an entry for the C form. This page gives the rules that each function uses. [Use the C API in a C program](guides/c-program.md) builds a full program.

## Errors

Each call that can fail gives a `tile57_status`. `TILE57_OK` (0) is success, and each other value is a failure with a cause. The call also takes an optional `tile57_error *` as its last argument. Give NULL, or a struct that you own, such as a local variable. On a failure, the call fills the struct with the status and a message. The struct needs no free.

The results come back through out-arguments. An out-argument is always set on return: the result on `TILE57_OK`, and NULL or 0 on a failure. A call that finds nothing does not fail. It gives `TILE57_OK` with NULL or 0.

```c
typedef enum {
    TILE57_OK = 0,          /* success */
    TILE57_ERR_BADARG,      /* a NULL or out-of-range argument */
    TILE57_ERR_IO,          /* a file/directory could not be opened, read, or written */
    TILE57_ERR_PARSE,       /* malformed input (S-57 chart, PMTiles, partition, JSON) */
    TILE57_ERR_NOMEM,       /* an allocation failed */
    TILE57_ERR_UNSUPPORTED, /* valid but unusable input */
    TILE57_ERR_RENDER,      /* tile generation or rendering failed */
    TILE57_ERR_INTERNAL,    /* an unexpected engine failure */
} tile57_status;

const char *tile57_status_str(tile57_status status);

#define TILE57_ERROR_MSG_MAX 256
typedef struct {
    tile57_status status;
    char message[TILE57_ERROR_MSG_MAX];  /* NUL-terminated; "" when no detail */
} tile57_error;
```

```c
tile57_chart *chart = NULL;
tile57_error err;
if (tile57_chart_open("out/US5MD1MC/US5MD1MC.pmtiles", &chart, &err) != TILE57_OK) {
    fprintf(stderr, "open failed: %s\n", err.message);
}
```

[`tile57_status_str`](https://beetlebug.org/tile57/reference/tile57_status_str/) gives a static text for a status.

## Lifetime and threading

> [!WARNING]
> A handle has no lock. Do not call one handle from two threads at the same time. Different handles are independent.

- A handle must stay open while another handle borrows it. A compositor borrows its charts, so close the compositor first, then the charts.
- While a compositor serves, do not call its charts from other threads.
- A chart that you open from a path maps its file. The file must stay in place while the chart is open.
- A call copies its input bytes. You can free them after the call.
- A call that gives bytes allocates `*out`. Free it with `tile57_free`.

## Warmup and free

```c
void tile57_warmup(void);
void tile57_free(void *ptr);
```

[`tile57_warmup`](https://beetlebug.org/tile57/reference/tile57_warmup/) fills the global read-only tables of the process: the S-100 feature catalogue and the table of complex line styles. The first open or bake does it too, and a second thread waits for it. Call it only to have this wait at the start of the program. More calls have no effect.

[`tile57_free`](https://beetlebug.org/tile57/reference/tile57_free/) releases each buffer that the engine gives: a tile, a style, an array of SCAMIN values, or colour tables. Each buffer has its length before its first byte, so the pointer is enough.

## The diagnostics header

[`include/tile57_diag.h`](https://github.com/beetlebugorg/tile57/blob/main/include/tile57_diag.h) has the self-tests of the embedded Lua and of the S-101 framework (`tile57_diag_*`). They are for the development of the engine, and they are not part of the API for a host.

## Versions

[`tile57_version`](https://beetlebug.org/tile57/reference/tile57_version/) gives the version of the library. The macros `TILE57_VERSION_MAJOR`, `TILE57_VERSION_MINOR`, and `TILE57_VERSION_PATCH` give the version of the header. The version is below 1.0, and the ABI can change.
