# Contributing

Bug reports and small, focused pull requests are welcome. For anything large, open an issue first so we can agree on the shape.

## Set up

You need macOS 15 or later and the Xcode Command Line Tools with Swift 6.1.

```bash
JAY_HOME=/tmp/jay swift run Jay
```

`JAY_HOME` keeps your real memory out of it. Always set it when you try a change.

## Before you send a change

| Command | What it does |
| --- | --- |
| `swift test` | Unit tests for JayCore |
| `scripts/self-test.sh` | Drives the real app against a local server, relaunches it, then loads a small extension and checks what it can reach |
| `scripts/try-sites.sh` | Opens YouTube and other heavy sites with the real filter lists on. Run it after any change to blocking |
| `scripts/screenshots.sh` | Rewrites `docs/screenshots`. Look at them if you changed the interface |
| `scripts/bench` | Measures search, launch, main-thread stalls and tab memory in a release build |
| `scripts/release.sh` | Makes `dist/Jay.zip` and its checksum. It uploads nothing |
| `scripts/test-installer.sh` | Tries the installer against a fake release server on your Mac |

## What we care about

- **Nothing leaves the Mac** unless a person asked for it. A new network request needs a setting and a line in PRIVACY.md.
- **Anything that stores a page asks `MemoryPolicy` first**, and a new kind of stored data must be covered by forgetting. Add a test for both.
- **The main thread stays free.** Put work on the store's actors.
- **No new dependencies.**
- **Plain, short words** in the interface.

By contributing you agree that your work is under the Mozilla Public License 2.0.
