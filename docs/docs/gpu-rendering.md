# GPU rendering

[Rendering](rendering.md) explains how tile57 draws a finished chart on the CPU. This page gives the other path: a GPU host that draws an S-52 chart at 60 frames per second. The engine gives the host the data that it needs, and no more.

## Summary

The engine portrays a full view into buffers that are ready to draw. The geometry is triangulated and in S-52 paint order. The buffers have ranges, and one pipeline draws each range. The engine also has these parts:

- The shaders that read the buffers.
- The uniform block that the shaders read with the buffers.
- The batcher, which turns the ranges into draw calls.

A host uploads the buffers one time. For each frame, it fills a uniform block from its camera, asks for the batch, and sends the draws. The host has no tessellator, no copy of the S-52 order rules, and no shader of its own.

## The parts of the engine

A GPU host must group its draws by pipeline, and a group changes the order of the calls. To make the order correct again, a host needs a tessellator and a copy of the paint rules: a second scene that can differ from the real one. For this reason, the engine has these parts:

| Part | Location | Reason |
|---|---|---|
| The buffers of vertices, quads, and ranges | `render/gpu.zig`, `tile57_gpu_scene` | Tessellation and paint order are S-52 rules. |
| The uniform block | `render/gpu.zig`, `tile57_gpu_uniforms` | It is the other half of the vertex contract. |
| The shaders | [`shaders/`](https://github.com/beetlebugorg/tile57/tree/main/shaders) | They read the layouts above. |
| The draw call of a range | `render/batch.zig`, `tile57_gpu_batch` | It reads `kind`, `prim`, `atlas`, and `pattern` of the range. |

The host keeps the parts that the engine cannot know: its device, its pipeline objects, its textures, its command encoder, and its swapchain. It also keeps the values of the uniform block for each frame, because they come from a camera that the engine does not see.

## The parts

### The buffers

`tile57_chart_gpu_scene` (or `tile57_compose_gpu_scene` for a full library) portrays a view into one scene. [GPU scenes](api/render.md#draw-ready-gpu-scenes-batched-buffers) gives each field of the structs.

The full view builds into one scene. For this reason, the labels can declutter across the view: a name cannot collide with itself over the edge of a tile.

### The uniform block

`tile57_gpu_uniforms` has 128 bytes. The host cannot change its layout: the shaders read this layout. A host with another layout gets wrong shading and no error.

```c
typedef struct {
    float mvp[16];       /* column-major world ([0,1] web-mercator) -> clip */
    float px_to_clip[2]; /* reference-px -> clip delta (the ox/oy channel)  */
    float size_scale;    /* density x mariner symbol size, on that channel  */
    float current_scale; /* the view's 1:N denominator, tested vs scamin    */
    uint32_t cat_mask;   /* bit per disp_cat; a 0 clears that category      */
    float wrap_x;        /* camera centre world-x (the antimeridian wrap)   */
    float rot_sin, rot_cos;
    float color[4];      /* SDF halo background; SDF fragment stage only    */
    float anchor_px[2];  /* pattern phase origin, framebuffer px            */
    float cell_px[2];    /* pattern cell period, framebuffer px             */
} tile57_gpu_uniforms;
```

The engine fills no field of this struct. Each field is a value of the host for a frame. Three fields change for each draw, and the batcher gives their values: `cat_mask` (soundings), `color` (label halos), and `cell_px` (patterns). Set the other fields one time for each frame, from the camera.

- `px_to_clip` and `size_scale` drive the second channel of each vertex (`ox` and `oy`), in screen space. The geometry moves with the chart. This channel keeps a symbol at a constant size on the screen while its anchor moves. For this reason, a zoom needs no new tessellation.
- `current_scale` and `cat_mask` are the visibility gates. `current_scale` is 591,845,119 × cos φ / 2^Z for a view at latitude φ and a zoom Z where the world is 256 × 2^Z reference pixels wide ([Scales and zoom levels](concepts/scales.md)). Without the latitude, objects go out of the view too early. The vertex shader tests them against the `scamin` and the `disp_cat` of each vertex. A scene with these values in it needs a new build for each zoom and for each change of a category.

### The shaders

[`shaders/`](https://github.com/beetlebugorg/tile57/tree/main/shaders) has the reference programs:

- `lookout.metal` for Metal, compiled at run time from the source.
- `vk/*.vert` and `vk/*.frag` in GLSL, with the compiled `vk/*.spv` for Vulkan and SDL_GPU. The Vulkan pipeline layout uses the set numbers of SDL_GPU (vertex UBO set 1, fragment sampler set 2, fragment UBO set 3), so one `.spv` set serves both backends.
- `lookout.hlsl` for HLSL.

There are four pipelines:

| Pipeline | Draws | Color |
|---|---|---|
| chart | Triangles of flat color. | From each vertex. |
| pattern | Area fills from the cell texture of a pattern. | From each vertex, with the cell. |
| sprite | Symbol quads. | From the sprite atlas. |
| SDF | Label glyphs, with the halo tiers. | From each vertex, with a halo of the `color` of the uniform block. |

A Zig program gets the shaders from the package with `dep.path("shaders/...")`. Another build reads them from the source tree. They are reference programs. A host with another shading language ports them, and keeps the layouts above.

### The batcher

The ranges come in paint order. For each range, a host must still select the pipeline, the atlas, and the values of the uniform block, and decide whether the range joins the draw before it. `tile57_gpu_batch` makes these decisions:

```c
size_t tile57_gpu_batch(const tile57_gpu_range *ranges, size_t range_count,
                        const tile57_gpu_batch_opts *opts,
                        tile57_gpu_draw *out, size_t out_cap);
```

It takes only the ranges, and no buffer of vertices, quads, or patterns. A host that keeps only its uploaded ranges does not need to keep a full scene. The batcher allocates no memory and uses no GPU.

```c
typedef struct {
    bool text_on;             /* mariner text switch                          */
    bool sound_on;            /* mariner soundings switch                     */
    bool exclude_opaque_tris; /* you draw those in your own depth pass first   */
    uint8_t atlas_have;       /* bit per tile57_gpu_atlas you uploaded         */
    float halo[4];            /* palette background, for SDF label halos       */
} tile57_gpu_batch_opts;

typedef struct {
    uint32_t first, count;
    uint8_t prim;         /* tile57_gpu_prim                                   */
    uint8_t pipeline;     /* tile57_gpu_pipeline: CHART/PATTERN/SPRITE/SDF     */
    uint8_t atlas;        /* tile57_gpu_atlas, AFTER the missing-tier fallback */
    uint8_t _pad;
    uint32_t pattern;     /* index into scene patterns, or NO_PATTERN          */
    uint32_t cat_mask_or; /* OR into the uniform's cat_mask                    */
    float color[4];       /* the uniform's color (halo on SDF draws)           */
} tile57_gpu_draw;
```

The size of `out`: `range_count` is always sufficient, because the batcher joins draws and never splits them. A result larger than `out_cap` means that the buffer is too small. In that case, draw nothing from the buffer: a cut batch has no error and is missing parts of the chart. Give `out = NULL` to get the count only.

`atlas_have` tells the engine which atlases the host uploaded. A missing bold or italic glyph tier falls back to the regular glyph atlas. With no regular atlas or no sprite sheet, the batcher drops the ranges that need it, because there is nothing to sample.

## Draw a frame

```c
/* One time, at the start: bake the atlases at the density of the display, and
 * upload them. Give the SAME pixel_ratio to tile57_bake_sprite_mln and to the
 * scene call. With another value, the sprite UVs do not match the texture. */

/* For each new scene (a pan or a zoom out of the built area): */
tile57_gpu_scene scene;
tile57_chart_gpu_scene(chart, lon, lat, zoom, w, h, &mariner, density, &scene, &err);
upload(scene.vertices, scene.indices, scene.quads);   /* your buffers */
keep_a_copy(scene.ranges, scene.range_count);         /* the batcher needs them */
tile57_gpu_scene_free(&scene);

/* For each frame: */
tile57_gpu_uniforms u = {0};
fill_from_camera(&u);                                  /* mvp, px_to_clip, gates */

tile57_gpu_batch_opts opts = {
    .text_on = mariner.text_names || mariner.text_other, .sound_on = mariner.soundings != 0,
    .exclude_opaque_tris = false, .atlas_have = my_atlas_bits,
    .halo = { bg.r, bg.g, bg.b, 1 },
};
size_t n = tile57_gpu_batch(ranges, range_count, &opts, draws, draw_cap);
if (n > draw_cap) return;                              /* do not draw a cut batch */

for (size_t i = 0; i < n; i++) {
    tile57_gpu_draw d = draws[i];
    tile57_gpu_uniforms du = u;
    du.cat_mask |= d.cat_mask_or;
    if (d.pipeline == TILE57_GPU_PIPE_SDF) memcpy(du.color, d.color, sizeof du.color);
    if (d.pipeline == TILE57_GPU_PIPE_PATTERN) {
        /* The texture is yours, so convert its size. A pattern with no cell
         * draws nothing: the flat fill below it drew already. */
        if (!have_cell(d.pattern)) continue;
        set_cell_px(&du, d.pattern);
    }
    bind(pipeline_for(d.pipeline), texture_for(d.atlas));
    push_uniform(&du);
    draw(d.prim, d.first, d.count);
}
```

The host must do this loop. The loop has no sort, no tessellation, and no decision about the meaning of a range. The functions `upload`, `keep_a_copy`, `fill_from_camera`, `have_cell`, `set_cell_px`, `bind`, `pipeline_for`, `texture_for`, `push_uniform`, and `draw` are the functions of the host.

## Rules of the GPU path

- **The paint order is the order of the ranges.** The ranges come sorted by `paint_key`. Draw them in sequence, and the chart is correct. The batcher joins only ranges that are next to each other and have the same draw values. The joined primitives rasterize in their original order. A dropped range breaks the sequence, so a join cannot draw through a hole that a gate made.
- **The opaque prepass is optional.** A host can first draw the ranges with bit 0 of `flags` (OPAQUE) from front to back, with depth writes. Then the stacked S-52 fills shade about one time for each pixel, not one time for each layer. The `depth` of each vertex gives this order. The correct result depends on the depth, not on the draw order. The pass is an early-Z optimization, not a portrayal rule. If you run it, set `exclude_opaque_tris` to keep those ranges out of the main batch.
- **The phase of a pattern is fixed to the world.** `anchor_px` is the framebuffer position of the phase origin of the scene, a fixed point of the world between two scenes. A fill does not move under a pan. Scale `cell_px` with the zoom, so that the pattern follows the geometry that the MVP scales.
- **The host applies the rotation.** The scene call has no rotation parameter. The geometry stays north-up in world space, and the host applies the rotation of the view with `rot_sin` and `rot_cos`. A course-up view that turns all the time needs no new scene. The flag `map_align` of each vertex marks the symbols that turn with the chart.
- **Check the ABI at the start.** `tile57_abi_gpu_layout()` gives the sizes of the structs of the vertex, the quad, the range, and the uniform block in one value. Compare it with the `sizeof` values of your build when the program starts. A header of another version of the library gives a bad picture and no error: the vertex stream is out of line, or the shader reads past the end of the uniform block. The check turns this into a clear stop.

## An example host

[lookout-core](https://github.com/beetlebugorg/lookout-core) is a full host of this contract, with three backends: Metal (Apple), Vulkan (Android), and SDL_GPU (Windows and Linux). Each backend has about 700 to 1,300 lines. Most of the lines manage the device and the window. The part for the chart is the loop above.
