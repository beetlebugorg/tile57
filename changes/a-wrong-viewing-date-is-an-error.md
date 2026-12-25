<!-- area: API -->
- **A viewing date that is not a date is an error now.** The C API took `date_view` as no viewing date when it was wrong, and the Go and JavaScript bindings cut a longer text: `202612259` became `20261225`. A call with such a text gives `TILE57_ERR_BADARG`, and JavaScript names the three forms: `YYYYMMDD`, `today`, and empty.
