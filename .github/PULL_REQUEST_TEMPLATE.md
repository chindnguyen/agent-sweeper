## What and why

<!-- What does this change, and why? Link the issue if there is one. -->

## How it was checked

<!-- Tests added or updated, and how you checked any safety-relevant behavior (on a fake HOME, never real data). -->

## Checklist

- [ ] Tests pass (`xcodegen generate && xcodebuild test -project AgentSweeper.xcodeproj -scheme AgentSweeper`)
- [ ] No test or manual check performs a real delete outside a temporary folder or fake HOME
- [ ] Every new or changed UI string is in `Resources/Localizable.xcstrings`, in English
- [ ] Every color comes from the Theme
- [ ] `docs/SPEC.md` is updated if behavior changed
- [ ] The user guide in `docs/guide/` is updated if users can see the change
