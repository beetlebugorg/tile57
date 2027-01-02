# Test tile57 on your own water

> [!WARNING]
> tile57 is not a navigation product. Do not use it to navigate.

You help most when you look at water that you know. Our tests compare tile57 with the standards. They cannot know that a buoy in your harbor looks wrong. You need no code for this, only a chart and about half an hour.

## Draw your chart

1. Get 1.0.0-beta1. When the [releases](https://github.com/beetlebugorg/tile57/releases) list it, [Installation](installation.md#download-the-program) has the commands: write `version=1.0.0-beta1` in them in place of `version=0.4.0`. When they do not list it yet, [build tile57 from source](installation.md#build-from-source). Homebrew still installs 0.4.0. `tile57 version` prints which one you have.
2. Get the chart of your harbor from the [ENC charts of NOAA](https://charts.noaa.gov/ENCs/ENCs.shtml), and unzip it.
3. Open a terminal in the folder of the chart, such as `ENC_ROOT/US5MD1MC`. Keep the updates (`.001` and after) beside the `.000` file, because tile57 applies them too.
4. Draw it. Put your own chart and place in this command. After `--view` come the longitude, the latitude, and the zoom. West is negative and east is positive, so nearly all of America is negative:

```sh
tile57 png US5MD1MC.000 --view -76.47,38.965,15 --soundings --feet --size 1400x1000 -o my-harbor.png
```

Leave out `--feet` for depths in meters. The water has two colors, one for each side of the safety contour. This contour starts at 30 m, so a whole harbor can look shallow. Set it for your boat: for 3 m, add `--safety 3 --safety-depth 3`. For four colors, add `--four-shades`.

Did you bake charts with an older version? Bake them again, because an old one keeps its old faults.

## Compare it with another chart

Lay the picture beside a paper chart, or beside the chart in another program. The two never look the same, because the symbols can differ. Look for these things:

- **Something is missing:** a rock, a wreck, a buoy, a light, or a bridge.
- **Something is wrong:** a depth that is too deep, a wrong color of a buoy, or a wrong text at a light.
- **The water has the wrong color:** shallow water with the color of deep water.
- **You cannot read it:** texts or symbols that hide each other.

[Known limitations](limitations.md) lists what we know already. Two of them are easy to take for a fault: heights stay in meters when the depths are in feet, and a rock on a NOAA chart can read one foot too shallow.

## Report what you find

Did somebody send you the file? Then tell that person. If you downloaded it yourself, open a [bug report](https://github.com/beetlebugorg/tile57/issues/new?template=bug.yml), one for each fault. Its form asks for the version, the name of the chart, and the command. A build from source gives `0.0.0-dev` as its version: then write the commit too, which `git rev-parse HEAD` prints. Add the place, and what the other chart shows there. A danger that is missing, or a depth that is too deep, comes first with us.
