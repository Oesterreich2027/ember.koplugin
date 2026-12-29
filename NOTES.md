# Ember: project notes

Called Web pop-up (`webpopup.koplugin`) until 29 Dec 2026. Settings files (`webpopup.lua`, `webpopup_config.txt`), gesture
actions and the menu key keep the old name, so that nothing the user set gets lost.

Goal: a new web browser for KOReader on a Kindle Touch (D01200, 256 MB RAM),
built around a Readability-style extractor, with a pop-up window like
KOReader's Wikipedia lookup.

## Decisions
- Written from scratch. Not an adapter for webbrowser.koplugin, whose interface
  was not liked.
- All Lua, running on the Kindle itself. No server needed.
- `wp_dom.lua` and `wp_util.lua` started as copies from newsreader.koplugin,
  then were changed. The `wp_` prefix matters: KOReader plugins share one
  module namespace.
- Pages are fetched and converted in a subprocess, so a tap can cancel and the
  memory is freed afterwards.
- One button per search engine (the user's wish), no automatic switch to another one.
  Refusals bring the box back with the words. Bot checks are not worked around.
- Brave: API with the user's key, else its web page.
- The key lives in `webpopup_config.txt` in the settings folder, for editing by hand; not
  in the plugin's folder, which updates replace. A key saved by an older version is moved there.
- Wikipedia and its sister sites get the plugin's own name as User-Agent. They refuse
  programs posing as a browser (HTTP 429, "respect our robot policy", 28 Dec 2026).
- Images in pages are off as delivered. When on, the loading subprocess shrinks them and puts them in the
  page as base64 JPEGs, so the main process never holds the big originals. If the subprocess dies
  (out of memory?), the page is loaded again without images.
- Progress: the loading subprocess writes its state to a small temporary file, which the window reads once
  a second. LuaSocket gives no headers before the body, so the full size is not known.
- Pages over `big_page_mb` (also in the menu) stop and ask. The text version comes from Jina AI Reader (r.jina.ai, no key), as in
  webbrowser.koplugin, only when the user taps it. It answers in Markdown, hence `wp_markdown.lua`.
- Saved pages: HTML as delivered, or EPUB (the user's choice in the menu). `wp_epub.lua` writes it with KOReader's `ffi/archiver`.
- Text-only sites are the only case where addresses go to Jina without asking; the question says so.
- Copies of pages are files in `cache/ember`, not memory: 256 MB is little. Bookmarks always load anew, history uses the copy.
- Feeds are loaded only on request, one after the other; nothing runs in the background.
- Memory (29 Dec 2026, after the user saw random reboots): the subprocess may use 60 % of what is free (16 to 120 MB, `setrlimit`),
  and the system is told to end it first if memory runs out. Going over it asks the user, as with big pages. In the main process at most
  1 MB of pages is kept for Back; others come from their copy. The old page is freed before the new one is laid out.
  Measured in KOReader for Linux: no leak (level after a few pages: 57 MB, 43 before the first page). Peak of the subprocess for a
  1.5 MB page of links: 52 -> 35 MB, for 3.6 MB: 154 -> 111 MB. Whether this was the cause of the reboots isn't known.
- Wikipedia language choice: suggested, not wanted.
- Closing goes back to the search box (`session.home`, `goHome`), except when it all began with
  text or a link in a book: then back to the book.
- No JavaScript, forms or logins.
- Updates: `Update.REPO` names the GitHub repository. To release: raise `version` in `_meta.lua`, make the zip (one folder,
  `ember.koplugin/`, no subfolders, no tests), and attach it as `ember.koplugin.zip` to a release tagged `v<version>`. Tag and version must
  agree. KOReader's own HTTPS doesn't check certificates; the updater does, with `data/ca-bundle.crt`.
- Cookies: loading happens in a subprocess, which hands its cookies back with the
  result. Lasting ones are saved in `webpopup.lua`, session ones stay in memory.

## Files
- `main.lua`: menus, fetching, history, bookmarks, saving
- `wp_window.lua`: the pop-up window
- `wp_engine.lua`: address/search handling and page conversion
- `wp_cookies.lua`: cookie jar
- `wp_images.lua`: fetches and shrinks the images shown in pages
- `wp_logo.lua`, `ember.svg`: the logo in the title bars
- `ember.ttf`: the logo as a font with one character, for KOReader's menu, which only shows text. Made from
  `ember.svg` by `ember-logo/make_font.py` (next to the plugin folder)
- `wp_progress.lua`: the window with the bar while loading
- `wp_markdown.lua`: Markdown (from Jina AI Reader) to HTML
- `wp_update.lua`: updates from the newest GitHub release
- `wp_epub.lua`: writes a page as an EPUB
- `wp_feed.lua`: reads RSS and Atom, finds a page's feeds
- `wp_memory.lua`: the memory limit for loading
- `wp_store.lua`: copies of pages read, and the log of failures
- `wp_config.lua`: reads and writes `webpopup_config.txt`
- `wp_keyboard.lua`: Kindle Touch look-alike keyboard, for the pop-up's dialogs only.
  It subclasses KOReader's keyboard and re-lays its keys; if that ever fails, KOReader's
  own keyboard is used.
- `wp_dom.lua`, `wp_util.lua`: HTML parsing, extraction, clean-up
- `wp_charset.lua`, `encodings.dat`: older text encodings to UTF-8 (how the tables were made: `tests/make_encodings.py`)
- `tests/`: run `luajit tests/run.lua` from this folder (no network needed)

## Tested
- Offline tests, using stand-ins for KOReader's own modules.
- Real KOReader v2026.07.1 for Linux, off-screen at 600x800 with simulated taps:
  address box, links, page swipes, Back, page menu, text size, whole page,
  bookmarks, history, text selection, images, saving and opening a page,
  downloading a document, cancelling, and error messages.
- The keyboard, in the same KOReader at 600x800, 800x600 and 1264x1680: every kind of
  key, accents, caps lock, taps in the gaps, Enter, and switching it off.
- Live pages there: Wikipedia, OSnews, Hacker News, BBC, Ars Technica, GitHub.
- Startpage there too: a live search, and one where DuckDuckGo refused and Startpage took over.
- The search buttons there, at the same three sizes (they fit above the keyboard). Live, by
  tapping: Startpage and Wikipedia gave results; DuckDuckGo and Brave refused, and the box came back.
- Images there, at 25 and 50 %, grey and colour: Wikipedia, Ars Technica, BBC News; tapping one, and opening a saved page.
  `alphablitFrom` ended the process for some pairs of formats, hence `blitFrom` with `setPixelBlend`.
- Progress there, with a slow local site: KB, images, cancelling. Big pages there: Wikipedia's World War II (2 MB: cancel,
  load anyway, text only) and CNN (7 MB). Page sizes, 28 Dec 2026: BBC 0.4, The Verge 1.0, Spiegel 1.8 MB.
- Closing a page (button and X) and the history there: back to the search box; Quit leaves (Cancel, if the box was opened over a page).

- 29 Dec 2026, there too: read later (long press on a link, saving, opening the EPUB with images and contents, deleting),
  news (The Verge, BBC, heise, a dead feed), contents, finding, bookmark buttons at 600x800 and 1072x1448, copies from the
  history, a text-only site, the log.

## Not tested yet
- A successful search on Brave's web page from KOReader (only saved pages and stand-ins).
- Images on the Kindle: loading time and memory.
- The Kindle itself: speed, memory, e-ink refresh, real fingers.
- Brave search with a real key.
- Cookies and *Clear cookies* in real KOReader (offline tests only so far).

## Search engines tried
Plain requests as the plugin sends them, with curl, 28 Dec 2026:
- Brave's web page: good results and working further pages, but a CAPTCHA (HTTP 429) after about
  a dozen searches in a few minutes, and still on and off a quarter of an hour later. All three
  tries from real KOReader fell in that time and were refused. Its links are hidden behind search.brave.com/go/...; they
  lead to the site if the request names the results page as Referer, like a browser does.
  Without it a "Check this link" page with a plain link comes instead. Nothing is decoded.
- Startpage: relevant results. Asking for page 2 by address gives a bot check (Anubis) that needs JavaScript. Its own page buttons,
  small forms with hidden fields, just work (29 Dec 2026), so *More results* sends the form for the next page (`next_form`). It mixes in one hidden trap result for bots, which is left out.
- Ecosia (29 Dec 2026): 10 results a page, direct links, parts marked with data-test-id. Its firewall refuses curl (403) but not KOReader.
- searxng.shreven.org: every search gives a bot check that needs JavaScript. Not added.
- Tried 29 Dec 2026, not added: Mojeek (captcha that needs JavaScript), Qwant and lite.qwant.com (page without results, which
  JavaScript loads afterwards), Presearch (HTTP 530 twice, a fault on their side; may work another day).
- Bing: answers, but often with nonsense ("how to bake bread" gave garden furniture).
- Wiby: works and has a JSON address, but only knows small old-style sites. Not added.
- Marginalia: its shared public key was over its limit; would need an own key.
- Mojeek, Ecosia, Yep, DuckDuckGo Lite: bot check. Qwant, Swisscows: empty without
  JavaScript. Yahoo: HTTP 500. FrogFind: DuckDuckGo wasn't answering it.

## Known limits
- Jina AI Reader refused arstechnica.com without an account ("blocked due to previous abuse", 28 Dec 2026).
- Google search returns a page without results, with or without cookies: it needs
  JavaScript (checked with curl, 28 Dec 2026).
- DuckDuckGo's HTML search sets no cookies (same check), so they don't affect its
  refusals.
- Text in GB18030's four-byte characters, ISO-2022-JP and UTF-16 comes out garbled.
- Reddit: www and old send to a login page, .json 403, feeds gone or 429, Jina AI blocked, robots.txt forbids all (29 Dec 2026).
  `needsLogin` in `wp_engine.lua` answers without asking the site; remove it if that ever changes.
- About 80 popular sites were opened on 29 Dec 2026 in real KOReader. Refused: New York Times, Reuters, Forbes, text.npr.org, France 24,
  Stack Overflow, IMDb, Amazon, eBay, Serious Eats. Nothing without JavaScript: X, YouTube, Quora, Medium's front page, archive.org.
- Forums: checked with MobileRead (vBulletin) and GBAtemp (XenForo), 29 Dec 2026. phpbb.com and simplemachines.org refused (HTTP 403), so phpBB and SMF
  posts are only recognised by the numbering they are known to use. Writing posts, logging in and searching forums need forms.
- Front pages are recognised by at least 8 headlines that are links; without headings (Hacker News) the whole page is shown.
- The Guardian refused the connection (HTTP 403).
- DuckDuckGo sometimes answers and sometimes refuses (HTTP 202), "More results"
  especially.
