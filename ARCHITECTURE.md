# How Jay fits together

Jay is a Swift package with no third-party dependencies.

```
Sources/JayCore     memory, search and rules. No user interface, no WebKit.
Sources/Jay         the app, in AppKit, SwiftUI and WebKit
Sources/jay-bench   measures JayCore with invented pages
Tests/JayCoreTests  unit tests for JayCore
bin                 the npx installer
```

## JayCore

**MemoryStore** is an actor and the only writer. SQLite runs in WAL mode with an FTS5 index over title, headings and body. `secure_delete` is on for the database and for the index.

**Recall** is a second actor with its own read-only connection, so searches do not wait for a page that is being saved. A search has two steps:

1. *Words*, on every keystroke. FTS5 ranks with bm25, with titles weighted most. Recency, reading time and repeat visits then nudge pages that are close. Other endings of each word are added to the query instead of stemming the index, because a stemmed index stops half-typed words from matching. If nothing matches, misspelled words are swapped for the closest word in the index.
2. *Meaning*, a moment later. Each passage has a vector: the average of its word vectors from `NLEmbedding`, minus the average for English, stored as 300 bytes. The nearest passages join the list by reciprocal rank fusion. Whole-sentence vectors were tried first and found the right page for 4 of 12 test queries, against 10 of 12 for this.

**QueryParser** takes time and site filters out of plain words. **MemoryPolicy** decides whether an address may be written to disk, and everything that stores a page asks it. **FilterConverter** turns EasyList syntax into WebKit content rules.

## The app

**Browser** owns what windows share: the store, settings, the blocker, downloads and the session. **WindowModel** holds a window's tabs. **Tab** is the only class that knows about `WKWebView`. Another engine would replace `Tab` and `PageScripts` and leave the rest alone.

A tab outlives its web view. When a background tab is released, Jay keeps its address, scroll position and WebKit's `interactionState`, then drops the view. Selecting the tab builds a new one.

`PageScripts` runs in its own content world, so page scripts cannot see it or call it. It waits until you have looked at the page for a few seconds, takes the main text, and leaves out menus, form fields and hidden parts.

Saved copies, the reader and page source are served from `jay://` with a strict content policy. Web pages cannot open those addresses.

**Extensions** wraps `WKWebExtensionController`. An extension is copied into the data folder and checked for links and size, then loaded only with the permissions a person agreed to. `Tab` and `WindowController` answer WebKit's questions about tabs and windows, and leave out private windows and everything on `jay://`. Private tabs never get the controller.

**Blocker** starts a second copy of Jay with no window to compile new filter lists, because WebKit reads them on the main thread. The browser then opens the finished files.

## Data folder

`JAY_HOME` moves all of Jay's files to another folder and keeps cookies in memory only. The tests, screenshots and benchmarks need it set, and will not run without it.
