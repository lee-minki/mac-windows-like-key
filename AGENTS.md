# mac-windows-like-key

Repo-specific instructions. Use `/Users/mk/CLAUDE.md` for global safety and environment rules.

## Overview
- Native macOS menu bar utility for Korean/English input switching.
- Core stack: SwiftUI + MenuBarExtra + CGEventTap + IOHIDManager + `hidutil`.
- Main risk area: keyboard remapping changes can affect live system behavior.

## Read First
1. `README.md` — product behavior and build entrypoint
2. `docs/SETUP_GUIDE.md` — local setup and troubleshooting
3. `docs/VDI_SETUP.md` — Horizon/VDI behavior and relay-key model

## Working Areas
- `WinMacKey/Services/` — event tap, remap, device/profile logic
- `WinMacKey/Views/` — UI and menu bar surfaces
- `WinMacKey/Models/` — state/data models
- `docs/` — setup and VDI user docs

## Commands
```bash
# build debug app
xcodebuild -project WinMacKey.xcodeproj -scheme WinMacKey -configuration Debug -derivedDataPath build/DerivedData build

# open built app
open build/DerivedData/Build/Products/Debug/WinMacKey.app
```

## CHANGELOG Conventions
- During active development of vX.Y.Z: heading is `## [Unreleased] — vX.Y.Z`.
- Once shipped (Latest on GitHub), promote to `## [X.Y.Z] — YYYY-MM-DD`.
- Intermediate patch versions kept Draft on GitHub: heading is `## [X.Y.Z] — Superseded by vA.B.C`.
- `scripts/check-version-consistency.sh` accepts both `[Unreleased] — v${version}` and `[${version}] — YYYY-MM-DD` forms for the current `Info.plist` version.

## Source-of-Truth Rules
- Keep local Mac behavior and VDI behavior distinct.
- `docs/SETUP_GUIDE.md` and `docs/VDI_SETUP.md` are the user-facing source of truth for setup; `docs/manual.html` must either mirror them or clearly point back to them.
- Preserve the current F16 relay model. F18 is historical unless explicitly reintroduced with code and runtime evidence.
- Treat device/profile auto switching as behavior-critical.

## Agent Rules
- For build, install, update and release work, follow [.agents/skills/winmackey-release/SKILL.md](.agents/skills/winmackey-release/SKILL.md).
- Preserve the Developer ID of the installed app during upgrades. Run Debug/ad-hoc builds from build output. Never replace the official Applications copy with a development build as part of release or testing.
- Track every WinMacKey issue in this repository's GitHub Issues. Search open and closed issues first. Update the existing issue for a recurrence, or open one for a new problem. Record reproduction steps, fixes, verification results, and remaining work there.
- Any user-visible behavior, setup change, permission change, or workflow change must update docs in the same change.
- Agents may commit and push changes within the user’s requested scope, including release branches and tags. Preserve unrelated work. Never change git config or force git operations.
- Never automate macOS privacy/security setting changes without user approval.
- Before touching remap logic, understand whether the change affects local macOS, VDI, or both.
- Prefer minimal fixes; this repo is sensitive to regression in live keyboard handling.

## Gotchas
- The app depends on Accessibility/Input-style permissions and real device context; code-only reasoning is not enough for final verification.
- `hidutil` remaps are safety-sensitive. Document rollback/reset steps when changing related behavior.
- VDI behavior depends on external client mapping (`F16 -> Right Alt`) and should not be assumed purely from local code.

## Council PR Review Trial
- Use the standalone `council` skill from `t3dotgg/tstack` for the next WinMacKey PR review; follow [docs/COUNCIL_REVIEW.md](docs/COUNCIL_REVIEW.md).
- Use three verified providers with read-only delegates. Report unavailable providers; do not substitute same-provider reviewers or claim consensus without all three.
- Keep local macOS, Horizon F16 relay, Windows App RDP, and device/profile switching evidence distinct. Model agreement does not replace real keyboard or remote-session verification.
- Keep fixes within the authorized PR scope and retain the repository's commit, push, merge, and privacy-setting limits.
