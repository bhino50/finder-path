# FinderPath reliability audit — September 4, 2026

The audit reviewed Finder path refresh and action validation, launch routing,
recent-path and session persistence, terminal parsing and screen lifecycle,
update verification, and build/test entry points. Four terminal reliability
problems were reproduced and repaired. External integration and in-place updater coverage are described below.

## Fixed findings

| Finding | Effect before the repair | Result |
| --- | --- | --- |
| P2 — CSI commands lost their namespace | Intermediate-byte and unsupported DEC-private commands could execute as unrelated ANSI commands: changing scroll margins, styling, cursor state, or response bytes. Oversized commands executed their truncated prefix. | Unsupported or malformed forms are consumed without changing the screen. Overlong commands are discarded through their final byte. Supported private modes remain functional. |
| P2 — Interrupted control sequences did not recover | CAN/SUB inside OSC/DCS/CSI could swallow subsequent output. A new escape following an unfinished string or charset declaration could print control syntax. C0 controls and DEL could disrupt pending sequences. | Cancellation clears pending sequence state; fresh escapes restart parsing; embedded C0 controls execute and DEL is ignored without ending the sequence. |
| P2 — Unsupported underline colors changed other styles | `58:...` could reset existing foreground/bold. Semicolon color arguments were interpreted as reset, underline, inverse, or other independent SGR commands. | Underline-color parameters are consumed while preserving the active brush, and later supported SGR attributes still apply. |
| P2 — Selections could outlive their screen | Entering/leaving the alternate buffer or receiving RIS reused old selection/viewport anchors on unrelated text. Only session restart previously invalidated them. | Screen generation advances before notifying views on reset or a real buffer transition. Redundant mode settings and ordinary output preserve anchors. |

The protocol distinctions were checked against the primary
[XTerm control-sequence reference](https://invisible-island.net/xterm/ctlseqs/ctlseqs.html).
The repairs deliberately consume unimplemented controls rather than add new
terminal protocol features.

## Changed files

- `FinderPath/Terminal/TerminalParser.swift`: command dispatch, cancellation and
  escape recovery, bounded-sequence handling, and underline-color consumption.
- `FinderPath/Terminal/TerminalSession.swift`: screen identity notifications;
  the production PTY output application method is available to regression tests.
- `FinderPath/Terminal/TerminalView.swift`: update the anchor-lifetime comments
  to cover reset and buffer switches handled by the existing observer.
- `Tests/TerminalLogicTests.swift`: regression cases for the repaired behavior,
  including split PTY reads, observer timing, and a buffer round trip in one read.
- `FinderPath.xcodeproj/project.pbxproj`: prepare patch version 1.9.1/build 11.
- `download-site/version.json` and `download-site/index.html`: point downloads
  and update metadata to the signed, notarized 1.9.1 release.
- This audit report.

## Verification

Baseline: 185 general-logic assertions, 43 process-lifecycle assertions,
371 terminal assertions, and six release-manifest cases passed.

Before the repairs, the new tests reproduced 22 parser/style failures, seven
screen-generation failures, and two additional escape-recovery failures found
during final review.

Final verification passed after the last source changes:

| Check | Result |
| --- | --- |
| General logic | 185 assertions passed |
| Bounded process lifecycle | 43 assertions passed |
| Terminal logic and lifecycle | 429 assertions passed, including 58 added assertions |
| Release manifest | Six cases passed |
| Direct Swift app build | Passed; development bundle identifier verified |
| Xcode 27 Debug | Passed |
| Xcode 27 Release | Passed; `lipo -archs` confirmed `x86_64 arm64` |
| Diff whitespace | Passed |

The final suites passed 657 assertions and six release-manifest cases. Run the checks with `./script/test_logic.sh`, `./script/run_no_xcode.sh build`, and `./script/build_and_run.sh build`.

## Native terminal smoke check

An isolated native harness exercised the production terminal view, session, screen, parser and PTY. Accessibility readback and the visible terminal confirmed the following behavior.

- Typed shell commands were executed and their output rendered.
- `RED BEFORE RED AFTER` retained matching red styling across an unsupported
  underline-color command.
- Output after an interrupted OSC printed `RECOVERED OUTPUT`.
- Entering the alternate screen showed its fixture text; returning restored
  the original shell contents.
- RIS reset redrew the terminal with the reset fixture text.

The session and observer tests covered selection invalidation. Manual drag-selection and clipboard verification were incomplete.

## Release verification

Both v1.9.1 distribution artifacts passed Developer ID signing, Apple notarization, stapled-ticket validation and Gatekeeper assessment. ZIP and DMG checks verified the packaged app identity. The in-app replacement and relaunch flow remained untested. [FinderPath 1.9.1 release](https://github.com/bhino50/finder-path/releases/tag/v1.9.1)
