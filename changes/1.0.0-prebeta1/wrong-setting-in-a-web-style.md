<!-- area: Safety -->
- **JavaScript: a wrong setting of a style is an error.** The style engine left out a setting that it did not understand and kept the default. A safety contour of `"15"`, as text, showed water of 10 to 15 m as safe, and `depth_unit: "ft"` showed meters. Now `generateStyle` says which setting is wrong, and what it must be.
