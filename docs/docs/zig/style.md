# MapLibre style

`tile57.style` makes a MapLibre style JSON from a template, the S-52 display settings of the mariner, and the S-52 colour tables. It is pure Zig with no libc and no file access: read the catalogue bytes, then give them to the call. The style and the tiles come from the same S-101 catalogue. The tiles have colour tokens, and only the colour tables have RGB. The same `tile57.Mariner` settings set the [render surfaces](render.md#render-surfaces).

```zig
pub fn style.buildFromTemplate(alloc: std.mem.Allocator, template_json: []const u8,
                               m: *const style.mariner.Settings, colortables_json: []const u8,
                               enabled_bands: ?[]const i32, now_unix: i64) ![]u8

pub fn style.buildFromTemplateScamin(alloc: std.mem.Allocator, template_json: []const u8,
                                     m: *const style.mariner.Settings, colortables_json: []const u8,
                                     enabled_bands: ?[]const i32, now_unix: i64,
                                     scamin: []const u32, scamin_lat: f64) ![]u8

pub fn style.json(alloc: std.mem.Allocator, opts: style.Options) ![]u8

pub fn style.diff(alloc: std.mem.Allocator, old_json: []const u8, new_json: []const u8) ![]u8
```

- `style.buildFromTemplate` makes each layer again from the template and the mariner settings. The template has only the source configuration of the host: the sprite, the glyphs, and the chart tiles and zooms. `now_unix` sets the date of the date filter. A template that does not parse gives the template back with no change.
- `style.buildFromTemplateScamin` also takes the list of SCAMIN denominators and a latitude. The style then has one layer for each SCAMIN value with a fractional `minzoom`. An empty list gives the result of `buildFromTemplate`.
- `style.json` makes a style from a full `style.Options`. The two calls above use it.
- `style.diff` gives the smallest list of MapLibre changes from OLD_JSON to NEW_JSON, so a change of a mariner setting does not reload the map.

`tile57.Mariner` (`style.mariner.Settings`) is the struct of the S-52 display settings: the colour scheme, the contours, the switches of categories and text, the size scales, and the gates of SCAMIN and date. `style.mariner` also has the builders that write those settings as MapLibre expressions.

## Colour tables and line styles

```zig
pub fn style.colorTablesJson(alloc: std.mem.Allocator, xml: []const u8) ![]u8

pub fn style.linestylesJson(alloc: std.mem.Allocator, srcs: []const style.LineStyleSrc) ![]u8
```

- `style.colorTablesJson` reads `ColorProfiles/colorProfile.xml` of the catalogue and gives `colortables.json`: `{"day":{TOKEN:"#rrggbb"},"dusk":{},"night":{}}`.
- `style.linestylesJson` reads the files `LineStyles/*.xml` and gives `linestyles.json`: the period, the dash array, the colour token and width of the pen, and the placed symbols of each style.

The sprite atlas and the pattern atlas of the style come from `tile57.sprite` ([Portrayal assets](assets.md)).
