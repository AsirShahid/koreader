--[[--
xorshift32, the same generator the C++ Murdle uses, so a seed gives the same case in both.
Pure Lua (LuaJIT `bit`). Seeds and results are unsigned 32-bit numbers held in Lua doubles.
]]

local bit = require("bit")
local bxor, lshift, rshift = bit.bxor, bit.lshift, bit.rshift

local TWO32 = 4294967296

local Rng = {}
Rng.__index = Rng

--- Unsigned 32-bit product (wraps like C++ uint32_t), exact: doubles cannot hold a full 64-bit product.
function Rng.mul32(a, b)
    a = a % TWO32
    b = b % TWO32
    local ah, al = math.floor(a / 65536), a % 65536
    local bh, bl = math.floor(b / 65536), b % 65536
    local cross = (ah * bl + al * bh) % 65536
    return (cross * 65536 + al * bl) % TWO32
end

--- A new generator. Seed 0 is replaced by 0x9E3779B9, as in the C++.
function Rng.new(seed)
    seed = (seed or 0) % TWO32
    if seed == 0 then seed = 0x9E3779B9 end
    return setmetatable({ state = bit.tobit(seed) }, Rng)
end

--- Next unsigned 32-bit value.
function Rng:next()
    local s = self.state
    s = bxor(s, lshift(s, 13))
    s = bxor(s, rshift(s, 17))
    s = bxor(s, lshift(s, 5))
    self.state = s
    return s % TWO32
end

--- Unbiased integer in 0 .. bound - 1 (rejection, like the C++).
function Rng:below(bound)
    if bound <= 1 then return 0 end
    local threshold = (TWO32 - bound) % bound
    local v
    repeat
        v = self:next()
    until v >= threshold
    return v % bound
end

return Rng
