--[[--
Writes a page as an EPUB book: one chapter file, its pictures and a table of contents.
Pure Lua, apart from the zip writer it is given.

@module wp_epub
--]]

local C = require("wp_util")

local Epub = {}

local EXT = { ["image/jpeg"] = "jpg", ["image/png"] = "png", ["image/gif"] = "gif", ["image/webp"] = "webp" }

-- LuaSocket's decoder is much faster than ours
local has_mime, mime = pcall(require, "mime")
local function decode(data)
    return has_mime and mime.unb64 and (mime.unb64(data)) or C.base64Decode(data)
end

-- Numbers the headings, for the table of contents.
local function headings(html)
    local list = {}
    html = html:gsub("<h([1-6])([^>]*)>(.-)</h%1>", function(level, attrs, inner)
        local text = C.plainText(inner)
        if text == "" then return end
        table.insert(list, { text = text, id = "ember" .. #list + 1 })
        return string.format('<h%s id="%s">%s</h%s>', level, list[#list].id, inner, level)
    end)
    return html, list
end

-- Moves pictures out of the text, into files.
local function pictures(html)
    local list = {}
    html = html:gsub("<img([^>]*)>", function(attrs)
        local kind, data = attrs:match('src="data:(image/%w+);base64,([^"]+)"')
        if not EXT[kind or ""] then return "" end
        local name = string.format("images/%d.%s", #list + 1, EXT[kind])
        table.insert(list, { name = name, kind = kind, data = decode(data) })
        return string.format('<img src="%s" alt="%s"/>', name, C.attr(attrs, "alt") or "")
    end)
    return html, list
end

--- zip: with add(name, content, store) and close(), both giving true when all is well.
-- page = { title, url, site, html, lang }, date = "YYYY-MM-DD"
function Epub.write(zip, page, date)
    local esc = C.escapeHtml
    local title, url = esc(page.title), esc(page.url)
    local html, images = pictures(page.html)
    local toc
    html, toc = headings(html)
    html = html:gsub("<(br)%s*/?>", "<%1/>"):gsub("<(hr)%s*/?>", "<%1/>")

    local manifest, nav = {}, {}
    for i, image in ipairs(images) do
        table.insert(manifest, string.format('<item id="img%d" href="%s" media-type="%s"/>', i, image.name, image.kind))
    end
    table.insert(toc, 1, { text = page.title, id = "top" })
    for i, entry in ipairs(toc) do
        table.insert(nav, string.format('<navPoint id="n%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="page.html#%s"/></navPoint>',
            i, i, esc(entry.text), entry.id))
    end
    local lang = page.lang and "<dc:language>" .. esc(page.lang) .. "</dc:language>" or ""

    local ok = zip:add("mimetype", "application/epub+zip", true)
        and zip:add("META-INF/container.xml", [[<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>]])
        and zip:add("OEBPS/content.opf", '<?xml version="1.0" encoding="utf-8"?>\n<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="id" version="2.0">\n'
            .. '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>' .. title .. "</dc:title><dc:creator>" .. esc(page.site)
            .. '</dc:creator><dc:identifier id="id">' .. url .. "</dc:identifier><dc:source>" .. url .. "</dc:source><dc:date>" .. date .. "</dc:date>" .. lang .. "</metadata>\n"
            .. '<manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/><item id="page" href="page.html" media-type="application/xhtml+xml"/><item id="css" href="style.css" media-type="text/css"/>'
            .. table.concat(manifest) .. '</manifest>\n<spine toc="ncx"><itemref idref="page"/></spine>\n</package>')
        and zip:add("OEBPS/toc.ncx", '<?xml version="1.0" encoding="utf-8"?>\n<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head><meta name="dtb:uid" content="' .. url
            .. '"/></head><docTitle><text>' .. title .. "</text></docTitle><navMap>" .. table.concat(nav, "\n") .. "</navMap></ncx>")
        and zip:add("OEBPS/style.css", "img { max-width: 100%; }\n.note, .embed, figcaption { font-size: 0.85em; font-style: italic; }\npre { white-space: pre-wrap; }\n")
        and zip:add("OEBPS/page.html", '<?xml version="1.0" encoding="utf-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml"><head><title>' .. title
            .. '</title><link rel="stylesheet" type="text/css" href="style.css"/></head><body>\n<h1 id="top">' .. title .. '</h1>\n<p class="note"><a href="' .. url .. '">' .. esc(page.site)
            .. "</a>, " .. date .. "</p>\n" .. html .. "\n</body></html>")
    for _, image in ipairs(images) do ok = ok and zip:add("OEBPS/" .. image.name, image.data, true) end
    return zip:close() and ok
end

--- KOReader's zip writer, made to fit. nil when the file can't be written.
function Epub.zip(file)
    local writer = require("ffi/archiver").Writer:new{}
    if not writer:open(file, "epub") then return nil end
    return {
        add = function(_, name, content, store)
            return writer:setZipCompression(store and "store" or "deflate") and writer:addFileFromMemory(name, content, os.time())
        end,
        close = function() writer:close(); return true end,
    }
end

return Epub
