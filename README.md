<img src="docs/icon.png" width="96" alt="">

# Jay

Jay is a Mac browser that remembers what you read, so you can close anything and find it again by any words you remember.

```bash
npx github:midhunprahash-ui/jay-browser
```

![Recall finding a page about octopus arms](docs/screenshots/recall-light.png)

It works for every page you spend a few seconds on, with nothing to save, tag or file. Type a few words weeks later and Jay takes you back to the passage. All of it stays on your Mac.

## Install

You need macOS 15 or later, on Apple silicon or Intel.

```bash
npx github:midhunprahash-ui/jay-browser
```

or, with Bun:

```bash
bunx github:midhunprahash-ui/jay-browser
```

The installer downloads the latest release over HTTPS, compares it with the checksum published beside it, and puts Jay in Applications. It does not use sudo. Run it again to update. To remove Jay:

```bash
npx github:midhunprahash-ui/jay-browser uninstall
```

That keeps what Jay remembers. Add `--delete-data` to remove that too.

**Jay is not notarised by Apple yet.** It has an ad-hoc signature, which shows the app has not been altered since it was built but does not say who built it. If you download `Jay.zip` with a browser, macOS will refuse to open it the first time. Open System Settings, then Privacy & Security, and choose Open Anyway. Files fetched by the `npx` installer do not get that check, so you are trusting this repository and its checksum instead. If you would rather trust neither, build it yourself.

## What it does

**Recall** (Command-T, Command-L or Command-K) is one field for addresses, web searches and memory. It looks through open tabs, then the full text of pages you read, then offers the web.

- It takes filters in plain words: `sourdough last week`, `sqlite on github`, `visa in march`, `site:example.com`.
- It forgives typing slips and matches other word endings.
- It also finds pages that are close in meaning, using the word vectors built into macOS.
- Return opens the live page at the passage. Option-Return opens the copy Jay saved, for pages that have changed or gone.

**Now and Earlier** is the one list of tabs. What you close moves down into Earlier, and so do tabs you have not touched for 12 hours. Click one and it returns with its history and scroll position. Background tabs give back their memory after 15 minutes unless they are playing, recording, downloading or holding text you typed.

**Memory you control.** The dot in the address bar says whether the page is being remembered. Click it to forget the page, to never remember the site, or to pause for an hour. Private windows, pages with a password or card field, and bank, health, mail and password sites are never stored. [PRIVACY.md](PRIVACY.md) has the details.

**Extensions**, on macOS 15.4 or later. In Settings, choose an extension's folder, `.zip` or `.crx` file. Jay says what it will be able to do and loads it only if you agree. Extensions never run in private windows and cannot see what Jay remembers. Dark Reader 4.9 and uBlock Origin Lite 2026.12, both from their GitHub releases, load, change pages and open their popups.

**The rest of a browser:** windows, private windows, pinned tabs, session restore, downloads, find, zoom, print, reader, view source, Web Inspector, ad and tracker blocking with EasyList and EasyPrivacy, HTTPS upgrade, camera and microphone prompts, bookmark and Chromium history import, and a choice of search engine.

## What is missing

- **Some of what extensions can do.** WebKit runs them, so those that need blocking `webRequest`, bookmarks, history, downloads or another program on your Mac will not work, or only in part. Jay cannot install from the Chrome Web Store, and does not update extensions. That an extension keeps its settings after a restart has not been tested, because Jay's tests keep them in memory.
- **Location.** Sites cannot ask where you are. WebKit gives Mac apps no public way to offer it.
- **Sync, and a phone version.** Jay lives on one Mac.
- **Password autofill** beyond what macOS offers in web views. There is no built-in password manager.
- **Automatic updates.** Jay tells you about a new version, and you run the installer again.
- **A count of blocked ads.** WebKit does the blocking and does not say how much it blocked.
- **Protected video**, as on Netflix, has not been tested and may not play. YouTube works.
- Meaning-based matching is for English. Word search works in any language that puts spaces between words.
- Not tested by hand yet: camera and microphone prompts, sites that ask for a password in a system box, Web Inspector, and search suggestions.
- Jay is new. It has been tested on one Mac, an M1 with macOS 15. The Intel build has not been run on an Intel Mac.

## Speed

Measured by `scripts/bench` on an M1 Mac with 8 GB of memory and macOS 15.8.1. The pages are synthetic.

| | Result | Target |
| --- | --- | --- |
| Recall, every keystroke, 10,000 pages | 24 ms at the 95th percentile, 41 ms at worst | 30 ms at the 95th percentile |
| Recall while pages are being saved | 28 ms at the 95th percentile, 33 ms at worst | 30 ms at the 95th percentile |
| Launch to a visible window, after the first | 229 ms median, 310 ms at worst | 400 ms |
| Longest main-thread wait while saving a 180 KB page | 6.6 ms | 16 ms |
| 30 tabs, all live | 425 MB | |
| 30 tabs, 29 released | 82 MB | |
| Disk space for 10,000 pages | 254 MB | |

Installing new filter lists, about every five days, happens in a helper process and holds the main thread for about 4 ms.

Tab memory counts Jay and its page processes, not the network and graphics processes that WebKit shares. The test pages are light, so real sites use more.

## Build it

You need the Xcode Command Line Tools with Swift 6.1. There are no other dependencies.

```bash
scripts/build-app.sh
```

This makes `build/Jay.app`. [CONTRIBUTING.md](CONTRIBUTING.md) covers tests, and [ARCHITECTURE.md](ARCHITECTURE.md) explains how it fits together.

## Licence

[Mozilla Public License 2.0](LICENSE). EasyList and EasyPrivacy are downloaded from [easylist.to](https://easylist.to) by the app and have their own licences.
