# DiffModelMapping

Converts GitCore's diff models into AppUI's (`GitCore.*.toAppUI()`).

Design notes and gotchas for this package. Project-wide conventions are in the root `CLAUDE.md`.

## Notes

- This is where AppUI and GitCore meet, so the `AppUI` package stays free of any git dependency and the mapping is not duplicated per feature. Import it alongside `AppUI` wherever a GitCore diff is rendered (GitGraphFeature, StagingFeature)
- A package of its own rather than a second target in AppUI's manifest: `scripts/test.sh` picks the packages to retest from the `.package(path:)` lines in each manifest, so while the mapping lived in AppUI's package, every change of GitCore's public API retested everything that depends on AppUI — nearly every package
