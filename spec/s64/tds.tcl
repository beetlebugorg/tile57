# S-64 ENC test data sets and the S-52 PresLib Chart 1. These cases need the
# data below the spec data root (docs/docs/guides/spec-tests.md). With no data, they
# are skipped.

spec S-64 "Unit 1" "The cells of the S-64 ENC test data load" \
    -source "S-64 ENC test data sets" \
    -setup { set root [needs s64/ENC_ROOT] } {
    skip "the S-64 cases are not written yet: $root"
}

spec S-52 "Chart 1" "The display matches the reference plot of the PresLib" \
    -level pixels -source "S-52 PresLib Chart 1" \
    -setup { needs preslib } {
    skip "no pixel cases yet"
}
