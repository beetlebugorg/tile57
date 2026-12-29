# The tables of S-101

| File | From |
| --- | --- |
| `catalogue.json`, `permitted.json` | The S-101 Feature Catalogue of the IHO, edition 2.1.0, the draft of 12 June 2026: `S-101FC/version 2.1.0/101_Feature_Catalogue_2.1.0.20260612_Unsigned.xml` in the submodule `vendor/S-101-Documentation-and-FC` |
| `s57codes.json` | The object and attribute codes of S-57 |

The drawing rules are of edition 2.1.0 too. Keep the two editions the same: a class
that only the rules have never comes to a rule.

To make the first two files again:

```
tclsh tools/feature-catalogue.tcl CATALOGUE.xml vendor/s101
zig-out/bin/tile57 fcattrs CATALOGUE.xml > src/s57/catalog_s101.zig
```
