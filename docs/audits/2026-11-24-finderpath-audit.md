# FinderPath macOS audit, November 24, 2026

This audit covers FinderPath 1.9.4 (build 14) for macOS.

## Repairs and evidence

| Workflow | Finding and repair | Evidence |
| --- | --- | --- |
| Create a terminal tab | The panel could reuse the last menu lookup long after Finder changed folders. Each new tab now starts or awaits a current lookup, follows a newer refresh when necessary, and validates the result. | A native run opened one terminal from the Finder menu, changed Finder to a different directory and created another tab with the panel’s **+** button. Both shells reported the expected working directory. |
| Close during a lookup | Closing the last tab or the pinned window while a new tab was pending could create a hidden session. Both close paths now cancel pending creation. | An isolated AppKit fixture held the lookup open across dismissal. The old controller created an extra session in both cases. The repaired controller retained zero sessions after closing the last tab and exactly the original session after closing the window. |
| Read the Finder folder | Finder’s Apple event timeout could be swallowed by a fallback or reported as a generic error. Permission denial and timeouts now propagate from the AppleScript fallback branches. The query uses the app’s existing bounded process runner. | The timeout regression failed on the previous implementation and passed after repair. The installed app’s **Copy Path** action copied the exact path from a real Finder window. |
| Choose a recent folder | Folders with identical final two components had identical labels. The menu now adds parent components until the entries are distinguishable. | Nested worktree paths, a root-level folder and the filesystem root passed together. The existing instrumentation also verified zero filesystem metadata calls while building recent-path labels. |
| Package a release | Concurrent builds shared staging and mount locations. Failed local builds could leave incomplete output. Packaging now locks the workspace, stages both artifacts privately, and uses non-overwriting hard links to promote them. | A live-owner fixture preserved the other build’s state. In a real package build, a directory was introduced at the final ZIP path after preflight. Promotion failed, the destination survived, the first link rolled back, the manifest matched its original, and the lock was released. Removing the fixture collision and retrying produced both artifacts. |

## Verification

- The original suite passed 1,131 Swift assertions. The repaired suite passed 1,133 across core logic, process lifecycle, update downloads, launchers, recent-folder filesystem probes and the terminal. Six release-manifest cases, three packaging scenarios and eight build-entrypoint scenarios passed.
- Xcode Debug and Release builds passed. Direct compilation with swiftc also passed. The release executable contains arm64 and x86_64. Intel and macOS 13 execution remained unverified.
- The ZIP, mounted DMG and installed app passed strict Developer ID signature and bundle-identity checks. Their executables matched the signed Release build.
- The installed menu opened FinderPath Settings. Opening `finderpath://connect` through Launch Services displayed Connect to Server. The test opened and closed the window without starting an SSH connection. Update checks used fixtures. A live self-update through replacement and relaunch remains unverified.

## Distribution

The signed test artifacts remained unnotarized and were labeled for local use. The public download manifest referred to version 1.9.1 at the time of this audit.
