# Privacy

Jay has no account, no telemetry and no server. What it remembers is kept on your Mac, in `~/Library/Application Support/Jay`.

## What is stored

| What | Where | When |
| --- | --- | --- |
| Address, title, headings, byline and text of a page, up to 200 KB | `memory.db` | After you have looked at the page for about four seconds |
| When you visited, for how long, and which page you came from | the same database | As you browse |
| Numbers that stand for the meaning of passages | the same database | When a page is saved |
| Tabs in Earlier, with their back and forward history | the same database | When a tab closes |
| Site icons | the same database | When a page is saved |
| Open tabs | `session.plist` | While Jay is open, so that they come back |
| Extensions you add, and what you allowed them | `Extensions` and `extensions.json` | When you add one |
| When Jay last asked about a new version, and the answer | `updates.json` | Once a day |
| Settings, including your lists of sites | `settings.json` | When you change them |

Files are readable only by your user account. They are not encrypted by Jay. Turn on FileVault if someone else could reach your disk.

Cookies, caches and site data are kept by WebKit, as in any browser, in `~/Library/WebKit` and `~/Library/Caches`.

## What is never stored in memory

- Anything in a private window
- Anything you type into a form
- Pages with a password or card field
- Pages on your own computer or local network
- Addresses that contain a sign-in code or token
- Bank, health, webmail and password-manager sites. Jay has a built-in list you can edit in Settings, and also looks for telling words in the address. It will not know every such site, so check the dot in the address bar and choose Never Remember This Site where it matters.

If a page shows a password field only after it was saved, for example in a pop-up, what was saved before that stays until you forget it.

## Forgetting

Forgetting a page, a site, an hour, a day or everything deletes the text, the index, the visits and the Earlier entries, then rewrites the database file so that the old contents are not left in it. It cannot reach backups such as Time Machine, or copies you exported.

A tab that is still open stays open, and its address stays in the session file until you close it. Forgetting does not clear what extensions stored; removing an extension does. It does not clear cookies or WebKit's caches.

## What Jay sends

Pages you open contact whatever servers they use, as in any browser. Apart from that, Jay makes these requests:

- **Site icons.** It asks the site you are visiting for its icon, without cookies.
- **Filter lists.** About every five days it downloads EasyList and EasyPrivacy from easylist.to. You can turn this off in Settings.
- **New versions.** At most once a day it asks GitHub which version of Jay is the newest. It sends no version, no identifier and no cookies, only the name "Jay". GitHub sees your network address, as any site does. You can turn this off in Settings.
- **Search suggestions.** Off unless you turn them on. Then what you type in Recall goes to your search engine as you type, without cookies, and never from a private window.

Extensions you add can make requests of their own, to any site you let them see.

macOS may make requests of its own, for example to check certificates or to look for fraudulent sites.

Matching by meaning uses word vectors that are part of macOS. Nothing you read or type is sent anywhere for it.
