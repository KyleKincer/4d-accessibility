# Releases

CI builds the native plugin and component from the same checkout. A passing build produces development artifacts, not a production-readiness claim. Production releases require Developer ID signing and Apple notarization.

The signed release workflow runs on `vMAJOR.MINOR.PATCH` or prerelease tags such as `v0.19.5-rc.1`. The numeric portion must match `VERSION`. Keep the plug-in manifest ID consistent with its host lookup and check for a conflicting ID in each target application's other plug-ins. [4D's plug-in SDK](https://github.com/4d/4D-Plugin-SDK/blob/master/4D%20Plugin%20Wizard/Readme.md#manifestjson) defines the numeric manifest ID but does not describe an external registration step. No registration process was identified; a previous release gate requiring one has been removed. Coverage remains defined by [status](skills/4d-accessibility/references/STATUS.md), independently of signing.

## Performance gate

A release must not cost an application more than the last one. `performance-budget.json` sets the limits, and `measure_cost.py --check` measures against them, on the drop-in install while dormant, and on the drop-in and area installs once an accessibility client has read the window whole: idle and scrolling CPU, pauses over 100 ms and the longest one, memory, how long the window takes to read whole, attribute-read and AXPress latency, how long an off-screen grid cell takes to show its value, and that the 2,000-row list box is still a full grid. Each limit is judged on the median of three runs.

The benchmark needs a licensed graphical 4D, which no CI runner here has, so it runs on a maintainer's Mac, or a Stagehand macOS workspace, at no CI cost. It writes a receipt, `validation/performance-receipt.json`, holding the hash of every file that can change the bridge's cost (`src/`, `host/`, `vendor/`, the build and install scripts, `measure_cost.py` and the budget) and its results:

```sh
python3 build.py && python3 build_component.py --tool4d build/toolchain/tool4d.app
python3 measure_cost.py --server "/Applications/4D/4D Server.app" --check --receipt   # about 40 minutes
git add validation/performance-receipt.json && git commit -m "Performance receipt"
```

`python3 ci/release.py` then tags the release only when the tree is clean, the free checks pass and the receipt matches the source being tagged; `--push` pushes the tag. `ci/hooks/pre-push` refuses a pushed release tag the same way: enable it once per clone with `git config core.hooksPath ci/hooks`. The signed release workflow and the preview job also run `ci/perf_gate.py verify` before anything else, which reads the receipt in seconds and runs no benchmark. Editing documentation, notes or tests keeps a receipt; editing source, the benchmark or the budget voids it.

Two checks run on every pull request in the existing CI job, without 4D: `tests/test_grid_scaling.py` reads the grid host methods and fails on the patterns that made 0.42.0 slow (per-row 4D commands or allocations while describing a list box, a fixed number of page reads per poll, a lowered automatic-grid row limit), and `tests/test_perf_gate.py` checks the budget's coverage and the receipt logic. `test_large_auto_grids.py` checks on a Mac, with 4D, that large unconfigured list boxes stay complete grids: rows, off-screen values, selection, AXPress, reveal, in-place sorting and hidden rows, each within 3 seconds.

Raise a limit only with a measured reason, stated in the release notes.

## Development release candidates

Run the **Build and test** workflow on `main` with `preview_tag` set to `vVERSION-rc.N`. It builds and checks the kit, verifies the artifact checksums, then prepares a draft GitHub prerelease. Leaving the input empty runs checks only. This path cannot publish a stable tag or mark a release as latest.

Download that draft's kit, verify `SHA256SUMS`, and run the live host checks with its packages. Record the exact results, then publish the same assets with `gh release edit vVERSION-rc.N --draft=false --prerelease --latest=false`. This final check covers the downloadable binaries, including their component/plugin pairing; CI itself has no licensed graphical 4D host. A preview with a known failure must name it in the release notes and attach the failing result alongside the successful checks. Stable publication requires all selected acceptance checks to pass.

These candidates are ad hoc signed and not notarized. They are for local integration and evaluation on the documented test platform. State those facts in the release notes, along with unresolved runtime limitations. A candidate is not a claim that every 4D form is accessible.

Use this workflow to publish a candidate; pushing a tag directly invokes the signed workflow and requires its credentials. Production signing gates remain in that separate workflow.

## Maintainer setup

Configure these repository secrets for release jobs:

| Secret | Contents |
| --- | --- |
| `APPLE_DEVELOPER_ID_CERTIFICATE` | Base64-encoded Developer ID Application `.p12` |
| `APPLE_DEVELOPER_ID_CERTIFICATE_PASSWORD` | Password for that certificate |
| `APPLE_SIGNING_IDENTITY` | Exact Developer ID Application signing identity |
| `APPLE_NOTARY_API_KEY_BASE64` | Base64-encoded App Store Connect team API key `.p8` |
| `APPLE_NOTARY_KEY_ID` | Key ID for that API key |
| `APPLE_NOTARY_ISSUER_ID` | Issuer ID for that API key |

The three API-key secrets are the preferred notarization path. Alternatively, set `APPLE_ID`, `APPLE_TEAM_ID` and `APPLE_APP_PASSWORD` for app-specific-password notarization. The signing certificate, its password and the identity are required in either case. [Apple documents both notarytool credential methods](https://developer.apple.com/documentation/technotes/tn3147-migrating-to-the-latest-notarization-tool).

The repository check verifies that `manifest.json` and the lookup in `host/OptionalMethods/AXB_Host.4dm` use the same ID. Before adopting this kit in another host, inspect that host's other plug-in manifests for a conflicting ID. Credentials are used only in a temporary runner keychain and removed in an unconditional cleanup step. Pull-request jobs have no signing credentials and cannot publish releases.

## Artifacts

`package_release.py` verifies the component, versions, native architecture, binary checksums and source hashes against the build reports before staging. It includes the installer, canonical host helpers, integration reference, examples, skill and license notices. It omits fixtures, vendor plugins, local licenses, application data and machine reports.

- `4d-accessibility-VERSION-macos.zip` contains the complete integration kit.
- `4d-accessibility.zip` contains only the compiled component and its licenses. Its name follows 4D's GitHub Dependency Manager convention. Installing it alone does not install the native plugin or host methods.
- `4d-accessibility-VERSION-macos.dmg` contains the complete kit, signed contents and a stapled notarization ticket.
- `SHA256SUMS` covers the final download files.

`ci/release_notes.py` writes the release text: a table saying which download to use, what to do on Windows, and the version's section of `RELEASE-NOTES.md`. The component ZIP's generic name makes it look like the main download, so the table comes first.

Release signing processes the compiled ARM library and native plugin explicitly, then notarizes the ZIP and DMG and staples the DMG. The component ZIP contains the same signed component. Every signed tag creates a **draft** release. CI has no licensed graphical 4D host, so a green build alone cannot publish it.

Download the draft's kit, verify its manifest and `SHA256SUMS`, then run the selected live host checks with that exact plugin, component and helper set. Record the execution modes, results and asset hashes. Publish those unchanged assets with `gh release edit vVERSION --draft=false --prerelease=false --latest` only after the selected checks pass. For a prerelease, use `--prerelease --latest=false` instead. A failed download check leaves the release in draft; fix source and create a new version rather than replacing its assets.

## Before tagging

Write a passing performance receipt for the source you will tag, as above. Run the documented tests and update support/validation records for the exact source and package hashes. Compile and test the generated host helpers in a real host. Verify ordinary forms, complex grids, repeated/generated children, native interoperability, editing and required assistive technologies in each claimed execution mode. Validate a download in a clean host, including restart and optional-package absence. Client/server delivery needs its own test.

The version is maintained in `VERSION`; CI does not modify source or manufacture version bumps. Never replace assets of an existing release. Correct the source and publish a new version.

## References behind this design

[Miyako's component workflow](https://github.com/miyako/buildapp/blob/main/.github/workflows/publish.yml) demonstrates headless compilation followed by signing and release assets. [Miyako's native plugin workflow](https://github.com/miyako/4d-plugin-ica/blob/master/.github/workflows/release.yml) demonstrates universal plugin builds, signing and notarization. This repository builds the plugin and component together and limits write permissions to publication.

The [official tool4d action](https://developer.4d.com/tool4d-action/) documents the public download layout. Our compiler archive is checksum-pinned. [4D's GitHub component documentation](https://developer.4d.com/docs/21/Project/components#components-stored-on-github) defines the component ZIP name. [Apple's notarization documentation](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) describes signing, submission and ticket handling.
