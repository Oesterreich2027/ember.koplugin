--[[--
Pictures inside pages: fetched while the page loads (in its subprocess), shrunk to their size
on the screen and put into the page as small JPEGs, so the page stays light on memory.

@module wp_images
--]]

local Images = {}

Images.tmp = nil -- a temporary file that somebody else removes if we are stopped halfway

local MAX_BYTES = 2 * 1024 * 1024 -- of the original file
local MAX_PIXELS = 6 * 1000 * 1000 -- decoding takes up to 4 bytes for each
local MAX_SECONDS = 30 -- for all pictures of a page; the rest stay links
local QUALITY = 80

local function be(s, pos, n) -- big-endian number
    local v = 0
    for i = pos, pos + n - 1 do v = v * 256 + (s:byte(i) or 0) end
    return v
end

--- Width and height from the first bytes of a picture, or nil when unknown.
function Images.dimensions(d)
    if d:sub(1, 8) == "\137PNG\r\n\26\n" then return be(d, 17, 4), be(d, 21, 4) end
    if d:sub(1, 4) == "GIF8" then return d:byte(7) + 256 * d:byte(8), d:byte(9) + 256 * d:byte(10) end
    if d:sub(1, 4) == "RIFF" and d:sub(9, 12) == "WEBP" then
        local kind = d:sub(13, 16)
        if kind == "VP8X" then
            return 1 + d:byte(25) + 256 * d:byte(26) + 65536 * d:byte(27), 1 + d:byte(28) + 256 * d:byte(29) + 65536 * d:byte(30)
        elseif kind == "VP8 " then
            return (d:byte(27) + 256 * d:byte(28)) % 16384, (d:byte(29) + 256 * d:byte(30)) % 16384
        elseif kind == "VP8L" then
            local b1, b2, b3, b4 = d:byte(22, 25)
            return 1 + b1 + 256 * (b2 % 64), 1 + math.floor(b2 / 64) + 4 * b3 + 1024 * (b4 % 16)
        end
    end
    if d:sub(1, 2) == "\255\216" then
        local pos = 3
        while pos + 8 <= #d do
            if d:byte(pos) ~= 255 then return nil end
            local marker = d:byte(pos + 1)
            if marker == 255 then
                pos = pos + 1
            elseif marker >= 0xC0 and marker <= 0xCF and marker ~= 0xC4 and marker ~= 0xC8 and marker ~= 0xCC then
                return be(d, pos + 7, 2), be(d, pos + 5, 2)
            else
                pos = pos + 2 + be(d, pos + 2, 2)
            end
        end
    end
end

--- The size to show: within the limits, never enlarged.
function Images.fit(w, h, max_w, max_h)
    local scale = math.min(1, max_w / w, max_h / h)
    return math.max(1, math.floor(w * scale + 0.5)), math.max(1, math.floor(h * scale + 0.5))
end

-- The picture as a JPEG of w x h, on white where it is transparent.
local function shrink(data, w, h, color)
    local Blitbuffer = require("ffi/blitbuffer")
    local RenderImage = require("ui/renderimage")
    local bb = RenderImage:renderImageData(data, #data, false, w, h)
    if not bb then return nil end
    w, h = bb:getWidth(), bb:getHeight()
    local flat = Blitbuffer.new(w, h, color and Blitbuffer.TYPE_BBRGB24 or Blitbuffer.TYPE_BB8)
    flat:fill(Blitbuffer.COLOR_WHITE)
    -- not alphablitFrom(): its C code ends the process for some pairs of formats
    flat:blitFrom(bb, 0, 0, 0, 0, w, h, flat.setPixelBlend)
    bb:free()
    local tmp = Images.tmp or os.tmpname()
    flat:writeToFile(tmp, "jpg", QUALITY)
    flat:free()
    local f = io.open(tmp, "rb")
    local jpeg = f and f:read("*a")
    if f then f:close() end
    os.remove(tmp)
    return jpeg and #jpeg > 0 and jpeg or nil, w, h
end

--- A function(url) -> { src, w, h }, or nil when the picture can't be shown.
-- opts = { fetch, max_w, max_h, color }
function Images.loader(opts)
    local deadline = os.time() + MAX_SECONDS
    return function(url)
        local left = deadline - os.time()
        if left <= 0 then return nil end
        local data = opts.fetch(url, { ["Accept"] = "image/jpeg,image/png,image/webp,image/gif;q=0.9" }, nil,
            { quiet = true, bytes = MAX_BYTES, block = 5, total = math.min(15, left) })
        if not data then return nil end
        local w, h = Images.dimensions(data)
        if not w or w * h > MAX_PIXELS or w * h == 0 then return nil end
        if w <= 4 or h <= 4 then return { src = "" } end -- tracking pixel or spacer
        w, h = Images.fit(w, h, opts.max_w, opts.max_h)
        local ok, jpeg, jw, jh = pcall(shrink, data, w, h, opts.color)
        if not ok or not jpeg then
            require("logger").warn("Ember: can't show image", url, not ok and jpeg or "")
            return nil
        end
        return { src = "data:image/jpeg;base64," .. require("mime").b64(jpeg), w = jw, h = jh }
    end
end

return Images
