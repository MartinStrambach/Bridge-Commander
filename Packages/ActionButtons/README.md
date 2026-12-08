# ActionButtons

The repository row's tool buttons and generator menus: Android Studio, Xcode, Claude Code, Tuist and XcodeGen.

Design notes and gotchas for this package. Project-wide conventions are in the root `CLAUDE.md`.

## Notes

- Reducer+View pairs: `AndroidStudioButton`, `XcodeProjectButton`, `ClaudeCodeButton`, `TuistButton`, `XcodeGenButton`. RepositoryFeature's row holds their state and places them (in the row or its "⋯" menu, RepositoryFeature README)
- Each view file also exposes what the row's "⋯" menu needs: the store's `menuEntry` (buttons) or `submenuEntry` (menus), and a presentations modifier (`androidStudioPresentations`, `xcodeProjectPresentations`, `claudeCodePresentations`, `tuistPresentations`, `xcodeGenPresentations`) that carries the view's alerts. A menu entry cannot present an alert, so the row applies the modifier itself for items placed in the menu, and only for those: two presenters of the same state would fight
- XcodeGen (group toggle `supportsXcodeGen`, beside Tuist): the menu runs `xcodegen` in the Xcode project path (iOS or macOS groups, `usesXcode`) through `XcodeGenClient`. XcodeGen never opens Xcode itself, so after a Generate the menu opens the project when `openXcodeAfterGenerate` (shared with Tuist) is on. The Xcode button generates a missing project with whichever tool's manifest `XcodeProjectDetector.projectGenerator` finds — Tuist when the folder has both — regardless of the group toggles
- The reducers are public, so they do not get an implicit `Sendable` conformance: an effect must name the dependency clients it uses in its capture list (`[xcodeClient] send in`), not reach them through `self`
