# Ember for KOReader

A fast, light web browser for old e-readers like the Kindle Touch.

Search the web and read pages in a pop-up window laid out like KOReader's Wikipedia lookup. It doesn't convert pages to EPUB automatically (only upon request).

Pages are reduced to their main text on the device. No server is needed; an outside service is only used if you choose it (see Big pages).

## Install
Copy the `ember.koplugin` folder into KOReader's `plugins` folder (Kindle: `koreader/plugins/`) and restart KOReader.
Coming from Web pop-up: delete the `webpopup.koplugin` folder. Settings, bookmarks, history and gestures stay.

## Update
*More settings* → *Check for updates* in the plugin's menu asks GitHub for the newest version, over Wi-Fi, and only when you tap it.
Before anything is replaced, the new version is loaded completely and checked (GitHub's certificate, checksum, contents).
KOReader then has to restart. Settings, bookmarks and saved pages stay. The version before is kept as `plugins/ember.koplugin.old`:
if the new one doesn't work, delete `ember.koplugin` and rename that folder back.

## Use
- Tools → **Ember** → *Search or go to address…*. Type words to search or an address (`example.com`).
- In a book, select text → **Search web**. Tap a web link → **Open in Ember**.
- Gesture manager: *Ember: search or go to address*, *reopen last page*, *saved pages*, *news*.

In the window:
- Tap a link to follow it. Tap the right or left side, or swipe, to turn pages of text.
- **Back**, **Search**, **More results** / **Save**, **Close**. The Ember icon next to the headline edits the current search or address.
- Closing a page or a list goes back to the search box; **Quit** there leaves the plugin. Opened over a page, the box has **Cancel** instead, which goes back to the page.
  If you started from text or a link in a book, closing goes back to the book.
- The menu icon (top left): reload, whole page / main text only, bookmark, text size, and what is described below.
- *Contents* lists the headings of a page; tap one to go there.
- *Find in page* marks a word or phrase; **Previous**, **Next** and **Done** then replace the bottom buttons.
- Long-press a link to save it for later, bookmark it, or look up its word. To select text that begins in a link, drag.
- Hold on text to select it, then look it up in the dictionary or Wikipedia, or search the web for it.
- Images appear as "▣ Image" links, or in the page if you turn that on (see Images). Tap one to view it full screen.
- PDF, EPUB and similar links can be downloaded and opened. Saved pages and downloads go to `Web pages` in your home folder.
- Long-press a bookmark in the *Bookmarks* list to rename or delete it.
- Your first bookmarks (4, or 0 to 6 as you choose) are buttons in the search box.

## Saved Pages
**Save** on a page, or a long press on a link and **Save for later**, puts the page on the *Saved Pages* list, to read offline.
Find the list in the search box, in a page's menu (top left) or under Tools → **Ember**.
Pages not opened yet are bold. Long-press an entry to remove it, with or without its file.
*Save pages as* in the plugin's menu chooses a **web page file** (HTML, as delivered) or an **EPUB book** with a table of
contents. Images are saved if they are shown in pages (see Images).

## News
*Follow news* in a page's menu follows that site, if it announces a feed (RSS or Atom). Or tap **News** → *Add a feed…* and
type the address of a site or feed. *All headlines* puts the newest of all feeds in one list. Feeds are only loaded when you open them.

## Pages read before
Pages stay on the device for 24 hours (0 to 72, in *More settings*; at most 40 pages or 12 MB). Opening one from the history needs
no download, nor does a link to a page read in the last half hour. An older copy says when it is from; *Reload* gets it anew.

## Keyboard
The pop-up's own dialogs use a keyboard that looks like the Kindle Touch's: numbers and signs are behind **123**, and
holding a letter shows its accents. Hold shift for caps lock, hold backspace to delete back to the start of the line.
Untick *Kindle-style keyboard* in the plugin's menu to get KOReader's own keyboard back (for other languages, say).

## Search
Each search engine has its own button. When you select text and choose **Search web**, you pick one there too.
- **DuckDuckGo** often refuses automatic searches if too many are made.
- **Startpage** gives results much like Google's.
- **Ecosia** shows its ordinary results, without the ads.
- **Brave** uses Brave's API if you have a key (see below). Without one it uses Brave's ordinary web page.
- **Wikipedia** searches Wikipedia only.

If an engine refuses, the box comes back with your words so you can tap another one.
**Go** and the Enter key open an address, or search with the engine you used last.

**▲** and **▼** under the text field step through your last 30 searches, so that you can change one and search again.
Tap *Previous searches* between them for the whole list; long-press one there to delete it, or use *Delete all*.

## Images
In the plugin's menu, *Images in pages* offers *Links only* (as delivered) or *Show images*, and the largest size:
25 % of the screen's height unless you choose another (5 to 75 %). Images are never wider than the text and never enlarged.
A page's own menu (top left) also has *Show images* / *Images as links*, which changes the setting and reloads the page.
- Pages with images take longer to load. At most 20 are shown, and loading them stops after about 30 seconds; the rest are links.
- SVG drawings, very large files and formats KOReader can't read stay links.
- An image that is itself a link opens that link, like in any browser. You can zoom in and out when looking at an image.

## Loading and big pages
While something loads, a window shows what is happening and a bar. Tap to cancel. Sites seldom say how big a page
is, so during the download the bar is only an estimate; the number of KB is exact.

Before loading a page over 1.5 MB the plugin asks what to do. *Ask before loading pages over 1.5 MB* in its menu
changes that limit (0.5 to 4 MB). The choices are:
- **Text only, by Jina AI**: Jina AI Reader, an outside service, fetches the page and sends back just its text and links.
  Ember only sends it the page's address. Without an account it allows about 20 pages a minute and refuses some sites.
- **Load it anyway**: up to 4 MB. Bigger pages can only be read as text.
- **Cancel**: back to where you were.

The same question comes when a page needs more memory than the device can spare.

A page's own menu (top left) also has *Text only, by Jina AI*, for any page.

*Always text only for this site* (there and in the question above) remembers a site. **Jina AI then gets the address of every
page you open there, without asking.** Undo it in the page's menu or in *More settings*.

## Config file
`webpopup_config.txt` in KOReader's settings folder (Kindle: `koreader/settings/`) is made when the plugin first starts.
Open it in any text editor and put your Brave Search API key after `brave_api_key =`. It works from the next search on.
`show_images` and `image_size` are the image settings above; `big_page_mb` is the size from which the plugin asks (0.5 to 4).
`save_as`, `text_only_sites`, `start_bookmarks`, `keep_pages_hours` and `log_failures` belong to the features above and below.
*Brave Search key* in the plugin's menu edits the same file. Updating the plugin leaves the file alone.

## Cookies
Cookies are kept and sent back like in any browser. Those with an expiry date are saved between sessions.
*Clear cookies* in the plugin's menu removes them all.

## Log
Pages that fail, or take over 30 seconds, are noted in `webpopup_log.txt` next to the config file: address, problem, seconds, and how
far loading got. A line with STOPPED means that KOReader
or the device went down while a page was loading. The log stays on the device and under 40 KB. Turn it off in *More settings*.

## What is shown of a page
Ember picks the article and leaves out menus, sidebars and the like. On front pages and blogs it shows all headlines,
in forums all threads of a section and all posts of a thread. Lists and threads with several pages have **Next page** at the end.
*Whole page* in the page's menu shows everything. Older encodings (Cyrillic, Japanese, Chinese, Korean, Greek and others) are understood.

## Limits
- Reddit only shows its pages after a login, so it doesn't work; Ember says so at once.
- No JavaScript, forms or logins. Pages that build their text with scripts show nothing.
- Google's search page needs JavaScript, so it doesn't work here.
- Pages over 4 MB can only be read as text (see above), and very long pages are cut at about 250 KB of text.

## Development
- `luajit tests/run.lua`: offline tests, with stand-ins for KOReader's modules
- `luajit tests/browse.lua "<address>" [full]`: convert one live page
- `luajit tests/browse.lua "<words>" 0 <ddg|startpage|ecosia|brave|wikipedia>`: one live search

`wp_dom.lua` and `wp_util.lua` come from newsreader.koplugin, with changes.

## Licence
AGPL-3.0, like KOReader: see [LICENSE](LICENSE).
