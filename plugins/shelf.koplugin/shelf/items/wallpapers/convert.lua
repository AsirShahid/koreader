--[[--
Wallpapers image conversion: decode a pack BMP, scale it for the screen, write PNG. FFI only (the
LuaJIT that ships with KOReader, plus ffi/png); no UI. An "image" here is
{ w = width, h = height, buf = uint8_t[w*h] } of 8-bit gray, row-major, no padding.

Three ways to fit a 480x800 one-bit picture on a portrait screen, chosen by the user:

  "fill"    (the default) the whole screen, no margin. Each source pixel is drawn as a k x k block (k = 3 on
            the Verta) and the result is area-averaged down to the size that covers the screen (2.23x on the
            Verta): lines keep even widths, edges stay crisp and halftones keep their dots, where plain
            nearest-neighbour at 2.23x makes stripes uneven and bilinear turns halftones to grey. The top and
            bottom are trimmed evenly (about 9.5 percent each on the Verta), except that a built-in whose
            subject would be cut (Convert.KEEP: an inscription, heads and feet) keeps those rows and grows
            only as far as they allow, so a thin side margin can remain (Asir, Dec 14: "Wallpapers should
            fit the screen properly").
  "sharp"   integer nearest-neighbour scaling (480x800 -> 960x1600 on the Verta). Every source pixel
            becomes an exact k x k block, so the dithering and the hatching of the engravings stay
            crisp. When the scaled picture is a little taller than the screen, the top and bottom are
            trimmed evenly (never more than about 12 percent); anything left over is white margin.
  "smooth"  the largest size that shows the whole picture (868x1448 on the Verta), resampled with
            bilinear filtering, white margin around it.

The canvas is the whole screen, so KOReader's screensaver shows the file 1:1.
]]

local bit = require("bit")
local ffi = require("ffi")
local Core = require("shelf/items/wallpapers/core")

local Convert = {}

pcall(ffi.cdef, "void free(void *ptr);")

function Convert.new(w, h, fill)
    local img = { w = w, h = h, buf = ffi.new("uint8_t[?]", w * h) }
    if fill and fill ~= 0 then ffi.fill(img.buf, w * h, fill) end
    return img
end

--- A BMP (string) as an 8-bit gray image. Returns the image, or nil plus the reason.
function Convert.fromBmp(data)
    local info, err = Core.parseBmp(data)
    if not info then return nil, err end
    local w, h = info.width, info.height
    local img = Convert.new(w, h)
    local src = ffi.cast("const uint8_t*", data)
    local dst = img.buf
    local black, white = info.black, info.white
    local band, rshift = bit.band, bit.rshift
    for y = 0, h - 1 do
        local row = info.offset + (info.topdown and y or (h - 1 - y)) * info.rowbytes
        local o = y * w
        for x = 0, w - 1 do
            local byte = src[row + rshift(x, 3)]
            dst[o + x] = band(rshift(byte, 7 - band(x, 7)), 1) == 1 and white or black
        end
    end
    return img
end

--- Integer nearest-neighbour enlargement: every pixel becomes a k x k block.
function Convert.scaleInt(src, k)
    local dw, dh = src.w * k, src.h * k
    local dst = Convert.new(dw, dh)
    for y = 0, src.h - 1 do
        local first = y * k * dw
        -- build one scaled row, then copy it k - 1 times
        for x = 0, src.w - 1 do
            local v = src.buf[y * src.w + x]
            for j = 0, k - 1 do dst.buf[first + x * k + j] = v end
        end
        for r = 1, k - 1 do ffi.copy(dst.buf + first + r * dw, dst.buf + first, dw) end
    end
    return dst
end

--- Bilinear resample to dw x dh (good for enlarging and mild reduction).
function Convert.bilinear(src, dw, dh)
    local dst = Convert.new(dw, dh)
    local sw, sh = src.w, src.h
    local xs = sw / dw
    local ys = sh / dh
    local s = src.buf
    -- column tables
    local x0, x1, fx = {}, {}, {}
    for x = 0, dw - 1 do
        local sx = (x + 0.5) * xs - 0.5
        if sx < 0 then sx = 0 end
        local ix = math.floor(sx)
        if ix > sw - 1 then ix = sw - 1 end
        x0[x] = ix
        x1[x] = ix + 1 < sw and ix + 1 or ix
        fx[x] = sx - ix
    end
    for y = 0, dh - 1 do
        local sy = (y + 0.5) * ys - 0.5
        if sy < 0 then sy = 0 end
        local iy = math.floor(sy)
        if iy > sh - 1 then iy = sh - 1 end
        local iy1 = iy + 1 < sh and iy + 1 or iy
        local fy = sy - iy
        local r0, r1 = iy * sw, iy1 * sw
        local o = y * dw
        for x = 0, dw - 1 do
            local a, b = x0[x], x1[x]
            local f = fx[x]
            local top = s[r0 + a] * (1 - f) + s[r0 + b] * f
            local bot = s[r1 + a] * (1 - f) + s[r1 + b] * f
            dst.buf[o + x] = math.floor(top * (1 - fy) + bot * fy + 0.5)
        end
    end
    return dst
end

--- Area-average resample (the right filter for shrinking: thumbnails). Separable: columns, then rows.
function Convert.area(src, dw, dh)
    local sw, sh = src.w, src.h
    local mid = ffi.new("float[?]", dw * sh)
    local xs = sw / dw
    for x = 0, dw - 1 do
        local a, b = x * xs, (x + 1) * xs
        local i0, i1 = math.floor(a), math.min(sw - 1, math.ceil(b) - 1)
        local ws, wt = {}, 0
        for i = i0, i1 do
            local w = math.min(i + 1, b) - math.max(i, a)
            ws[i - i0] = w
            wt = wt + w
        end
        for y = 0, sh - 1 do
            local acc = 0
            local row = y * sw
            for i = i0, i1 do acc = acc + src.buf[row + i] * ws[i - i0] end
            mid[y * dw + x] = acc / wt
        end
    end
    local dst = Convert.new(dw, dh)
    local ys = sh / dh
    for y = 0, dh - 1 do
        local a, b = y * ys, (y + 1) * ys
        local j0, j1 = math.floor(a), math.min(sh - 1, math.ceil(b) - 1)
        local ws, wt = {}, 0
        for j = j0, j1 do
            local w = math.min(j + 1, b) - math.max(j, a)
            ws[j - j0] = w
            wt = wt + w
        end
        for x = 0, dw - 1 do
            local acc = 0
            for j = j0, j1 do acc = acc + mid[j * dw + x] * ws[j - j0] end
            dst.buf[y * dw + x] = math.floor(acc / wt + 0.5)
        end
    end
    return dst
end

--- Copies `img` onto `canvas` with its top-left corner at (ox, oy), clipping what falls outside.
function Convert.paste(canvas, img, ox, oy)
    for y = 0, img.h - 1 do
        local cy = y + oy
        if cy >= 0 and cy < canvas.h then
            local sx0 = math.max(0, -ox)
            local sx1 = math.min(img.w, canvas.w - ox)
            if sx1 > sx0 then
                ffi.copy(canvas.buf + cy * canvas.w + ox + sx0, img.buf + y * img.w + sx0, sx1 - sx0)
            end
        end
    end
end

--- The integer factor "sharp" uses for a source on a canvas: the largest that fits the width, backed off
-- while the picture would be more than 12 percent taller than the canvas.
function Convert.sharpFactor(sw, sh, W, H)
    local k = math.max(1, math.floor(W / sw))
    while k > 1 and sh * k > H * 1.12 do k = k - 1 end
    return k
end

--- The size "smooth" uses: the whole picture, largest that fits, aspect kept.
function Convert.smoothSize(sw, sh, W, H)
    local s = math.min(W / sw, H / sh)
    return math.max(1, math.floor(sw * s + 0.5)), math.max(1, math.floor(sh * s + 0.5))
end

--- Source rows (0-based, of the 480x800 picture) "fill" must not trim, by built-in name. Measured on the pack:
-- dragonflies uses rows 8 to 790 (the inscription and the upper dragonfly's head at the top, the legs and the
-- ground line at the bottom), so it stays whole on its white paper; Adam and Eve need rows 100 to 795 (heads to
-- feet); sunburst's rings end at row 752 (the rays above them are pattern); bauhaus's ring starts at row 65 and
-- its square ends at row 755. Every other built-in is pattern, trimmed evenly.
Convert.KEEP = {
    bauhaus = { 65, 755 },
    dragonflies = { 8, 790 },
    ["durer-eden"] = { 100, 795 },
    sunburst = { 600, 752 },
}

--- Where "fill" puts a sw x sh picture on a W x H canvas: scale s, scaled size dw x dh, and the paste
-- offsets ox, oy (negative: that much is trimmed). keep = { first, last } source rows (inclusive) that must stay.
function Convert.fillLayout(sw, sh, W, H, keep)
    local s = math.max(W / sw, H / sh)
    local vertical = W / sw >= H / sh -- the picture is relatively taller: rows are trimmed
    local span = keep and (keep[2] + 1 - keep[1]) -- keep is inclusive
    if vertical and span and span * s > H then s = H / span end
    local dw, dh = math.max(1, math.floor(sw * s + 0.5)), math.max(1, math.floor(sh * s + 0.5))
    local ox, oy = math.floor((W - dw) / 2), math.floor((H - dh) / 2)
    if vertical then
        local n = H / s -- source rows on the screen
        local top = (sh - n) / 2
        if keep then
            if keep[1] < top then top = keep[1] end
            if keep[2] + 1 > top + n then top = keep[2] + 1 - n end
        end
        top = math.max(0, math.min(sh - n, top))
        oy = math.max(H - dh, math.min(0, -math.floor(top * s + 0.5)))
    end
    return s, dw, dh, ox, oy
end

--- Lays a picture out on a W x H white canvas. mode "fill", "sharp" or "smooth"; stem names a built-in (for
-- Convert.KEEP). Returns the canvas.
function Convert.compose(src, W, H, mode, stem)
    local scaled
    if mode == "fill" then
        local _s, dw, dh, ox, oy = Convert.fillLayout(src.w, src.h, W, H, stem and Convert.KEEP[stem])
        local k = math.max(1, math.ceil(math.max(dw / src.w, dh / src.h)))
        local big = k == 1 and src or Convert.scaleInt(src, k)
        scaled = (big.w == dw and big.h == dh) and big or Convert.area(big, dw, dh)
        local canvas = Convert.new(W, H, 255)
        Convert.paste(canvas, scaled, ox, oy)
        return canvas
    elseif mode == "smooth" then
        local dw, dh = Convert.smoothSize(src.w, src.h, W, H)
        scaled = (dw == src.w and dh == src.h) and src or Convert.bilinear(src, dw, dh)
    else
        local k = Convert.sharpFactor(src.w, src.h, W, H)
        scaled = k == 1 and src or Convert.scaleInt(src, k)
    end
    local canvas = Convert.new(W, H, 255)
    Convert.paste(canvas, scaled, math.floor((W - scaled.w) / 2), math.floor((H - scaled.h) / 2))
    return canvas
end

--- A thumbnail that fits a bw x bh box, aspect kept. Returns the image (smaller than the box on one side).
function Convert.thumb(src, bw, bh)
    local s = math.min(bw / src.w, bh / src.h)
    local dw, dh = math.max(1, math.floor(src.w * s + 0.5)), math.max(1, math.floor(src.h * s + 0.5))
    if dw >= src.w and dh >= src.h then return src end
    return Convert.area(src, dw, dh)
end

--- Writes a PNG (8-bit gray). Returns true or false plus the reason.
function Convert.savePng(img, filename)
    pcall(require, "ffi/loadlib")
    local Png = require("ffi/png")
    return Png.encodeToFile(filename, ffi.cast("const uint8_t*", img.buf), img.w, img.h, 1)
end

--- Reads a PNG as an 8-bit gray image (colour is converted by luminance). Returns the image or nil, reason.
function Convert.loadPng(filename)
    pcall(require, "ffi/loadlib")
    local Png = require("ffi/png")
    local ok, res = Png.decodeFromFile(filename, 1)
    if not ok then return nil, res end
    local img = Convert.new(res.width, res.height)
    local n = res.ncomp
    local data = ffi.cast("const uint8_t*", res.data)
    if n == 1 then
        ffi.copy(img.buf, data, res.width * res.height)
    else
        for i = 0, res.width * res.height - 1 do
            img.buf[i] = math.floor((data[i * n] * 299 + data[i * n + 1] * 587 + data[i * n + 2] * 114) / 1000)
        end
    end
    ffi.C.free(res.data)
    return img
end

return Convert
