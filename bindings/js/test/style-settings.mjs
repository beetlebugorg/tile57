// The tests of the settings of style.js: node bindings/js/test/style-settings.mjs
import assert from "node:assert/strict";
import { DEFAULT_SETTINGS, loadStyleEngine } from "../style.js";

const engine = await loadStyleEngine();
const style = (settings) => engine.generateStyle(settings, { nowUnix: 1700000000, asString: true });

// Each default and each right value passes, and a contour reaches the style.
assert.equal(style({ ...DEFAULT_SETTINGS, date_dependent: false }), style({}));
assert.notEqual(style({ safety_contour: 15 }), style({}));
assert.equal(style({ safety_contour: undefined, scheme: null }), style({}));
style({ scheme: "night", depth_unit: "feet", boundary_style: "plain", date_view: "20240115" });
style({ date_view: "today" });

// The engine leaves these out and keeps its default, so each one is an error.
for (const [settings, error] of [
  [{ safety_contour: "15" }, 'bad safety_contour "15": must be a number'],
  [{ safety_contour: NaN }, "bad safety_contour NaN: must be a number"],
  [{ safetyContour: 15 }, 'unknown setting "safetyContour": the name is safety_contour'],
  [{ draft: 2 }, 'unknown setting "draft"'],
  [{ scheme: "nigth" }, 'bad scheme "nigth": must be day, dusk, night'],
  [{ depth_unit: "ft" }, 'bad depth_unit "ft": must be meters, feet'],
  [{ boundary_style: "simple" }, 'bad boundary_style "simple": must be symbolized, plain'],
  [{ display_other: "false" }, 'bad display_other "false": must be true or false'],
  [{ date_view: 20240115 }, "bad date_view 20240115: must be YYYYMMDD, today, or empty"],
  [{ date_view: "2024-01-15" }, 'bad date_view "2024-01-15": must be YYYYMMDD, today, or empty'],
]) assert.throws(() => style(settings), { name: "TypeError", message: error });
console.log("style-settings: ok");
