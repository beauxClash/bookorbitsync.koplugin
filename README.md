# Sync for BookOrbit (KOReader plugin)

> Unofficial. Not made or endorsed by the BookOrbit project. BookOrbit's own plugin is at <https://bookorbit.app/koreader-plugin>.

Sends what you read in KOReader to your BookOrbit server:

- **Reading statistics**: the time you spent on each page, from KOReader's own statistics. BookOrbit turns them into reading sessions.
- **Book status, rating and review**: what you set in KOReader's book status screen ("Reading", "Finished", "On hold", stars, review).

Reading progress goes through KOReader's own **Progress sync**, which works with BookOrbit. This plugin can set it up for you with one tap.

That's all it does. It doesn't sync highlights or bookmarks, it has no catalog, and it doesn't add a screen or a button of its own. For browsing and downloading books, use [Store for BookOrbit](https://github.com/beauxClash/bookorbitstore.koplugin).

## How it works

```
 KOReader                                   BookOrbit
 ────────                                   ─────────
 statistics.sqlite3 ──┐
 book status/rating ──┼─ Sync for BookOrbit ► /api/v1/koreader/plugin/page-stats
                      │                     /api/v1/koreader/plugin/book-states
 reading position ────┴─ Progress sync ───► /api/v1/koreader/syncs/progress
```

It syncs quietly, like Progress sync:

- when you close a book, and when the device goes to sleep, if it's online;
- a book closed while offline goes out when Wi-Fi comes back, or when you open the next book.

It never turns Wi-Fi on by itself and shows nothing while it does this. Only **Sync this book now** and the gesture action tell you what happened.

It sends only what's new. BookOrbit ignores reading it already has, so nothing is counted twice. A book's status goes out only when it changed; if it was changed in BookOrbit on a later day, BookOrbit keeps its own.

A book that isn't in your BookOrbit library isn't sent. BookOrbit lists it under **KOReader books to review**, where you can link it to a library book.

## Install

Download `bookorbitsync.koplugin-<version>.zip` from
[Releases](https://github.com/beauxClash/bookorbitsync.koplugin/releases) and unzip it into
KOReader's `plugins` folder, so that you get a `bookorbitsync.koplugin` folder there. Restart
KOReader.

Or install it from a plugin manager:

- **ZenPM** (ZenUI): add this as a source, then install Sync for BookOrbit from it:

  ```
  https://raw.githubusercontent.com/beauxClash/bookorbitsync.koplugin/main
  ```

- **App Store plugin**: search for it; the repository carries the `koreader-plugin` topic.

## Setup

1. Open a book, then **Tools → Sync for BookOrbit → Sign in**. Use the server address and the KOReader username and password from BookOrbit's settings (Settings → KOReader). You don't need to do this if another BookOrbit plugin is already signed in on the device: they share one login.
2. Tap **Use BookOrbit for Progress sync**. This sets KOReader's Progress sync to your BookOrbit server and login and turns on its automatic sync.

On a Kindle or Kobo, set **Settings → Network → Action when Wi-Fi is off** to *turn on*, or KOReader's Progress sync won't sync automatically.

## Menu

Everything is under **Tools → Sync for BookOrbit**, right below Progress sync:

- **Sign in** (shows who is signed in)
- **Sync automatically** (on by default)
- **Sync this book now**
- **Use BookOrbit for Progress sync**
- the time and result of the last sync

Gesture action: **Sync book with BookOrbit**, for a gesture you set in KOReader's gesture manager.

## Files it keeps

- `koreader/settings/bookorbitsync.lua`: per book, the time of the newest reading sent and the last status sent; books waiting for Wi-Fi; the last result.
- The shared login is stored in KOReader's settings under `bookorbit` (server address, username, MD5 of the password, as KOReader's Progress sync stores it).

It only reads KOReader's statistics database; it never writes to it.

## Testing

`test/run.sh` needs Docker only; CI runs it on every pull request. It starts a throwaway BookOrbit 3.10.0 and tests:

1. the client and sync logic, headless, with KOReader's own LuaJIT, plus KOReader's own Progress sync client against BookOrbit;
2. the plugin in KOReader's desktop emulator (v2026.07.1), next to KOReader's statistics and Progress sync plugins. It signs in, sets up Progress sync, reads, closes the book, goes offline and comes back, and saves screenshots to `test/emulator/out/`.

## License

AGPL-3.0 ([LICENSE](LICENSE)), like KOReader and BookOrbit. See [CONTRIBUTING.md](CONTRIBUTING.md) for how changes and releases work.
