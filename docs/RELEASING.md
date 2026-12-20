# Releasing Agent Sweeper

Only the maintainer releases. A release is public the moment it is published: the website's download button, every installed copy (through Sparkle) and Homebrew all follow the latest GitHub release. There is no undo once people have downloaded it, so a release only happens when the maintainer asks for that exact version.

## Rules

- **No release without the maintainer asking for it, in their own words, for that version.** "Fix this bug" or "prepare 1.0.1" is not a request to publish. Agents and scripts never publish on their own initiative, never bump the version, and never create tags.
- These are releasing, and need that request: `./release.sh <version> --publish`, `gh release create`, `gh release edit` (including marking a release latest or turning a draft public), `gh release upload` or `delete-asset` on a published release, pushing a `v*` tag, and changing `chindnguyen/homebrew-tap`.
- `./release.sh <version>` without `--publish` only builds and notarizes into `build/release`; nothing leaves the Mac. It is still the maintainer's tool, because it uses their Apple account.
- `--publish` must be run by the maintainer in their own terminal: it stops unless it is interactive, and asks them to type the version before anything goes public. That prompt guards against mistakes; it is not an authentication, since anything that can type in that terminal can answer it. What keeps agents out is these rules and the fact that only the maintainer can publish on the repository.
- A version is never published twice and never replaced. If something is wrong after publishing, release the next patch version.
- `main` is protected on GitHub (ruleset "Protect main", no bypass): changes only through pull requests with the `test` check passing, no force-push, no deletion. A release is always made from a commit that went through that.
- Release tags are protected on GitHub (ruleset "Protect release tags" on `refs/tags/v*`, no bypass, the maintainer included): a `v*` tag cannot be deleted or moved once it exists. Creating one is allowed, which publishing a release does.
- Branches: releases are made from `main`. The `release/` prefix is kept for one purpose: a `release/x.y` branch, cut from the last `vx.y.*` tag, to patch an older line while `main` has moved on. Do not use it for anything else.

## Checklist

1. **On `main`, everything merged and pushed**, CI green on the commit to release.
2. **Version**: the next `x.y.z` (patch for fixes, minor for features). The build number is the date and time, set by `release.sh`.
3. **CHANGELOG.md**: move the `## [Unreleased]` entries under `## [x.y.z] - YYYY-MM-DD` (today's date) and add the link at the bottom.
4. **Release notes**: `docs/release-notes/x.y.z.md`, English, a line with `---`, then Vietnamese. GitHub and the update window show the English part; the website's changelog shows both.
5. Commit and push steps 3–4 (they are part of the release commit), wait for CI.
6. **Build and publish** (the maintainer, in a terminal, at the Mac with the signing keys):

   ```bash
   ./release.sh x.y.z --publish
   ```

   Before building, it refuses unless HEAD is `origin/main`, the tree is clean (untracked files included, since everything under `Sources/` gets built), CI passed on that commit, `vx.y.z` is newer than the latest release and does not exist yet (no tag, release or draft), and steps 3–4 are done. A lookup that fails (network, rate limit) stops it rather than counting as "nothing there". It then archives a universal build, signs it with Developer ID, notarizes and staples it, and checks that the app carries the project's Sparkle public key. With `--publish` it also:
   - signs the DMG and a new `appcast.xml` with the Sparkle EdDSA key in the login Keychain (account `agent-sweeper`). macOS asks for the Keychain password twice; choose **Allow**, not Always Allow;
   - checks that the feed installed copies read, `https://sweeper.chind.app/appcast.xml`, verifies with the same key and offers an older version;
   - asks you to type the version, checks the repository and GitHub again (the build takes a while), then creates the release as a **draft** with the DMG, the zip, `SHA256SUMS.txt` and `appcast.xml`, downloads them back and compares them byte for byte, and only then makes it public and latest.

   If it stops after creating the draft, the draft stays private. The maintainer inspects it on GitHub, deletes it (`gh release delete vx.y.z`) and runs again; an agent never deletes a draft or a release.

   After publishing it starts a production build of the site through the Vercel Deploy Hook in the Keychain (below), so the home page and the user guide follow the new version.
7. **Check**: `https://sweeper.chind.app` shows x.y.z, `/download` gives the new DMG, `/docs` follows the new version, and `https://sweeper.chind.app/appcast.xml` offers it. "Check Now" in an installed copy finds it.
8. **Homebrew**: `tools/cask.sh x.y.z > agent-sweeper.rb`, copy it to `Casks/agent-sweeper.rb` in `chindnguyen/homebrew-tap`, run `brew style`, commit and push.

## Where things live

| What | Where |
|---|---|
| DMG, zip, `SHA256SUMS.txt`, `appcast.xml` | Assets of the GitHub release `vx.y.z` |
| Update feed the app reads | `https://sweeper.chind.app/appcast.xml`, which serves the latest release's `appcast.xml` |
| Current version on the website | The latest GitHub release, read through the GitHub API |
| Sparkle private key | The release Mac's login Keychain only. Back it up once with `build/spm/artifacts/*/Sparkle/bin/generate_keys --account agent-sweeper -x <file>` and keep it safe: without it no installed copy accepts a new version |
| Site Deploy Hook URL | The login Keychain only, item `agent-sweeper-deploy-hook` (account `vercel`). Store it with `security add-generic-password -U -s agent-sweeper-deploy-hook -a vercel -w`, which prompts for the URL. Without it, `release.sh` reminds you to redeploy by hand |
| Apple team id | `Config/Local.xcconfig` (git-ignored): `DEVELOPMENT_TEAM = <team id>` |

1.0.0 was served from a Vercel Blob store; it stays there for the copies that already point at it.
