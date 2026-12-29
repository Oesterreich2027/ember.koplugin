-- Offline tests: luajit tests/run.lua
-- Runs the engine on small inputs, then main.lua and wp_window.lua with stand-ins for KOReader's modules.
local DIR = arg[0]:match("^(.*)/[^/]*$") or "."
package.path = DIR .. "/../?.lua;" .. DIR .. "/?.lua;" .. package.path
local n, failed = 0, 0
local function check(name, ok, got)
    n = n + 1
    if not ok then failed = failed + 1; print("FAIL " .. name, got) end
end
local function eq(name, got, want) check(name, got == want, tostring(got) .. "  (wanted " .. tostring(want) .. ")") end

-- ---------------------------------------------------------------- engine
local C, E = require("wp_util"), require("wp_engine")
for _, t in ipairs({
    { "a.html", "https://x.org/d/e.html", "https://x.org/d/a.html" }, { "../a", "https://x.org/d/e/f", "https://x.org/d/a" },
    { "?p=2", "https://x.org/d/e?p=1", "https://x.org/d/e?p=2" }, { "//y.org/z", "http://x.org/", "http://y.org/z" },
    { "/a?u=../b", "https://x.org/d", "https://x.org/a?u=../b" }, { "a", "https://x.org", "https://x.org/a" },
    { "mailto:a@b.c", "https://x.org", "mailto:a@b.c" }, { "../../..", "https://x.org/a/b/", "https://x.org/" },
}) do eq("absolutize " .. t[1], C.absolutize(t[1], t[2]), t[3]) end
for _, t in ipairs({
    { "example.com", "page", "https://example.com" }, { "http://a.b/c d", "page", "http://a.b/c%20d" },
    { "en.wikipedia.org/wiki/E_Ink", "page", "https://en.wikipedia.org/wiki/E_Ink" }, { "HTTPS://a.org/B", "page", "https://a.org/B" },
    { "e ink", "search" }, { "3.14", "search" }, { "what is node.js", "search" }, { "hello", "search" },
}) do
    local r = E.parseInput(t[1])
    eq("input " .. t[1], r.kind, t[2]); if t[3] then eq("input url " .. t[1], r.url, t[3]) end
end
eq("blank input", E.parseInput("  "), nil)
eq("ip address", E.parseInput("192.168.1.5:8080/x").url, "http://192.168.1.5:8080/x")
eq("not an ip address", E.parseInput("1.2.3.999").kind, "search")

local para = "<p>" .. ("This is a sentence of the article, with commas, and enough words to count. "):rep(3) .. "</p>"
local PAGE = '<html><head><title>Big Story</title><script>var a="<p>no</p>"</script></head><body><nav><a href="/x">MENU</a></nav>'
    .. '<div class="breadcrumb">CRUMBS</div><svg class="icon-nav"><path d="M0"/></svg><article><h1>Big Story</h1>' .. para:rep(5)
    .. '<p>See <a href="/more">more</a> and <a href="#top">top</a>.</p><img src="/pic.jpg" alt="A pic" width="600">'
    .. '</article><div id="comments">COMMENT TEXT</div><footer>FOOT</footer></body></html>'
local r = E.convert(PAGE, "https://site.org/a/b")
eq("mode", r.mode, "article"); eq("title", r.title, "Big Story"); eq("site", r.site, "site.org")
for _, w in ipairs({ "MENU", "CRUMBS", "COMMENT TEXT", "FOOT", "var a", "#top", "Big Story" }) do
    check("dropped " .. w, not r.html:find(w, 1, true))
end
check("link absolute", r.html:find('href="https://site.org/more"', 1, true))
check("image becomes a link", r.html:find('href="https://site.org/pic.jpg"', 1, true) and not r.html:find("<img", 1, true), r.html)
check("whole page keeps menu", E.convert(PAGE, "https://site.org/", "full").html:find("MENU", 1, true))
eq("script-only page", (E.convert('<html><body><div id="root"></div><script>x</script></body></html>', "https://a.b/")), nil)
local big = E.convert("<html><body><article>" .. para:rep(2000) .. "</article></body></html>", "https://a.b/")
check("long page truncated", big.truncated and #big.html <= 250 * 1024 and big.html:sub(-4) == "</p>")

r = E.convert((PAGE:gsub("<article>", [[<article data-mw='{"wt":"<ref>JUNK</ref> a=b"}' title="x > JUNK">]])), "https://a.b/")
check("> inside attributes", r.mode == "article" and not r.html:find("JUNK", 1, true), r.html)
r = E.convert((PAGE:gsub("<body>", '<body><div class="touchnav-wrapper">'):gsub("</body>", "</div></body>")), "https://a.b/")
check("misleading wrapper name", r and r.html:find("sentence of the article", 1, true) and not r.html:find("MENU", 1, true))

r = E.convert("<html><body><table><tr><td>" .. para .. "<table><tr><td>INNER</td></tr></table></td></tr></table></body></html>", "https://a.b/", "full")
local _, tables = r.html:gsub("<table", ""); eq("layout table flattened", tables, 1)
check("inner table kept", r.html:find("<table>%s*<tr>%s*<td>INNER</td>"), r.html)
r = E.convert("<html><body><table><tr><td>" .. para:rep(8) .. "</td></tr></table></body></html>", "https://a.b/", "full")
check("huge cell flattened", not r.html:find("<table", 1, true) and r.html:find("sentence of the article", 1, true))

-- links written without quotes or in capitals
for _, t in ipairs({
    { "<a href=/news/>", "https://a.b/news/" }, { "<a class=x href=c.html>", "https://a.b/d/c.html" }, { '<A HREF="c.html">', "https://a.b/d/c.html" },
    { "<A HREF=c.html?x=1&amp;y=2 TARGET=_blank>", "https://a.b/d/c.html?x=1&amp;y=2" }, { "<a href='c.html'>", "https://a.b/d/c.html" },
    { "<a\nhref = 'c.html'\n>", "https://a.b/d/c.html" }, { '<a disabled href="c.html"/>', "https://a.b/d/c.html" },
}) do
    local out = C.cleanBody(t[1] .. "LINK</A>", "https://a.b/d/e")
    eq("link " .. t[1], out, '<a href="' .. t[2] .. '">LINK</a>')
end
eq("attributes with quotes inside", C.normalizeAttrs([[ TITLE='say "hi"' checked data-x=a"b'c]]), [[ title='say "hi"' checked data-x='a"b&#39;c']])
check("unquoted image", C.cleanBody("<IMG SRC=/p.jpg ALT=Pic>", "https://a.b/", function() return nil, "link" end):find('href="https://a.b/p.jpg"', 1, true))
check("capital script removed", C.cleanBody("<SCRIPT>BAD</SCRIPT>ok", "https://a.b/") == "ok")
r = E.convert("<html><head><BASE HREF=https://c.d/sub/></head><body><a href=x/>X</a></body></html>", "https://a.b/", "full")
check("unquoted base", r.html:find('href="https://c.d/sub/x/"', 1, true), r.html)
local dom = require("wp_dom").parse("<body><a href=/news/>linktext</a>plain</body>")
eq("slash of an address doesn't close the link", dom.link, 8)

-- cookies
local Jar = require("wp_cookies")
local NOW = 1798490738 -- 28 Dec 2026 20:45:38 GMT
local jar = Jar.new()
jar:receive("a=1; expires=Tue, 29-Dec-2026 20:45:38 GMT; path=/; domain=.x.org; Secure, b=2; Path=/deep, c=3; Max-Age=60; Expires=Thu, 01 Jan 1970 00:00:00 GMT",
    "https://www.x.org/dir/page", NOW)
eq("joined cookies split", #jar:list(), 3)
eq("expiry date", jar:list()[1].expires, NOW + 86400)
eq("max-age wins", jar:list()[3].expires, NOW + 60)
eq("default path", jar:list()[3].path, "/dir")
eq("cookies by path, longest first", jar:header("https://www.x.org/dir/other", NOW), "c=3; a=1")
eq("path is not a mere prefix", jar:header("https://www.x.org/deeper", NOW), "a=1")
eq("domain cookie for another subdomain", jar:header("https://y.x.org:8080/deep", NOW), "a=1")
eq("not for lookalike domains", jar:header("https://badx.org/", NOW), nil)
eq("secure stays off http", jar:header("http://www.x.org/", NOW), nil)
eq("expired not sent", jar:header("https://www.x.org/dir/z", NOW + 61), "a=1")
eq("only dated ones are saved", #jar:list(true), 2)
eq("expired dropped on load", #Jar.new(jar:list(true), NOW + 61):list(), 1)
jar.changed = false
jar:receive("a=9; path=/; domain=x.org; secure", "https://www.x.org/", NOW)
check("replaced", jar.changed and #jar:list() == 3 and jar:header("https://x.org/", NOW) == "a=9")
jar:receive("a=; path=/; domain=x.org; expires=Thu, 01 Jan 1970 00:00:00 GMT; secure", "https://www.x.org/", NOW)
eq("deleted", #jar:list(), 2)
jar = Jar.new()
for _, h in ipairs({ "q=1; domain=other.org", "q=1; domain=org", "q=1; domain=co.uk", "q=1; secure", "nonsense" }) do
    jar:receive(h, h:find("uk") and "http://a.co.uk/" or "http://a.org/", NOW)
end
eq("bad cookies refused", #jar:list(), 0)
for i = 1, 40 do jar:receive("n" .. i .. "=1", "https://a.org/", NOW) end
check("per-site limit drops the oldest", #jar:list() == 30 and jar:list()[1].name == "n11")

local DDG = '<div><a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fa.org%2Fx%3Fy%3D1&amp;rut=1">A &amp; B</a>'
    .. '<a class="result__snippet" href="z">Some <b>text</b></a></div>'
    .. '<a rel="nofollow" class="result__a" href="https://duckduckgo.com/y.js?ad=1">AD</a>'
local env = { decode = require("minijson").decode, fetch = function() return DDG end }
r = E.search("q", 0, env)
eq("ddg engine", r.engine, "ddg"); eq("ddg count (ad skipped)", r.next_offset, 1)
check("ddg link", r.html:find('href="https://a.org/x?y=1"', 1, true) and r.html:find("A &amp; B", 1, true), r.html)
env.fetch = function(url)
    if url:find("wikipedia") then return '{"query":{"search":[{"title":"E Ink","snippet":"<b>E</b> x"}]}}' end
    return nil, "refused."
end
eq("wikipedia engine", E.search("q", 0, env, "wikipedia").engine, "wikipedia")
local nothing, refusal = E.search("q", 0, env, "ddg")
check("no silent switch to another engine", nothing == nil and refusal == "DuckDuckGo: refused.", refusal)
local BR = '<div class="snippet s" data-type="ad"><a href="https://ad.org/">x</a><div class="title t">AD</div></div>'
    .. '<div class="snippet s" data-pos="0" data-type="web"><a href="/go/v1/Ab_-1"><cite class="c"><!--[0-->https://<!--]-->www.b.org <span>  › x</span></cite>'
    .. '<div class="title t" title="B &amp; C">B &amp; C</div></a><div class="generic-snippet g"><div class="content line-clamp-dynamic c"><!--[-1--><!--]--><strong>Some</strong> words</div></div></div>'
local br_url
env.fetch = function(url) br_url = url; if url:find("search.brave") then return BR end; return nil, "refused." end
r = E.search("a b", 0, env, "brave")
eq("brave's page without a key", r.engine, "brave"); eq("brave next page", r.next_offset, 20)
check("brave result", r.html:find('href="https://search.brave.com/go/v1/Ab_-1">1. B &amp; C</a></p><p class="rh">b.org</p><p class="rs">Some words', 1, true), r.html)
check("brave ad left out", not r.html:find("AD", 1, true), r.html); eq("brave page known", r.url, br_url)
E.search("a b", 20, env, "brave"); check("brave second page", br_url:find("&offset=1", 1, true), br_url)
eq("referer for brave links", E.referer("https://search.brave.com/go/v1/x", "F"), "F"); eq("no referer elsewhere", E.referer("https://a.org/", "F"), nil)
local SP = '<div class="result h css-1"><a class="result-title x" href="/clev?event=1"><h2>Trap</h2></a></div>'
    .. '<div class="result h css-1"><a class="result-title x" href="https://trap.org/"><h2>Trap</h2></a></div>'
    .. '<div class="result css-1"><a href="https://b.org/" class="favicon-link"></a><a class="result-title x" href="https://b.org/?a=1&amp;b=2" rel="n">'
    .. '<style>.c{top:0}</style><h2 class="t">B &amp; C</h2></a><p class="description c">Some <b>words</b></p></div>'
local sp_page = SP
env.fetch = function(url)
    if url:find("startpage") then return sp_page end
    if url:find("wikipedia") then return '{"query":{"search":[{"title":"E Ink","snippet":"x"}]}}' end
    return nil, "refused."
end
r = E.search("q", 0, env, "startpage")
eq("startpage engine", r.engine, "startpage"); eq("startpage: no page buttons, no second page", r.next_offset, nil)
check("startpage result", r.html:find('href="https://b.org/?a=1&amp;b=2">1. B &amp; C</a>', 1, true) and r.html:find("Some words", 1, true), r.html)
check("startpage trap left out", not r.html:find("Trap", 1, true), r.html)
local function sp_form(p) return '<form action="/sp/search" method="post"><input type="hidden" name="sc" value="a/b"/><input type="hidden" name="query" value="q &amp; r"/><input type="hidden" name="page" value="' .. p .. '"/><button data-testid="pagination-button">' .. p .. '</button></form>' end
sp_page = SP .. '<form action="/do/settings"><input name="page" value="2"/></form>' .. sp_form(1) .. sp_form(2) .. sp_form(3)
r = E.search("q & r", 0, env, "startpage"); eq("startpage next page", r.next_offset, 1)
eq("startpage form", r.next_form.url .. " " .. r.next_form.body, "https://www.startpage.com/sp/search sc=a%2Fb&query=q%20%26%20r&page=2")
do
    local old, sent = env.fetch, nil
    env.fetch = function(url, _, _, limits) sent = { url, limits and limits.post }; return SP .. sp_form(1) .. sp_form(2) end
    r = E.search("q & r", 1, env, "startpage", r.next_form); env.fetch = old
    check("startpage second page", sent[1] == "https://www.startpage.com/sp/search" and sent[2]:find("&page=2", 1, true) and r.html:find("2. B &amp; C", 1, true))
    eq("startpage last page", r.next_offset, nil)
end
sp_page = "<p>Loading... Anubis could not load its JavaScript.</p>"
_, refusal = E.search("q", 0, env, "startpage"); eq("startpage bot check", refusal, "Startpage: refusing automatic searches for now.")
do
    local function part(kind, url, title) return '<div data-test-id="mainline-result-' .. kind .. '" class="w"><article><a data-test-id="result-link" tabindex="-1" href="' .. url .. '"><span>site</span></a><h2 data-test-id="result-title" class="t"> ' .. title .. ' </h2><div data-test-id="result-description" class="d"><!----><p class="x">Some <b>words</b></p></div></article></div>' end
    local EC, asked = part("ad", "https://www.bing.com/aclick", "Buy") .. part("web", "https://a.org/?x=1&amp;y=2", "A &amp; B") .. part("videos", "https://v.org/", "Video") .. part("web", "https://b.org/", "Second"), nil
    env.fetch = function(url) asked = url; return EC .. (url:find("p=1", 1, true) and "" or '<a data-test-id="next-button" href="/search?method=index&amp;q=q&amp;p=1" as="a">Next</a>') end
    r = E.search("a b", 0, env, "ecosia"); eq("ecosia address", asked, "https://www.ecosia.org/search?method=index&q=a%20b")
    check("ecosia results", r.html:find('href="https://a.org/?x=1&amp;y=2">1. A &amp; B</a>', 1, true) and r.html:find("2. Second", 1, true) and r.html:find("Some words", 1, true), r.html)
    check("ecosia: no ads or videos", not r.html:find("Buy", 1, true) and not r.html:find("Video", 1, true)); eq("ecosia next page", r.next_offset, 2)
    r = E.search("a b", 2, env, "ecosia", r.next_form); eq("ecosia second page", asked, "https://www.ecosia.org/search?method=index&q=q&p=1")
    check("ecosia numbering, last page", r.html:find("3. A", 1, true) and r.next_offset == nil)
end
env.fetch = function() return nil, "refused." end
local _none, why = E.search("q", 10, env, "ddg")
check("refusal is not 'no more results'", why:find("refused", 1, true), why)
env.fetch = function() return "<html></html>" end
_none, why = E.search("q", 10, env, "ddg"); eq("really no more", why, "No more results.")
env.brave_key = "K"
local seen
env.fetch = function(url, h) seen = h["X-Subscription-Token"]; return '{"web":{"results":[{"title":"T","url":"https://t.org/","description":"d"}]}}' end
r = E.search("q", 0, env, "brave"); eq("brave's API with a key", r.html:match('href="(.-)"'), "https://t.org/"); eq("brave key sent", seen, "K")
env.fetch = function() return nil, "HTTP error 422." end
_, refusal = E.search("q", 0, env, "brave"); check("wrong key mentioned", refusal:find("API key", 1, true), refusal)
do -- the file for editing by hand
    local Config, path = require("wp_config"), os.tmpname()
    local function put(s) local f = io.open(path, "wb"); f:write(s); f:close() end
    local function get() local f = io.open(path, "rb"); local s = f:read("*a"); f:close(); return s end
    os.remove(path); eq("no config file", next(Config.read(path)), nil)
    Config.set(path, "brave_api_key", ""); check("config file explains itself", get():find("# Your own Brave", 1, true)); eq("empty key is no key", Config.read(path).brave_api_key, nil)
    Config.set(path, "brave_api_key", "BSA1%1"); eq("key saved", Config.read(path).brave_api_key, "BSA1%1")
    local _, count = get():gsub("brave_api_key", ""); eq("one key line", count, 1); check("notes kept", get():find("# Get a key", 1, true))
    put("\239\187\191Brave_API_Key=\"BSA2\"\r\n# mine\r\nother = 1\r\n"); eq("edited in Notepad", Config.read(path).brave_api_key, "BSA2")
    Config.set(path, "brave_api_key", "BSA3"); check("rest of the file kept", Config.read(path).brave_api_key == "BSA3" and get():find("\r\n# mine\r\nother = 1\r\n", 1, true), get())
    put("# brave_api_key = no"); eq("a note is no key", Config.read(path).brave_api_key, nil)
    Config.set(path, "brave_api_key", "BSA4"); eq("key added", Config.read(path).brave_api_key, "BSA4"); check("note kept", get():find("# brave_api_key = no\n", 1, true))
    put("brave_api_key = K1\r\n"); Config.complete(path); local v = Config.read(path)
    check("older file gets the new settings", v.brave_api_key == "K1" and v.show_images == "no" and v.image_size == "25", get())
    local before = get(); Config.complete(path); eq("only once", get(), before)
    eq("images off by default", Config.imageSize(v), nil); v.show_images = "Yes"; eq("25 % by default", Config.imageSize(v), 25)
    v.image_size = "40 %"; eq("own size", Config.imageSize(v), 40); v.image_size = "900"; eq("not over 75", Config.imageSize(v), 75); v.image_size = "big"; eq("nonsense size", Config.imageSize(v), 25)
    os.remove(path)
end
do -- images in pages
    local I = require("wp_images")
    local function dim(s) local w, h = I.dimensions(s); return tostring(w) .. "x" .. tostring(h) end
    eq("png size", dim("\137PNG\r\n\26\n\0\0\0\13IHDR\0\0\2\88\0\0\1\44"), "600x300")
    eq("gif size", dim("GIF89a\88\2\44\1"), "600x300")
    eq("jpeg size", dim("\255\216\255\224\0\4ab\255\192\0\17\8\1\44\2\88\3"), "600x300")
    eq("webp size", dim("RIFF....WEBPVP8X\10\0\0\0\0\0\0\0\87\2\0\43\1\0"), "600x300")
    eq("not an image", dim("<html>"), "nilxnil")
    local function fit(...) local w, h = I.fit(...); return w .. "x" .. h end
    eq("height limit", fit(1000, 1000, 500, 200), "200x200"); eq("width limit", fit(1000, 100, 500, 200), "500x50"); eq("not enlarged", fit(50, 60, 500, 200), "50x60")
    local asked = {}
    local function load(u)
        table.insert(asked, u)
        if u:find("bad") then return nil end
        if u:find("dot") then return { src = "" } end
        return { src = "data:X", w = 300, h = u:find("small") and 20 or 150 }
    end
    local text = "<p>" .. ("Words and more words. "):rep(30) .. "</p>"
    local function page(imgs, l) return E.convert("<html><title>T</title><body>" .. text .. imgs .. "</body></html>", "https://a.b/", "full", l).html end
    local h = page('<img src="/one.jpg" alt="A &amp; B">', load)
    check("image in the page, tap opens it", h:find('<div class="img"><a href="https://a.b/one.jpg"><img src="data:X" alt="A &amp; B" style="width:300px;height:150px"/></a></div>', 1, true), h)
    h = page('<p>x <img src="/small.png"> y</p>', load); check("small image stays in its line", h:find('x <a href="https://a.b/small.png"><img', 1, true) and not h:find('class="img"', 1, true), h)
    h = page('<a href="/story"><img src="/two.jpg"></a>', load); check("image in a link keeps the link", h:find('<a href="https://a.b/story"><div class="img"><img', 1, true), h)
    h = page('<a href="/wiki/File:X.svg"><img src="/three.jpg"></a>', load); check("link to the image's page: opens the image", h:find('<a href="https://a.b/three.jpg"><img', 1, true) and not h:find("File:X", 1, true), h)
    h = page('<img src="/bad.jpg" alt="Alt"><img src="/v.svg"><img src="/dot.gif">', load)
    check("failed image is a link", h:find('<a href="https://a.b/bad.jpg">Image: Alt</a>', 1, true) and h:find('<a href="https://a.b/v.svg">Image</a>', 1, true) and not h:find("dot.gif", 1, true) and not h:find("wpimg", 1, true), h)
    asked = {}; local many = {}; for i = 1, 45 do many[i] = '<img src="/n' .. i .. '.jpg">' end
    h = page(table.concat(many), load); eq("at most 20 images", #asked, 20); check("then links", h:find("/n40.jpg", 1, true) and not h:find("/n41.jpg", 1, true))
    h = page('<img src="/one.jpg">'); check("links only without the option", not h:find("<img", 1, true) and h:find('href="https://a.b/one.jpg"', 1, true))
    local limits; local loader = I.loader{ fetch = function(_, _, _, l) limits = l; return "\137PNG\r\n\26\n\0\0\0\13IHDR\0\1\0\0\0\1\0\0" end, max_w = 9, max_h = 9 }
    eq("huge image refused", loader("u"), nil); check("image downloads are limited", limits.bytes < 4e6 and limits.total <= 15)
end
do
    local md = require("wp_markdown").toHtml
    eq("markdown heading", md("## A & B ##"), "<h2>A &amp; B</h2>"); eq("underlined heading", md("Title\n====="), "<h2>Title</h2>")
    eq("markdown link", md("[a [1]](https://x.y/z_(q)_r?a=1&b=2 \"t\")"), '<p><a href="https://x.y/z_(q)_r?a=1&amp;b=2">a [1]</a></p>')
    eq("images dropped", md("[![Image 1: x](https://i/1.png)](https://x.y/) t"), "<p> t</p>")
    eq("no tags from the text", md("<script>x</script>"), "<p>&lt;script&gt;x&lt;/script&gt;</p>")
    eq("nested list", (md("*   one\n    *   two\n*   three\n\nend"):gsub("\n", "")), "<ul><li>one<ul><li>two</li></ul></li><li>three</li></ul><p>end</p>")
    eq("table", (md("| a | b |\n| --- | --- |\n| 1 | 2 |"):gsub("\n", "")), "<table><tr><td>a</td><td>b</td></tr><tr><td>1</td><td>2</td></tr></table>")
    eq("long cells become lines", md("| a | |\n| --- | --- |\n| k | " .. ("x"):rep(90) .. " |"), "<p>a</p>\n<p>k | " .. ("x"):rep(90) .. "</p>")
    eq("code", md("```\na < b\n```"), "<pre>a &lt; b</pre>"); eq("snake_case kept", md("snake_case_name and _it_"), "<p>snake_case_name and <i>it</i></p>")
end
do -- feeds
    local F = require("wp_feed")
    local rss = '<?xml version="1.0"?><rss version="2.0"><channel><title>News &amp; more</title><link>https://n.org/</link><item><title><![CDATA[A <b>big</b> day]]></title><link>https://n.org/1?a=1&amp;b=2</link><pubDate>Tue, 29 Dec 2026 10:00:00 +0100</pubDate><description>&lt;p&gt;Text &amp;amp; more&lt;/p&gt;</description></item><item><title>Second</title><guid isPermaLink="true">https://n.org/2</guid></item><item><title>No link</title></item></channel></rss>'
    local feed = F.parse(rss, "https://n.org/feed"); check("is a feed", F.is(rss) and not F.is(PAGE)); eq("feed title", feed.title, "News & more"); eq("items with a link", #feed.items, 2)
    local it = feed.items[1]; eq("item title", it.title, "A big day"); eq("item link", it.url, "https://n.org/1?a=1&b=2"); eq("item text", it.summary, "Text & more"); eq("rss date", it.date, 1798534800); eq("guid as link", feed.items[2].url, "https://n.org/2")
    local atom = '<feed xmlns="http://www.w3.org/2005/Atom"><title>Atom</title><link rel="self" href="https://m.org/atom"/><entry><title type="html">E &amp;lt; F</title><link rel="edit" href="/no"/><link rel="alternate" href="/e1"/><updated>2026-12-29T09:00:00Z</updated><content>Body</content></entry></feed>'
    feed = F.parse(atom, "https://m.org/atom"); eq("atom link", feed.items[1].url, "https://m.org/e1"); eq("atom date", feed.items[1].date, 1798534800); eq("same moment", F.date("29 Dec 2026 04:00 EST"), 1798534800)
    eq("no date", F.date("yesterday"), nil); local html = F.toHtml({ { title = "<x>", url = 'https://a/"', summary = "" } }); check("headline is safe", html:find("&lt;x&gt;", 1, true) and html:find("&quot;", 1, true), html)
    local found = F.find('<LINK rel=alternate type="application/rss+xml" title="Comments" href="/c"><link rel="alternate" type="application/atom+xml" title="All" href="/all.xml">', "https://m.org/x"); check("announced feed", #found == 1 and found[1].url == "https://m.org/all.xml")
end
do -- epub
    local names, files = {}, {}
    local zip = { add = function(_, n, c, s) table.insert(names, n .. (s and "!" or "")); files[n] = c; return true end, close = function() return true end }
    local page = { title = "A & B", url = "https://a.org/?x=1&y=2", site = "a.org", lang = "de", html = '<h2>One</h2><p>x<br>y</p><h3></h3><h3>Two</h3><img src="data:image/jpeg;base64,/9j/" alt="Alt" style="w"/><img src="https://else/x.jpg">' }
    check("epub written", require("wp_epub").write(zip, page, "2026-12-29")); eq("epub files", table.concat(names, " "), "mimetype! META-INF/container.xml OEBPS/content.opf OEBPS/toc.ncx OEBPS/style.css OEBPS/page.html OEBPS/images/1.jpg!")
    local h = files["OEBPS/page.html"]; check("epub text", h:find('<h2 id="ember1">One</h2><p>x<br/>y</p>', 1, true) and h:find('<img src="images/1.jpg" alt="Alt"/>', 1, true) and not h:find("else", 1, true), h)
    eq("epub picture", files["OEBPS/images/1.jpg"], "\255\216\255"); eq("epub contents", select(2, files["OEBPS/toc.ncx"]:gsub("<navPoint", "")), 3)
    check("epub details", files["OEBPS/content.opf"]:find("<dc:title>A &amp; B</dc:title><dc:creator>a.org</dc:creator>", 1, true) and files["OEBPS/content.opf"]:find("<dc:language>de<", 1, true))
end
eq("pdf by address", E.load("https://a.b/c.pdf?x", nil, nil).document, "pdf")
eq("pdf by type", E.load("https://a.b/c", nil, function() return "x", { content_type = "application/pdf" } end).document, "pdf")
check("image", E.load("https://a.b/c", nil, function() return "x", { content_type = "image/png" } end).image)

-- -------------------------------------------------- stand-ins for KOReader
local shown, closed, messages = {}, {}, {}
local store, tmp = {}, os.tmpname(); os.remove(tmp); os.execute("mkdir -p '" .. tmp .. "'")
local function class(kind)
    local cls = { kind = kind }
    function cls:extend(o) o = o or {}; return setmetatable(o, { __index = self }) end
    function cls:new(o) o = self.extend(self, o); if o.init then o:init() end; return o end
    function cls.getSize() return { w = 100, h = 30 } end
    function cls.getHeight() return 40 end
    return cls
end
local function settingsObj(t)
    return { readSetting = function(_, k) return t[k] end, saveSetting = function(_, k, v) t[k] = v end,
        delSetting = function(_, k) t[k] = nil end, nilOrTrue = function(_, k) return t[k] ~= false end,
        flipNilOrTrue = function(_, k) if t[k] == false then t[k] = nil else t[k] = false end end, flush = function() end }
end
G_reader_settings = settingsObj({ home_dir = tmp })
local Geom = class("geom")
local screen = { getWidth = function() return 600 end, getHeight = function() return 800 end, scaleBySize = function(_, x) return x end }
local ScrollHtml = class("scrollhtml")
function ScrollHtml:init() self.htmlbox_widget = { page_number = 1, page_count = 9, setPageNumber = function(b, p) b.page_number = p end, freeBb = function() end,
    getLinkByPosition = function(_, p) return p end, document = { getToc = function() return { { title = "One", page = 1, depth = 1 }, { title = "Two", page = 4, depth = 2 } } end,
        openPage = function(_, n) return { close = function() end, searchPageText = function(_, s) if s == "See" and (n == 2 or n == 7) then return { { ul_x = 1, ll_x = 1, ul_y = 2, ur_y = 2, ur_x = 9, lr_x = 9, ll_y = 8, lr_y = 8 } } end end } end } } end
function ScrollHtml:_updateScrollBar() end
function ScrollHtml:scrollText(d) local b = self.htmlbox_widget; b.page_number = b.page_number + d end
function ScrollHtml:scrollToRatio(x) local b = self.htmlbox_widget; b.page_number = 1 + math.floor(b.page_count * x) end
local Input = class("inputdialog")
function Input:onShowKeyboard() end
function Input:getInputText() return self.input end
function Input:setInputText(t) self.input = t end
Input.button_table = { getButtonById = function() return { setText = function(_, t) Input.shown_label = t end } end }
local Info = class("info"); function Info:init() table.insert(messages, self.text) end
local MenuW = class("menu"); function MenuW:switchItemTable(_, t) self.item_table = t end
local InputContainer = class("inputcontainer")
local web = {} -- url -> { code, headers, body }
local requests = {}
local attrs = function(p, what)
    local h = io.popen("stat -c %F '" .. p .. "' 2>/dev/null"); local k = h:read("*l"); h:close()
    if not k then return nil end
    local mode = k:find("directory") and "directory" or "file"
    if what then return mode end
    h = io.popen("stat -c '%Y %s' '" .. p .. "'"); local time, size = h:read("*n", "*n"); h:close()
    return { mode = mode, modification = time, size = size }
end
local function dir(p)
    local h = io.popen("ls -a '" .. p .. "'"); local names = {}; for l in h:lines() do names[#names + 1] = l end; h:close()
    local i = 0; return function() i = i + 1; return names[i] end
end
local die = 0 -- how many subprocesses are to fail
local mods = {
    ["ffi/blitbuffer"] = {}, device = { screen = screen, input = { group = { Back = "Back" } }, hasKeys = function() return true end,
        isTouchDevice = function() return true end, hasColorScreen = function() return false end },
    ["ui/font"] = { getFace = function() return {} end }, ["ui/geometry"] = Geom, ["ui/size"] = { border = { window = 2 },
        margin = { default = 5 }, padding = { large = 10, default = 5, small = 2 }, radius = { window = 7 } },
    ["ui/widget/scrollhtmlwidget"] = ScrollHtml, ["ui/widget/inputdialog"] = Input, ["ui/widget/infomessage"] = Info,
    ["ui/widget/menu"] = MenuW, ["ui/widget/container/inputcontainer"] = InputContainer,
    ["ui/uimanager"] = { forceRePaint = function() end, nextTick = function(_, f) f() end, show = function(_, w) table.insert(shown, w) end, close = function(_, w) closed[w] = true
        if w.onCloseWidget then w:onCloseWidget() end end, setDirty = function(_, _w, f) if type(f) == "function" then f() end end },
    datastorage = { getSettingsDir = function() return tmp end, getFullDataDir = function() return tmp end, getDataDir = function() return tmp end },
    dispatcher = { registerAction = function() end }, ["ui/event"] = { new = function(_, ...) return { ... } end },
    json = require("minijson"), luasettings = { open = function() return settingsObj(store) end },
    ["ui/network/manager"] = { runWhenOnline = function(_, f) f() end },
    ["ui/trapper"] = { wrap = function(_, f) f() end, dismissableRunInSubprocess = function(_, f) if die > 0 then die = die - 1; return true end; return true, f() end },
    ["libs/libkoreader-lfs"] = { attributes = attrs, dir = dir, mkdir = function(p) os.execute("mkdir -p '" .. p .. "'") end }, logger = { warn = function() end },
    ltn12 = { source = { string = function(s) return s end } }, socket = { gettime = os.clock, skip = function(k, ...) return select(k + 1, ...) end },
    socketutil = { set_timeout = function() end, reset_timeout = function() end,
        table_sink = function(t) return function(c) if c then t[#t + 1] = c end return 1 end end,
        file_sink = function(h) return function(c) if c then return h:write(c) end h:close() return 1 end end },
    util = { cleanupSelectedText = function(s) return C.trim(s) end, fixUtf8 = function(s) return s end,
        getSafeFilename = function(s) return s end, makePath = function(p) os.execute("mkdir -p '" .. p .. "'") end },
    gettext = function(s) return s end,
    ["ffi/util"] = { template = function(s, ...) local a = { ... }; return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end)) end },
    ["socket.http"] = { request = function(q)
        table.insert(requests, q)
        local p = web[q.url]
        if not p then return nil, "host not found" end
        local pos, ok = 1, true
        while ok and pos <= #p[3] do ok = q.sink(p[3]:sub(pos, pos + 2047)); pos = pos + 2048 end
        if ok then q.sink(nil) end
        return 1, p[1], p[2], "HTTP " .. p[1]
    end },
}
local TW = class("textwidget"); function TW:isTruncated() return #self.text > 40 end
for _, w in ipairs({ "buttontable", "iconbutton", "overlapgroup", "titlebar", "verticalgroup", "verticalspan",
    "buttondialog", "confirmbox", "spinwidget", "container/centercontainer", "container/framecontainer", "container/widgetcontainer" }) do
    mods["ui/widget/" .. w] = class(w)
end
mods["ui/widget/textwidget"] = TW
mods["wp_logo"] = { char = "*", add = function() end, onButton = function() end }
Input.init = Input.init or function() end
mods["wp_progress"] = class("progress")
local reports = {}
mods["wp_progress"].set = function(w, _, s) w.status = s end
mods["wp_progress"].reporter = function() return function(p, s) table.insert(reports, { p, s }) end end
mods["wp_keyboard"] = { InputText = "kindle" } -- drawn by KOReader itself: can only be tested there
mods["ui/gesturerange"] = class("gesturerange")
for k, v in pairs(mods) do package.loaded[k] = v end

InputContainer.key_events = {}
local Plugin = dofile(DIR .. "/../main.lua")
local menu_items, events = {}, {}
local opened
local ui = { menu = { registerToMainMenu = function(_, p) p:addToMainMenu(menu_items) end },
    handleEvent = function(_, e) table.insert(events, e) end, document = {}, switchDocument = function(_, f) opened = f end }
store.brave_key = "OLD" -- as saved by earlier versions
local plugin = Plugin:new({ ui = ui })
local function last() local i = #shown; while shown[i].kind == "progress" or shown[i].file and shown[i].message do i = i - 1 end; return shown[i] end
local function press(w, label)
    for _, exact in ipairs({ true, false }) do for _, row in ipairs(w.buttons) do for _, b in ipairs(row) do
        if b.text == label or not exact and b.text:find(label, 1, true) then if b.enabled ~= false then b.callback() end; return b end
    end end end
    error("no button " .. label)
end

web["https://html.duckduckgo.com/html/?q=cats"] = { 200, {}, DDG }
web["https://a.org/x?y=1"] = { 302, { location = "../story", ["set-cookie"] = "s=1; Path=/" }, "" }
web["https://a.org/story"] = { 200, { ["content-type"] = "text/html", ["set-cookie"] = "keep=2; Max-Age=9999; Path=/" }, PAGE }
web["https://a.org/more"] = { 200, { ["content-type"] = "text/html" }, (PAGE:gsub("Big Story", "Second")) }
web["https://a.org/doc.pdf"] = { 200, { ["content-type"] = "application/pdf" }, "%PDF-1" }

local Config, config_file = require("wp_config"), tmp .. "/webpopup_config.txt"
check("old key moved to the file", Config.read(config_file).brave_api_key == "OLD" and store.brave_key == nil)
plugin:askBraveKey(); eq("key shown", last().input, "OLD"); last().input = " NEW "; press(last(), "Save")
eq("key from the menu is in the file", Config.read(config_file).brave_api_key, "NEW")
web["https://api.search.brave.com/res/v1/web/search?count=20&q=k&offset=0"] = { 200, {}, '{"web":{"results":[{"title":"T","url":"https://t.org/","description":"d"}]}}' }
plugin:onWebPopupSearch(); last().input = "k"; press(last(), "Brave"); eq("brave button uses the key", requests[#requests].headers["X-Subscription-Token"], "NEW")
do
    web["https://f.org/next"] = { 302, { location = "/done" }, "" }; web["https://f.org/done"] = { 200, {}, "ok" }
    local body = plugin.fetch("https://f.org/next", { ["Content-Type"] = "x" }, nil, { post = "a=1&b=2" })
    local a, b = requests[#requests - 1], requests[#requests]
    check("form sent", body == "ok" and a.method == "POST" and a.headers["Content-Length"] == "7" and a.source and a.headers["Content-Type"] == "x")
    check("form not sent on", b.method == "GET" and not b.source and not b.headers["Content-Length"] and not b.headers["Content-Type"])
end
eq("back disabled at first", press(last(), "Back").enabled, false)
Config.set(config_file, "brave_api_key", ""); store.engine = nil
for _, item in ipairs(menu_items.webpopup.sub_item_table) do if item.text_func and item.text_func():find("Images", 1, true) then
    eq("menu: links only", item.text_func(), "Images in pages: links only")
    local sub = item.sub_item_table; sub[2].callback(); check("menu: on", sub[2].checked_func() and not sub[1].checked_func())
    sub[3].callback(); last().callback({ value = 40 }); eq("menu: size", item.text_func(), "Images in pages: up to 40 % of the screen"); sub[1].callback()
    eq("menu: off again", Config.read(config_file).show_images, "no")
end end
plugin:onWebPopupSearch(); eq("Kindle keyboard by default", last().inputtext_class, "kindle")
for _, item in ipairs(menu_items.webpopup.sub_item_table) do if item.text == "Kindle-style keyboard" then
    item.callback(); plugin:onWebPopupSearch(); eq("KOReader's keyboard when off", last().inputtext_class, nil); item.callback()
end end
plugin:onWebPopupSearch(); last().input = "cats"; press(last(), "Go")
local w1 = last()
eq("results window", w1.headline, "cats"); eq("results smaller than page", w1.large, false)
w1.on_link("https://a.org/x?y=1")
local w2 = last()
eq("page opened through redirect", w2.headline, "Big Story"); check("results replaced", closed[w1])
eq("redirect cookie sent back", requests[#requests].headers.Cookie, "s=1")
w2:onSwipe(nil, { direction = "west" }); w2:onSwipe(nil, { direction = "west" })
w2.on_link("https://a.org/more"); eq("second page", last().headline, "Second")
eq("cookies kept between pages", requests[#requests].headers.Cookie, "s=1; keep=2")
check("only the lasting cookie is saved", #store.cookies == 1 and store.cookies[1].name == "keep")
local before = #requests
press(last(), "Back"); eq("back", last().headline, "Big Story"); eq("back keeps the place", last():getTextPage(), 3)
eq("back needs no network", #requests, before)
last().on_menu(); press(last(), "Forward"); eq("forward", last().headline, "Second")
last().on_menu(); press(last(), "Add bookmark"); eq("bookmarked", store.bookmarks[1].url, "https://a.org/more")
eq("history", #store.history, 2)
local pagewin = shown[#shown - 2]
pagewin.on_menu(); press(last(), "Whole page")
check("whole page view", last().html and last().html:find("MENU", 1, true))
last().on_menu(); press(last(), "Larger text"); eq("font size", store.font_size, 22)
last().on_text(" word "); press(last(), "Dictionary"); eq("dictionary lookup", events[1][1] .. events[1][2], "LookupWordword")
local win; for i = #shown, 1, -1 do if shown[i].getTextPage then win = shown[i]; break end end
press(win, "Save"); check("saved file", last().text and last().text:find("Second.html", 1, true), last().text)
last().ok_callback(); check("opened saved page", opened and attrs(opened, "mode") == "file"); check("window closed when opening", closed[win])
plugin:onWebPopupReopen(); check("reopen", last().headline == "Second")
last().on_link("https://a.org/doc.pdf"); last().ok_callback()
check("document downloaded", last().text:find("doc.pdf", 1, true) and attrs(tmp .. "/Web pages/doc.pdf", "mode") == "file"
    and not attrs(tmp .. "/Web pages/doc.pdf.part", "mode"), last().text)
plugin:openUrl("https://nowhere.example/"); check("network error shown", messages[#messages]:find("Connection failed", 1, true), messages[#messages])
plugin:openUrl("mailto:x@y.z"); check("odd link refused", messages[#messages]:find("can't be opened", 1, true))
web["https://html.duckduckgo.com/html/?q=dogs"] = { 202, {}, "" }
plugin:onWebPopupSearch(); last().input = "dogs"; press(last(), "DuckDuckGo")
check("refusal shown", messages[#messages]:find("DuckDuckGo: The site refused", 1, true), messages[#messages])
local again = shown[#shown - 1]; eq("words kept for another try", again.input, "dogs")
web["https://search.brave.com/search?q=dogs"] = { 200, {}, BR }
web["https://search.brave.com/go/v1/Ab_-1"] = { 302, { location = "https://a.org/more" }, "" }
press(again, "Brave"); eq("brave button without a key", last().title, "Brave"); last().on_link("https://search.brave.com/go/v1/Ab_-1")
eq("brave link opened", last().headline, "Second")
eq("brave told where the link was", requests[#requests - 1].headers.Referer, "https://search.brave.com/search?q=dogs")
eq("last engine remembered", store.engine, "brave")
eq("the site isn't told", requests[#requests].headers.Referer, nil); eq("real address in history", store.history[1].url, "https://a.org/more")
plugin:openUrl("https://en.wikipedia.org/wiki/X"); check("wikipedia is told our name", requests[#requests].headers["User-Agent"]:find("^ember"))
plugin:openUrl("https://en.wikipedia.org.evil.net/"); check("others are not", requests[#requests].headers["User-Agent"]:find("^Mozilla"))
web["https://a.org/refuses"] = { 403, { ["set-cookie"] = "after403=1; Path=/" }, "" }
plugin:openUrl("https://a.org/refuses"); plugin:openUrl("https://a.org/refuses")
check("cookies kept from refused pages", requests[#requests].headers.Cookie:find("after403=1", 1, true))
local clear; for _, item in ipairs(menu_items.webpopup.sub_item_table) do if item.text == "Clear cookies" then clear = item end end
eq("can clear cookies", clear.enabled_func(), true); clear.callback()
check("cookies cleared", clear.enabled_func() == false and #store.cookies == 0)
plugin:showList("bookmarks"); local list = last(); eq("bookmark list", list.item_table[1].text, "Second")
list.onMenuHold(list, list.item_table[1]); press(last(), "Rename"); last().getInputText = function() return "  " end; press(last(), "Rename"); eq("no empty name", store.bookmarks[1].title, "Second")
last().getInputText = function() return " My page " end; press(last(), "Rename"); eq("bookmark renamed", store.bookmarks[1].title .. " " .. store.bookmarks[1].url, "My page https://a.org/more"); eq("still one bookmark", #store.bookmarks, 1)
list.onMenuHold(list, list.item_table[1]); press(last(), "Delete"); eq("bookmark deleted", #store.bookmarks, 0)

-- closing goes back to the search box
local function isBox(w) return w.description == "Search the web or enter an address" and not closed[w] end
local function menuItem(name) for _, item in ipairs(menu_items.webpopup.sub_item_table) do if item.text == name then return item.callback() end end error(name) end
plugin:onWebPopupSearch(); last().input = "https://a.org/more"; press(last(), "Go"); local page = last(); eq("page open", page.headline, "Second")
press(page, "Search"); press(last(), "Cancel"); check("Cancel over a page leaves the page", not closed[page] and last().title ~= nil and not isBox(last()))
page:onClose(); check("closing a page: search box", closed[page] and isBox(last()))
local count = #shown; press(last(), "Quit"); eq("Quit in the box really closes", #shown, count)
menuItem("History"); local hist = last(); check("history open", hist.item_table); hist.close_callback(); check("closing history: search box", closed[hist] and isBox(last()))
press(last(), "Bookmarks"); check("no bookmarks: search box", isBox(shown[#shown - 1]) and messages[#messages]:find("No bookmarks", 1, true))
plugin:onWebPopupSearch(); last().input = "https://nowhere.example/x"; press(last(), "Go"); check("failed address: back in the box", isBox(shown[#shown - 1]) and shown[#shown - 1].input == "https://nowhere.example/x")
plugin:onWebPopupReopen(); page = last(); plugin:onCloseWidget(); check("KOReader closing the screen: no box", closed[page] and last() == page)
local external = {}; ui.link = { addToExternalLinkDialog = function(_, _k, f) external.make = f end }
Plugin:new({ ui = ui }); plugin:onWebPopupSearch(); press(last(), "Quit")
external.make({ external_link_dialog = {} }, "https://a.org/more").callback(); page = last(); page:onClose(); check("began in a book: back to the book", closed[page] and last() == page)

Config.set(config_file, "show_images", "yes"); die = 1
plugin:onWebPopupSearch(); last().input = "https://a.org/more"; press(last(), "Go")
check("loading died with images: page without them", last().headline == "Second" and not last().html:find("<img", 1, true), last().headline)
die = 2; plugin:openUrl("https://a.org/more"); check("died again: offers the text", last().title:find("too little free memory", 1, true)); press(last(), "Cancel"); die = 0
Config.set(config_file, "show_images", "no")
-- progress and big pages
for _, item in ipairs(menu_items.webpopup.sub_item_table) do local label = item.text_func and item.text_func() or ""; if label:find("Ask before", 1, true) then
    eq("menu: page limit", label, "Ask before loading pages over 1.5 MB")
    item.callback(); eq("picker starts there", last().value, 1.5); last().callback({ value = 2.3000000000000003 }); eq("menu: new limit", item.text_func(), "Ask before loading pages over 2.3 MB")
    eq("in the file", Config.read(config_file).big_page_mb, "2.3"); Config.set(config_file, "big_page_mb", "1.5")
end end
reports = {}; plugin:openUrl("https://a.org/more")
local all = {}; for _, rep in ipairs(reports) do table.insert(all, rep[2]); check("progress in range", rep[1] >= 0 and rep[1] <= 1) end; all = table.concat(all, "|")
check("progress stages", all:find("Connecting to a.org|", 1, true) and all:find("KB received", 1, true) and all:find("|Preparing the text", 1, true), all)
local big = "<!DOCTYPE html><title>Big</title><p>" .. ("word "):rep(400 * 1024) .. "</p>" -- 2 MB
web["https://a.org/big"] = { 200, { ["content-type"] = "text/html" }, big }
web["https://a.org/huge"] = { 200, { ["content-type"] = "text/html" }, big .. big .. big }
web["https://r.jina.ai/https://a.org/big"] = { 200, { ["content-type"] = "text/plain" }, "Title: Big one\n\nURL Source: https://a.org/big\n\nMarkdown Content:\n# Hello\n\nSome **bold** [link](https://a.org/more).[[2]](https://a.org/big#n2) [Up](https://a.org/big#top)\n" }
local before = last(); plugin:openUrl("https://a.org/big"); local ask = last()
check("big page asks", ask.title:find("more than 1.5 MB", 1, true) and #ask.buttons == 4, ask.title); check("page below stays", not closed[before])
local sent = #requests; press(ask, "Cancel"); check("cancel: back to the page", closed[ask] and last() == ask and not closed[before] and #requests == sent)
plugin:openUrl("https://a.org/big"); press(last(), "Load it anyway"); eq("loaded anyway", last().headline, "Big")
plugin:openUrl("https://a.org/big"); press(last(), "Text only"); eq("text version", last().headline, "Big one"); eq("asked Jina", requests[#requests].url, "https://r.jina.ai/https://a.org/big")
do local names = {}; for k in pairs(requests[#requests].headers) do table.insert(names, k) end; table.sort(names); eq("nothing personal sent to Jina", table.concat(names, " "), "Accept Accept-Language User-Agent X-Retain-Images") end
check("text version content", last().html:find('Some <b>bold</b> <a href="https://a.org/more">link</a>. Up</p>', 1, true) and last().html:find("made by Jina", 1, true), last().html)
eq("history has the page's own address", store.history[1].url, "https://a.org/big")
plugin:openUrl("https://a.org/huge"); press(last(), "Load it anyway"); check("huge page can't be loaded anyway", #last().buttons == 3 and last().title:find("4 MB", 1, true), last().title)
Config.set(config_file, "big_page_mb", "0.5")
plugin:openUrl("https://a.org/story"); check("small page doesn't ask", last().headline == "Big Story")
plugin:onWebPopupSearch(); last().input = "https://a.org/big"; press(last(), "Go"); last().tap_close_callback(); check("over a page: no box", not isBox(last()))
plugin:askEngine("dogs"); eq("five engines for selected text", #last().buttons[1] + #last().buttons[2], 5)
press(last(), "Startpage"); eq("selected text searched there", requests[#requests].url, "https://www.startpage.com/do/search?q=dogs")

-- the new things: read later, start page, copies, text-only sites, finding, contents, news, log
local function lines(path) local h = io.open(path); local s = h and h:read("*a") or ""; if h then h:close() end; return s end
local function pageWindow() for i = #shown, 1, -1 do if shown[i].getTextPage and not closed[shown[i]] then return shown[i] end end end
local Store = require("wp_store")
Config.set(config_file, "big_page_mb", "1.5")
plugin:openUrl("https://a.org/story"); local win2 = pageWindow()
store.later = nil; win2.on_link_hold("https://a.org/more", "word"); check("link menu", last().title:find("https://a.org/more", 1, true)); press(last(), "Save for later")
eq("saved for later", store.later[1].title, "Second"); check("page still there", pageWindow() == win2 and messages[#messages]:find("Saved for later", 1, true)); check("as a web page file", store.later[1].file:find("%.html$") and lines(store.later[1].file):find("Second", 1, true))
win2.on_link_hold("https://a.org/more", " word "); press(last(), "Look up"); press(last(), "Dictionary"); eq("word of a link looked up", events[#events][2], "word")
win2.text_widget.htmlbox_widget.hold_start_pos = { uri = "https://a.org/more" }; win2:onTextHeld("word"); check("long press on a link", last().title:find("a.org/more", 1, true)); win2:onTextHeld("two words"); eq("dragging selects text", last().title, "two words")
win2.on_link_hold("https://nowhere.example/z", "w"); press(last(), "Save for later"); check("saving fails: says so", messages[#messages]:find("Connection failed", 1, true)); eq("nothing added", #store.later, 1)
check("failure logged", lines(tmp .. "/webpopup_log.txt"):find("Connection failed[^\n]*https://nowhere.example/z"), lines(tmp .. "/webpopup_log.txt"))
plugin:showLater(); local later = last(); eq("not opened yet", later.item_table[1].bold, true); opened = nil; later.onMenuSelect(later, later.item_table[1]); eq("opens the file", opened, store.later[1].file); eq("marked", store.later[1].opened, true)
plugin:showLater(); later = last(); os.remove(store.later[1].file); later.onMenuSelect(later, later.item_table[1]); check("file gone: offers the web", last().text:find("is gone", 1, true))
plugin:showLater(); later = last(); later.onMenuHold(later, later.item_table[1]); press(last(), "Remove from the list"); eq("removed", #store.later, 0)

-- copies
plugin:openUrl("https://a.org/more"); before = #requests; plugin:showList("history"); local h3 = last(); h3.onMenuSelect(h3, h3.item_table[1]); eq("history needs no network", #requests, before); eq("copy shown", last().headline, "Second")
last().on_link("https://a.org/story"); eq("link read just now: copy", #requests, before)
last().on_menu(); press(last(), "Reload"); eq("reload loads", #requests, before + 1)
plugin:openUrl("https://a.org/more"); eq("typed address loads", #requests, before + 2)
local cdir = tmp .. "/cache/ember"; local kept = Store.load(cdir, "https://a.org/more article 0", 100); check("copy complete", kept and kept.title == "Second" and kept.site == "a.org" and kept.mode == "article" and kept.truncated == false, kept and kept.mode)
eq("too old", Store.load(cdir, "https://a.org/more article 0", -1), nil); eq("other key", Store.load(cdir, "x", 100), nil)
plugin:showList("history"); h3 = last(); h3.onMenuHold(h3, h3.item_table[1]); last().ok_callback(); eq("deleted with its history entry", Store.load(cdir, "https://a.org/more article 0", 100), nil)
Store.purge(cdir, -1); local left = 0; for name in dir(cdir) do if name:find("page") then left = left + 1 end end; eq("purged", left, 0)
Config.set(config_file, "keep_pages_hours", "0"); plugin:openUrl("https://a.org/more"); eq("none kept when off", Store.load(cdir, "https://a.org/more article 0", 100), nil); Config.set(config_file, "keep_pages_hours", "24")

-- text-only sites
web["https://r.jina.ai/https://a.org/more"] = { 200, { ["content-type"] = "text/plain" }, "Title: Plain\n\nMarkdown Content:\nHello you\n" }
last().on_menu(); press(last(), "Site always text only"); check("warns about Jina", last().text:find("Jina AI Reader", 1, true)); last().ok_callback(); eq("site in the file", Config.read(config_file).text_only_sites, "a.org"); eq("loaded as text", last().headline, "Plain")
check("subdomains too", Config.isTextSite(Config.read(config_file), "www.m.a.org") and not Config.isTextSite(Config.read(config_file), "aa.org"))
plugin:openUrl("https://a.org/doc.pdf"); check("documents stay direct", last().text:find("is a document", 1, true))
plugin:openUrl("https://a.org/story"); check("Jina fails: offers the page itself", last().text:find("Load the page itself", 1, true), last().text); last().ok_callback(); eq("page itself", last().headline, "Big Story")
last().on_menu(); press(last(), "Not always text only"); eq("off again", Config.read(config_file).text_only_sites, nil); eq("then loaded normally", last().headline, "Big Story")
plugin:openUrl("https://a.org/big"); press(last(), "Always text only for this site"); check("from the big page question", last().headline == "Big one" and Config.read(config_file).text_only_sites == "a.org"); plugin:setTextSite("www.a.org", false)

-- finding and contents
plugin:openUrl("https://a.org/story"); win2 = pageWindow(); win2.on_menu(); press(last(), "Find in page"); last().input = "nosuchword"; press(last(), "Find"); check("not found", messages[#messages]:find("isn't on this page", 1, true))
win2.on_menu(); press(last(), "Find in page"); eq("remembers the word", last().input, "nosuchword"); last().input = "See"; press(last(), "Find"); eq("first hit", win2:getTextPage(), 2); check("marked", #win2.text_widget.htmlbox_widget.highlight_rects == 1)
local bar = win2.button_area[1]; press(bar, "Next"); eq("next", win2:getTextPage(), 7); press(bar, "Next"); eq("round", win2:getTextPage(), 2); press(bar, "Previous"); eq("previous", win2:getTextPage(), 7)
press(bar, "Done"); check("buttons back", press(win2.button_area[1], "Back") and win2.text_widget.htmlbox_widget.highlight_rects == nil)
win2 = pageWindow(); win2.on_menu(); press(last(), "Contents"); local toc = last(); eq("contents", toc.item_table[2].text, "   Two"); toc.onMenuSelect(toc, toc.item_table[2]); eq("went there", win2:getTextPage(), 4)

-- news
local RSS = '<?xml version="1.0"?><rss><channel><title>%s</title><item><title>%s item</title><link>https://a.org/more</link><pubDate>Tue, 29 Dec 2026 10:00:00 +0100</pubDate></item><item><title>Own %s</title><link>https://a.org/%s</link></item></channel></rss>'
web["https://n.org/feed"] = { 200, { ["content-type"] = "application/rss+xml" }, RSS:format("One", "First", "1", "o1") }
web["https://m.org/feed"] = { 200, { ["content-type"] = "text/xml" }, RSS:format("Two", "Same", "2", "o2") }
web["https://n.org/"] = { 200, { ["content-type"] = "text/html" }, (PAGE:gsub("<head>", '<head><link rel="alternate" type="application/rss+xml" href="/feed">', 1)) }
if not web["https://n.org/"][3]:find("rss+xml", 1, true) then web["https://n.org/"][3] = '<link rel="alternate" type="application/rss+xml" href="/feed">' .. PAGE end
plugin:showNews(); eq("no feeds: only adding", #last().item_table, 1); local news = last(); news.onMenuSelect(news, news.item_table[1]); last().input = "n.org/"; press(last(), "Add"); eq("feed found through its site", store.feeds[1].url, "https://n.org/feed"); eq("its title", store.feeds[1].title, "One")
local listed; for i = #shown, 1, -1 do if shown[i].title == "News" and shown[i].item_table and not closed[shown[i]] then listed = shown[i]; break end end
check("the open list has it at once", listed and listed.item_table[1].text == "One", listed and listed.item_table[1].text); if listed then listed.close_callback() end
plugin:openUrl("https://m.org/feed"); eq("feed shown", last().headline, "Two"); check("headlines", last().html:find('<a href="https://a.org/more">Same item</a>', 1, true), last().html); last().on_menu(); press(last(), "Follow news"); eq("followed", store.feeds[1].title, "Two")
plugin:showNews(); news = last(); eq("all first", news.item_table[1].text, "All headlines"); news.onMenuSelect(news, news.item_table[1]); eq("all together", last().headline, "All headlines"); eq("same article once", select(2, last().html:gsub('class="r"', "")), 3)
last().on_link("https://a.org/more"); eq("headline opened", last().headline, "Second"); press(last(), "Back"); eq("back to the headlines", last().headline, "All headlines")
web["https://m.org/feed"] = nil; last().on_menu(); press(last(), "Reload"); check("a dead feed is named", last().html:find("Not loaded: Two", 1, true))
plugin:openUrl("https://n.org/"); last().on_menu(); press(last(), "Unfollow news"); eq("unfollowed", #store.feeds, 1); plugin:follow("https://a.org/more"); check("no feed there", messages[#messages]:find("No news feed", 1, true))

-- start page
store.bookmarks = {}; for i = 1, 6 do store.bookmarks[i] = { title = "Mark " .. i, url = "https://a.org/more" } end
plugin:onWebPopupSearch(); local box = last(); check("saved pages button", pcall(press, box, "Saved Pages")); plugin:onWebPopupSearch(); box = last(); check("bookmark buttons", press(box, "★ Mark 1") ~= nil); eq("bookmark opened", last().headline, "Second"); check("only as many as set", not pcall(press, box, "★ Mark 5"))
Config.set(config_file, "start_bookmarks", "0"); plugin:onWebPopupSearch(); check("none when off", not pcall(press, last(), "★ Mark 1")); press(last(), "Cancel")

-- other encodings, front pages and lists of posts
local Charset, E2 = require("wp_charset"), require("wp_engine")
eq("koi8-r", Charset.toUtf8("\226\201\194\204\201\207\212\197\203\193", "koi8-r"), "Библиотека")
eq("windows-1251", Charset.toUtf8("\207\240\232\226\229\242", "windows-1251"), "Привет")
eq("iso-8859-2", Charset.toUtf8("\163\243\100\188", "iso-8859-2"), "Łódź")
eq("windows-1253", Charset.toUtf8("\197\235\235\220\228\225", "windows-1253"), "Ελλάδα")
eq("iso-8859-9", Charset.toUtf8("\221\115\116\097\110\098\117\108\032\254", "iso-8859-9"), "İstanbul ş")
eq("shift_jis", Charset.toUtf8("\140\225\148\121\130\205\148\076\032\131\092\149\092\182\197", "shift_jis"), "吾輩は猫 ソ表ｶﾅ")
eq("euc-jp", Charset.toUtf8("\184\227\199\218\164\207\199\173\164\199\164\162\164\235\161\163\180\193\187\250\142\182\142\197", "euc-jp"), "吾輩は猫である。漢字ｶﾅ")
eq("gb2312", Charset.toUtf8("\188\242\204\229\214\208\206\196\163\172\196\227\186\195", "gb2312"), "简体中文，你好")
eq("big5", Charset.toUtf8("\193\099\197\233\164\164\164\229\165\092\175\224", "big5"), "繁體中文功能")
eq("euc-kr", Charset.toUtf8("\199\209\177\185\190\238\032\180\186\189\186", "euc-kr"), "한국어 뉴스")
eq("windows-1252", Charset.toUtf8("\099\097\102\233\032\147\120\148\032\128", "windows-1252"), "café “x” €")
eq("utf-8 stays", Charset.toUtf8("caf\195\169", "utf-8"), "caf\195\169"); eq("undeclared utf-8 stays", Charset.toUtf8("caf\195\169"), "caf\195\169"); eq("undeclared Western", Charset.toUtf8("caf\233 x"), "caf\195\169 x")
eq("a broken pair keeps the tag", Charset.toUtf8("\130<b>", "shift_jis"), "\239\191\189<b>"); eq("declared in the page", Charset.detect("text/html", '<META http-equiv=x content="text/html; charset=Shift_JIS">'), "shift_jis")
local filler = ("Some words, and some more of them for the text. "):rep(12)
local function posts(n, head) local out = {} for i = 1, n do out[i] = "<article>" .. head:gsub("N", i) .. "<div class='entry-content'><p>" .. filler .. "</p></div></article>" end return table.concat(out) end
local pg = E2.convert("<title>Blog</title><body><header><h1>Blog</h1></header><div id=content>" .. posts(4, "<header><h2><a href='/p/N'>Post number N</a></h2><span>by me</span></header>") .. "</div></body>", "https://b.org/")
check("titles of posts stay, with their links", pg.html:find('<a href="https://b.org/p/3">Post number 3</a>', 1, true)); check("not the rest of the header", not pg.html:find("by me", 1, true))
pg = E2.convert("<title>One</title><body><article><header><h1>One, longer title</h1><span>by me</span></header><p>" .. filler .. "</p><p>" .. filler .. "</p></article></body>", "https://b.org/p"); check("a single article as before", not pg.html:find("longer title", 1, true) and not pg.html:find("by me", 1, true))
local cards, menu = {}, {} for i = 1, 12 do cards[i] = "<div class=c" .. i .. "><h2><a href='/s/" .. i .. "'>Headline of story " .. i .. "</a></h2><p>Short text " .. i .. "</p></div>"; menu[i] = "<li><a href='/m/" .. i .. "'>Section " .. i .. "</a></li>" end
local front = "<title>News</title><body><div><ul>" .. table.concat(menu) .. "</ul></div><div>" .. table.concat(cards) .. "</div></body>"
pg = E2.convert(front, "https://n.org/"); check("front page: all headlines, no menu", pg.html:find("story 1<", 1, true) and pg.html:find("story 12<", 1, true) and not pg.html:find("Section 3", 1, true))
check("full page has the menu", E2.convert(front, "https://n.org/", "full").html:find("Section 3", 1, true))
pg = E2.convert("<title>D</title><body><div class='2-sidebars-inline'><main><h1>D</h1><p>" .. filler .. "</p></main></div><div class=sidebar>" .. filler:rep(2) .. "</div></body>", "https://d.org/"); check("main part in a 'sidebar' layout", pg.html:find("Some words", 1, true))
local function linked(h) return (E2.convert("<title>L</title><body><article><p>" .. filler .. "</p><p>" .. filler .. "</p><p>" .. h .. "</p></article></body>", "https://l.org/x").html) end
local lk = linked("<a href='/story'><span id=q><img src='/a.jpg' alt='Cat'></span></a>"); check("a picture in a link leads where the link does", lk:find('<a href="https://l.org/story">Image: Cat</a>', 1, true) and not lk:find("a.jpg", 1, true))
lk = linked("<a href='/story'><img src='/a.jpg' alt='Cat'>Read it</a>"); check("next to text: two links", lk:find('a.jpg">Image: Cat</a></p><a href="https://l.org/story">Read it</a>', 1, true))
check("Wikipedia: the picture itself", linked("<a href='https://en.wikipedia.org/wiki/File:Cat.jpg'><img src='/c.png'></a>"):find('https://l.org/c.png', 1, true))

eq("empty list items go", C.cleanBody("<ul><li><button>x</button></li><li>a</li></ul><ul><li> </li></ul>", "https://x.y/"), "<ul><li>a</li></ul>")

-- forums
do
    local rows, replies, news = {}, {}, {}
    for i = 1, 12 do rows[i] = "<tr><td><a href='t.php?t=" .. i .. "'>Thread title number " .. i .. "</a></td><td><a href='u.php'>someone</a> wrote the last reply</td></tr>" end
    for i = 1, 5 do replies[i] = "<div><table id='post" .. 100 + i .. "'><tr><td>Reply " .. i .. (i == 1 and filler:rep(3) or ".") .. "<img src='/i/smilies/smile.gif' alt=':)'><img src='/i/mr/statusicon/old.gif' alt='Old'></td></tr></table></div>" end
    for i = 1, 9 do news[i] = "<table><tr><td><strong><a href='/n/" .. i .. "'>News item number " .. i .. "</a></strong></td></tr><tr><td><div><p>" .. (i == 4 and filler:rep(2) or "Short.") .. "</p></div></td></tr></table>" end
    local login = "<form action=login><label>User name</label><input name=u><select><option>Lisbon</option></select></form>"
    local nav = "<a rel='next' href='t.php?t=1&amp;page=3'>&gt;</a><a rel='prev' href='t.php?t=1&amp;page=1'>&lt;</a><span>Page 2 of 7</span><a href='t.php?t=1&amp;page=7' title=\"Last Page - Results\">x</a>"
    local p = E2.convert("<title>F</title><body>" .. login .. "<form action=mod><table>" .. table.concat(rows) .. "</table></form></body>", "https://f.org/forum.php?f=1").html
    check("the threads in a form", p:find("number 1<", 1, true) and p:find("number 12<", 1, true)); check("not the login form", not p:find("User name", 1, true) and not p:find("Lisbon", 1, true))
    p = E2.convert("<title>T</title><body><div id=posts>" .. table.concat(replies) .. "</div>" .. nav .. "</body>", "https://f.org/t.php?t=1&page=2").html
    check("every short reply", p:find("Reply 2", 1, true) and p:find("Reply 5", 1, true)); check("smiley as text, no icons", p:find(":)", 1, true) and not p:find("Old", 1, true))
    check("page links", p:find('page=1">&#9665; Previous page</a> &nbsp; Page 2 of 7 &nbsp; <a href="https://f.org/t.php?t=1&amp;page=3">Next page &#9655;</a> &nbsp; <a href="https://f.org/t.php?t=1&amp;page=7">Last page', 1, true))
    -- XenForo
    local xf, titles = {}, {}
    for i = 1, 3 do xf[i] = "<article id='js-post-" .. i .. "'><a class='avatar avatar--m' href='/m'>Q</a><header class='message-attribution'><ul><li><time>Dec " .. i .. ", 2026</time></li><li>Share it</li></ul></header><div>Reply " .. i .. (i == 1 and filler:rep(3) or ".") .. "</div><img class='reaction-sprite' src='/r.gif' alt='Love'></article>" end
    p = E2.convert("<title>X</title><head><link rel='prev' href='/threads/x.1/'><link rel='next' href='/threads/x.1/page-3'></head><body><div>" .. table.concat(xf) .. "</div><a class='pageNavSimple-el pageNavSimple-el--current' title=x>\n2 of 5\n</a></body>", "https://x.org/threads/x.1/page-2").html
    check("XenForo: replies with dates", p:find("Reply 2", 1, true) and p:find("Dec 3, 2026", 1, true) and not p:find("Share it", 1, true) and not p:find("Love", 1, true) and not p:find(">Q<", 1, true))
    check("back to a first page without a number", p:find('<a href="https://x.org/threads/x.1/">&#9665; Previous page</a> &nbsp; Page 2 of 5 &nbsp; <a href="https://x.org/threads/x.1/page-3">', 1, true))
    for i = 1, 9 do titles[i] = "<div class='structItem'><div class='structItem-title'><a href='/threads/" .. i .. "/'>Thread title number " .. i .. "</a></div>by me</div>" end
    p = E2.convert("<title>X</title><body><div>Sign up, it is free</div><div>" .. table.concat(titles) .. "</div></body>", "https://x.org/forums/a.1/").html
    check("XenForo: only the list of threads", p:find("number 1<", 1, true) and p:find("number 9<", 1, true) and not p:find("Sign up", 1, true))
    eq("figures in one line", C.cleanBody("<dl><dt>Replies</dt> <dd>80</dd></dl> <dl><dt>Views:</dt><dd>15K</dd></dl><dl><dt>A</dt><dd>b</dd><dt>C</dt><dd>d</dd></dl>", "https://x.y/"), "<div>Replies: 80 \194\183 Views: 15K</div><dl><dt>A</dt><dd>b</dd><dt>C</dt><dd>d</dd></dl>")
    eq("thread titles", C.cleanBody('<div class="structItem-title" uix-href="/t"><a href="/t">T</a></div><div>x</div>', "https://x.y/"), '<h4><a href="https://x.y/t">T</a></h4><div>x</div>')
    eq("inline list", C.cleanBody("<ul class='listInline x'><li><b>me</b></li> <li> </li><li>today</li></ul><ul><li>stays</li></ul>", "https://x.y/"), "<div><b>me</b> \194\183 today</div><ul><li>stays</li></ul>")
    eq("lists of nothing", C.cleanBody("<ul><li><ul><li><i></i></li></ul></li></ul><p>a</p>", "https://x.y/"), "<p>a</p>")
    p = E2.convert("<title>S</title><body><div>" .. table.concat(news) .. "</div></body>", "https://f.org/").html; check("front page with bold headlines", p:find("number 1<", 1, true) and p:find("number 9<", 1, true))
    p = E2.convert("<title>A</title><head><link rel='next' href='/2026/next-article/'></head><body><article><p>" .. filler .. "</p><p>" .. filler .. "</p></article></body>", "https://b.org/a").html; check("a neighbouring article is no next page", not p:find("Next page", 1, true))
end

-- coded links, dictionary, Hacker News
check("links with coded slashes", C.cleanBody('<a href="https:&#x2F;&#x2F;a.org&#x2F;b?x=1&amp;y=2">A</a><a href="&#x2F;c">C</a>', "https://x.y/z/"):find('<a href="https://a.org/b?x=1&amp;y=2">A</a><a href="https://x.y/c">C</a>', 1, true))
do
    local p = E2.convert("<title>W</title><body><div><div id='dictionary-entry-1'><h1>ember</h1><div><span>a glowing fragment</span></div></div><div><p>" .. filler .. "</p></div></div></body>", "https://d.org/ember").html
    check("the definition, not the text below", p:find("a glowing fragment", 1, true) and not p:find("Some words", 1, true))
    local c = {}; for i = 1, 4 do c[i] = "<tr class='athing comtr' id='" .. i .. "'><td><a href='u'>me</a><div class='comment'><div class='commtext c00'>Comment " .. i .. "</div></div></td></tr>" end
    p = E2.convert("<title>H</title><body><table class='comment-tree'>" .. table.concat(c) .. "</table></body>", "https://h.org/item").html
    check("Hacker News: the comments", p:find("Comment 1", 1, true) and p:find("Comment 4", 1, true))
end

-- updates
do
    local U = require("wp_update")
    local repo = U.REPO; U.REPO = "me/ember"
    for _, v in ipairs({ { "1.10", "1.9.2", true }, { "1.0.0", "1.0", false }, { "1.0", "1.0.1", false }, { "2", "1.9", true }, { "1.0.0", "1.0.0", false } }) do
        eq("newer " .. v[1] .. " / " .. v[2], U.newer(v[1], v[2]), v[3])
    end
    local sum = ("ab"):rep(32)
    local function release(url, digest) return { tag_name = "v1.2.0", body = "New", assets = { { name = "ember.koplugin.zip", size = 5, digest = digest, browser_download_url = url } } } end
    local good = "https://github.com/me/ember/releases/download/v1.2.0/ember.koplugin.zip"
    local info = U.parse(release(good, "sha256:" .. sum))
    check("release", info and info.version == "1.2.0" and info.sha256 == sum and info.url == good)
    check("release without checksum", not U.parse(release(good)))
    check("release from another place", not U.parse(release("https://github.com/other/ember/x.zip", "sha256:" .. sum)))
    check("no release", not U.parse({ message = "Not Found" }) and not U.parse(false))
    check("certificate names", U.namesHost({ "a.org", "*.github.com" }, "api.github.com") and not U.namesHost({ "*.github.com" }, "github.com")
        and not U.namesHost({ "*.github.com" }, "a.b.github.com") and not U.namesHost(nil, "github.com") and not U.namesHost({ "github.com" }, "github.com.evil.org"))
    local function try(files, digest, write)
        local out = {}
        local ok, err = U.unpack("zip", { version = "1.2.0", sha256 = sum }, "new", {
            read = function() return "data" end, sha256 = function() return digest or sum end, unzip = function() return files end, mkdir = function() end,
            write = write or function(path, data) out[path] = data; return true end })
        return ok, err, out
    end
    local function set(extra)
        local l = { { path = "ember.koplugin/main.lua", data = "return 1" }, { path = "ember.koplugin/_meta.lua", data = 'return { version = "1.2.0" }' } }
        table.insert(l, extra); return l
    end
    local ok, _, out = try(set())
    check("update unpacked", ok and out["new/main.lua"] == "return 1")
    check("update: wrong checksum", not try(set(), ("cd"):rep(32)))
    check("update: path outside", not try(set({ path = "ember.koplugin/../x.lua", data = "" })) and not try(set({ path = "other/x.lua", data = "" })))
    check("update: faulty code", not try(set({ path = "ember.koplugin/a.lua", data = "x = = 1" })))
    check("update: incomplete", not try({ set()[1] }))
    check("update: disk full", not try(set(), nil, function() return false end))
    local dirs = { d = "v1", n = "v2" }
    local function mv(a, b) if not dirs[a] then return nil end dirs[a], dirs[b] = nil, dirs[a]; return true end
    check("update in place", U.swap("d", "n", "o", mv) and dirs.d == "v2" and dirs.o == "v1")
    dirs = { d = "v1" }
    check("failed update goes back", not U.swap("d", "n", "o", mv) and dirs.d == "v1")
    U.REPO = repo
end

-- logins
do
    local asked = 0
    local function to(final, html) return function(url) asked = asked + 1; return html, { url = final or url, content_type = "text/html" } end end
    for _, u in ipairs({ "https://www.reddit.com/r/kindle/", "https://old.reddit.com/r/kindle/", "https://reddit.com", "https://redd.it/abc" }) do
        local p, e = E2.load(u, nil, to()); check("Reddit: says so " .. u, not p and e:find("Reddit only shows", 1, true))
    end
    check("Reddit: not as text either", not E2.load("https://www.reddit.com/r/a/", "text", to())); eq("Reddit: nothing is loaded", asked, 0)
    local text = "<title>P</title><body><p>" .. filler .. "</p></body>"
    check("not another site", E2.load("https://notreddit.com/r/a", nil, to(nil, text)))
    local p, e = E2.load("https://x.org/a", nil, to("https://x.org/login/?to=a", "<title>L</title><body><p>Welcome</p></body>")); check("sent to a login page", not p and e:find("after a login", 1, true))
    check("a login page asked for", E2.load("https://x.org/login", nil, to(nil, text))); check("an article about logins", E2.load("https://x.org/a", nil, to("https://x.org/login-tips", text)))
end

-- previous searches
store.searches = nil; plugin:onWebPopupSearch(); check("no row without searches", not pcall(press, last(), "▲")); press(last(), "Cancel")
plugin:search("first words", "wikipedia"); plugin:search("second words", "wikipedia"); plugin:search("first words", "wikipedia")
eq("each once, newest first", table.concat(store.searches, "|"), "first words|second words")
plugin:onWebPopupSearch(); box = last(); check("right under the text field", box.buttons[1][1].text == "▲" and not box.buttons[1][3].enabled_func()); box.input = "half typed"
press(box, "▲"); eq("newest", box.input, "first words"); eq("where", Input.shown_label, "Search 1 of 2"); press(box, "▲"); press(box, "▲"); eq("stops at the oldest", box.input, "second words"); check("up is grey there", not box.buttons[1][1].enabled_func())
press(box, "▼"); eq("newer again", box.input, "first words"); press(box, "▼"); eq("what was typed is back", box.input, "half typed"); press(box, "▼"); eq("and stays", box.input, "half typed")
press(box, "▲"); box.input = box.input .. " more"; press(box, "Wikipedia"); eq("edited search is new", store.searches[1], "first words more"); eq("the old one stays", #store.searches, 3)
plugin:askAddress("first words more"); box = last(); press(box, "▲"); eq("editing the last search: up gives the one before", box.input, "first words"); press(box, "Search 1"); local sl = last(); eq("whole list", #sl.item_table, 4)
sl.onMenuHold(sl, sl.item_table[1]); eq("one deleted", #store.searches, 2); sl.onMenuSelect(sl, sl.item_table[2]); eq("picked for editing", last().input, "second words")
plugin:showSearches(); sl = last(); sl.onMenuSelect(sl, sl.item_table[3]); last().ok_callback(); eq("all deleted", #store.searches, 0); check("back in the search box", last().input == "")
for i = 1, 40 do plugin:rememberSearch("s" .. i) end; eq("30 at most", #store.searches, 30)

-- memory
local Memory = require("wp_memory"); eq("allowance", Memory.allowance(100), 60); eq("never less", Memory.allowance(5), 16); eq("never more", Memory.allowance(4000), 120)
Config.set(config_file, "keep_pages_hours", "24"); for i = 1, 6 do web["https://a.org/m" .. i] = { 200, { ["content-type"] = "text/html" }, PAGE:gsub("Big Story", "Long " .. i):gsub("</article>", function() return ("<p>" .. ("some words, and more "):rep(20) .. "</p>"):rep(550) .. "</article>" end) .. "" }; plugin:openUrl("https://a.org/m" .. i) end
before = #requests; for i = 5, 1, -1 do press(last(), "Back"); eq("back to page " .. i, last().headline, "Long " .. i) end; eq("without the network", #requests, before)
local note = tmp .. "/webpopup_loading.txt"; eq("no note left", lines(note), "")
local h = io.open(note, "w"); h:write("2026-12-29 10:00  20 MB free  https://a.org/crash"); h:close(); package.loaded["main"] = nil
local ok_fresh, Fresh = pcall(dofile, (arg[0]:gsub("tests/run.lua$", "main.lua"))); check("fresh start", ok_fresh, Fresh); if ok_fresh then Fresh:new({ ui = ui }); check("a stop while loading is logged", lines(tmp .. "/webpopup_log.txt"):find("STOPPED[^\n]*a.org/crash"), lines(tmp .. "/webpopup_log.txt")); eq("note gone", lines(note), "") end

os.execute("rm -rf '" .. tmp .. "'")
print(string.format("%d checks, %d failed", n, failed))
os.exit(failed == 0 and 0 or 1)
