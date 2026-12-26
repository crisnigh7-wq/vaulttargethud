-- language: Luau, file: vault_reticle_hud.luau, runtime: Roblox executor Drawing API, target: Vault target HUD — Reticle (design 3, 432x226)
--[[
  Vault · Target HUD — Reticle (design 3, 1:1 port of vault-designs.html)
  Reticle = 432x226: translucent slab, four red corner brackets, 74px tile,
  4 small chips (96.5x43), slim 4px health meter, no outer border.

  Execute it after the Fust script. It mirrors CoreGui.VaultTargetInfo live
  (read-only; the Fust script is untouched):
    NameLabel.Text  -> player matched in Players -> DisplayName + @Username,
                       UserId headshot (PFP.Image is the fallback)
    VisLabel.Text   -> EXPOSED / COVERED -> 01 VISIBLE true/false, 02 STATUS
    InfoLabel.Text  -> weapon (held tool ItemId when readable) + studs
    HpBg / HpText   -> HEALTH meter, value and fill
    Character       -> 04 ACTION: LookAds -> ADS, GunReload ~= "0" -> RELOADING
  No target (VaultTargetInfo missing or Enabled = false) shows NO TARGET.
  CHEATER / MANIPULATED / MONEY cells and the ARMOR meter are kept commented
  in the layout/render for reuse on a game that has those fields.

  Manual API (call hud:setBridge(false) first if Fust is running):
    local hud = getgenv().VaultReticleHUD
    hud:setTarget({ name="yahiryh6", handle="yahiryh6", distance=1082,
                    visible=true, status="EXPOSED", weapon="Hunting Bow",
                    ads=false, reloading=false, health=100, maxHealth=100,
                    avatar=<userId | rbxthumb:// | http(s) URL | local path> })
    hud:clearTarget()        -- NO TARGET state (matches the mockup)
    hud:setBridge(true|false)
    hud:setVisible(false)    -- hide / show
    hud:setPosition(x, y)    -- top-left in screen px
    hud:getFrame()           -- { x, y, w, h, visible }
    hud:destroy()            -- removes every Drawing object and connection

  Drag: MouseButton1 on the top bar (y 0..42). Deltas come from InputChanged.
  One RenderStepped hook polls CoreGui.VaultTargetInfo every 0.08s and re-renders
  only when a field changes; everything else is an event or an API call.

  Translucency: Lynx Drawing Transparency is opacity (1 = opaque). The slab is
  (10,10,13) at opacity .86; chip fills, borders, divider and track are white
  at the CSS rgba alpha.

  avatar notes: rbxthumb://type=AvatarHeadShot&id=.. (what GetUserThumbnailAsync returns),
  plain userId, https image URL, or a local file. The thumbnail API resolves to the
  CDN PNG and the raw bytes go straight into Drawing Image.Data (Image.Uri is the
  fallback); failed or throttled fetches retry with backoff while the target stays up.
]]

local DrawingLib = Drawing or (getgenv and getgenv().Drawing)
if type(DrawingLib) ~= "table" or type(DrawingLib.new) ~= "function" then
    warn("[Vault Reticle HUD] this executor has no Drawing library")
    return
end

local ENV = (getgenv and getgenv()) or _G
local GLOBAL_NAME = "VaultReticleHUD"

do
    local old = ENV[GLOBAL_NAME]
    if type(old) == "table" and type(old.destroy) == "function" then
        pcall(function() old:destroy() end)
    end
end

local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CoreGui = nil
pcall(function() CoreGui = game:GetService("CoreGui") end)

local newDraw = DrawingLib.new

-- Executor compat: classic Drawing libs expose filled rects as "Square", newer
-- ones as "Rectangle". Probe once and use whichever this executor accepts.
local RECT_KIND = "Rectangle"
do
    local ok, probeObj = pcall(newDraw, "Rectangle")
    if ok and probeObj ~= nil and probeObj ~= false then
        pcall(function() probeObj:Remove() end)
    else
        local ok2, probeObj2 = pcall(newDraw, "Square")
        if ok2 and probeObj2 ~= nil and probeObj2 ~= false then
            RECT_KIND = "Square"
            pcall(function() probeObj2:Remove() end)
        else
            warn("[Vault HUD] this executor supports neither Drawing Rectangle nor Drawing Square")
            return
        end
    end
end
local V2 = Vector2.new
local C3 = Color3.fromRGB
local floor = math.floor
local ceil = math.ceil
local clamp = math.clamp
local Fonts = DrawingLib.Fonts or {}
local FONT_MONO = Fonts.Monospace or Fonts.Mono or 3
local FONT_UI = Fonts.UI or 0

-- VAULT HUD FONT OVERRIDE (v26.8): HUD Font dropdown sets getgenv().VaultHudFont
do
	local _hf = tonumber(getgenv and getgenv().VaultHudFont)
	if _hf then
		if FONT_MONO ~= nil then FONT_MONO = _hf end
		if FONT_UI ~= nil then FONT_UI = _hf end
		if FONT_ROUND ~= nil then FONT_ROUND = _hf end
		if FONT_TECH ~= nil then FONT_TECH = _hf end
		if FONT ~= nil then FONT = _hf end
	end
end

local W, H = 432, 226
local HEADER_H = 42
local Z_BASE = 20
local L_BG, L_LINE, L_PLATE, L_FILL, L_MARK, L_TEXT = 0, 1, 2, 3, 4, 5

-- palette: straight from the CSS of .vault--c (+ shared .tile / .chip / .v-items)
local C = {
    bg         = C3(10, 10, 13),     -- rgba(10,10,13,.86)
    bgDrag     = C3(12, 12, 16),     -- rgba(12,12,16,.92)
    corner     = C3(225, 38, 38),    -- #e12626
    brand      = C3(242, 242, 244),  -- #f2f2f4
    slash      = C3(85, 85, 92),     -- #55555c
    title      = C3(155, 155, 163),  -- #9b9ba3
    chipIdle   = C3(154, 154, 162),  -- #9a9aa2
    chipLive   = C3(255, 91, 85),    -- #ff5b55
    chipLineOn = C3(255, 80, 80),    -- rgba(255,80,80,.4) drawn at .6
    grip       = C3(214, 214, 214),  -- #d6d6d6 (opacity .34 / .8 / 1)
    tileBg     = C3(10, 10, 12),     -- #0a0a0c
    empty      = C3(75, 75, 82),     -- #4b4b52
    name       = C3(240, 240, 243),  -- #f0f0f3
    handle     = C3(143, 143, 153),  -- #8f8f99
    dist       = C3(201, 201, 209),  -- #c9c9d1
    chipLabel  = C3(130, 130, 140),  -- #82828c
    good       = C3(56, 212, 60),    -- #38d43c
    bad        = C3(255, 74, 68),    -- #ff4a44
    ads        = C3(255, 107, 53),   -- #ff6b35 Fust ADS tag
    reload     = C3(255, 68, 68),    -- #ff4444 Fust RELOADING tag
    meterKey   = C3(138, 138, 148),  -- #8a8a94
    meterVal   = C3(214, 214, 221),  -- #d6d6dd
    hp         = C3(50, 214, 58),    -- #32d63a
    armor      = C3(58, 139, 234),   -- #3a8bea (legacy armor meter)
}

-- ============================================================================
-- Drawing toolkit. Every object is a node with a panel-relative offset; only
-- applyAll() turns (px, py) into screen pixels. Nothing runs per frame.
-- ============================================================================

local nodes = {}
local px, py = 0, 0
local visible = true

local function mkNode(obj, bx, by, on)
    local n = { o = obj, bx = bx or 0, by = by or 0, on = on ~= false }
    nodes[#nodes + 1] = n
    return n
end

local function applyAll()
    for i = 1, #nodes do
        local n = nodes[i]
        local o = n.o
        if visible and n.on then
            o.Position = V2(px + n.bx, py + n.by)
            o.Visible = true
        else
            o.Visible = false
        end
    end
end

-- Lynx Drawing: Transparency is opacity, 0 = invisible, 1 = opaque.
local function mkRect(layer, color, x, y, w, h, opacity)
    local r = newDraw(RECT_KIND)
    r.Color = color
    r.Position = V2(x, y)
    r.Size = V2(w, h)
    r.Filled = true
    r.Thickness = 1
    r.Transparency = opacity == nil and 1 or clamp(opacity, 0, 1)
    r.ZIndex = Z_BASE + layer
    r.Visible = false
    return mkNode(r, x, y, true)
end

local function setRect(n, x, y, w, h, color)
    n.bx, n.by = x, y
    n.o.Size = V2(w, h)
    if color then n.o.Color = color end
end

local function mkTextObj(ch, size, font, color, layer)
    local t = newDraw("Text")
    t.Text = ch
    t.Size = size
    t.Font = font
    t.Color = color
    t.Center = false
    t.Outline = false
    t.Transparency = 1
    t.ZIndex = Z_BASE + (layer or L_TEXT)
    t.Position = V2(0, 0)
    t.Visible = false
    return t
end

-- 1px outline made of four filled strips (outline rectangles differ across executors)
local function mkOutline(color, layer)
    return {
        t = mkRect(layer, color, 0, 0, 1, 1),
        b = mkRect(layer, color, 0, 0, 1, 1),
        l = mkRect(layer, color, 0, 0, 1, 1),
        r = mkRect(layer, color, 0, 0, 1, 1),
    }
end

local function outlineSet(box, x, y, w, h, color)
    setRect(box.t, x, y, w, 1)
    setRect(box.b, x, y + h - 1, w, 1)
    setRect(box.l, x, y, 1, h)
    setRect(box.r, x + w - 1, y, 1, h)
    if color then
        box.t.o.Color = color
        box.b.o.Color = color
        box.l.o.Color = color
        box.r.o.Color = color
    end
end

-- glyph metrics, cached per (font, size, char); TextBounds where the executor has it
local metricW, metricH = {}, {}

local function probeMetric(ch, size, font)
    local key = tostring(font) .. "|" .. tostring(size) .. "|" .. ch
    local w = metricW[key]
    if w ~= nil then return w, metricH[key] end

    local probe = newDraw("Text")
    probe.Text = ch
    probe.Size = size
    probe.Font = font
    probe.Center = false
    probe.Outline = false
    probe.Visible = false
    probe.Position = V2(0, 0)

    local ok, b = pcall(function() return probe.TextBounds end)
    local pw, ph
    if ok and typeof(b) == "Vector2" and b.X > 0.01 and b.Y > 0.01 then
        pw, ph = b.X, b.Y
    else
        local mono = (font == FONT_MONO)
        if ch == " " then
            pw = size * (mono and 0.6 or 0.28)
        else
            pw = size * (mono and 0.6 or 0.55)
        end
        ph = size * 1.2
    end
    pcall(function() probe:Remove() end)
    metricW[key] = pw
    metricH[key] = ph
    return pw, ph
end

-- A run is real letter-spaced text: one glyph object per character, plus an
-- optional twin offset by `bold` px (Drawing.Text has no weight property, so
-- bold is a double draw, the same way the CSS weight reads at 600-700).
local function mkRun(cfg)
    -- cfg: x, cy, size, font, color, tracking, bold, align, maxW, layer
    return {
        cfg = cfg, glyphs = {}, rel = {}, count = 0, width = 0,
        text = "", color = cfg.color,
    }
end

local function placeRun(run)
    local cfg = run.cfg
    local startX
    if cfg.align == "right" then startX = cfg.x - run.width
    elseif cfg.align == "center" then startX = cfg.x - run.width * 0.5
    else startX = cfg.x end
    local bold = cfg.bold
    for i = 1, run.count do
        local g = run.glyphs[i]
        if g then
            local x = startX + run.rel[i]
            g.n.bx = x
            if g.twin then g.twin.bx = x + bold end
        end
    end
end

local function runSet(run, text, color)
    local cfg = run.cfg
    text = tostring(text or "")
    if color then run.color = color end

    local size, font, tracking = cfg.size, cfg.font, cfg.tracking or 0
    local chars, widths = {}, {}
    local count = 0
    for i = 1, #text do
        local ch = text:sub(i, i)
        count = count + 1
        chars[count] = ch
        widths[count] = probeMetric(ch, size, font)
    end

    if cfg.maxW and count > 0 then
        local function widthUpTo(n)
            local w = 0
            for i = 1, n do w = w + widths[i] end
            if n > 1 then w = w + tracking * (n - 1) end
            return w
        end
        if widthUpTo(count) > cfg.maxW then
            local dot = probeMetric(".", size, font)
            local ellW = dot * 3 + tracking * 2
            local keep = count
            while keep > 0 do
                local w = widthUpTo(keep)
                if w + tracking + ellW <= cfg.maxW then break end
                keep = keep - 1
            end
            count = keep
            for _ = 1, 3 do
                count = count + 1
                chars[count] = "."
                widths[count] = dot
            end
        end
    end

    local total = 0
    for i = 1, count do total = total + widths[i] end
    if count > 1 then total = total + tracking * (count - 1) end

    local _, refH = probeMetric("H", size, font)
    local topY = cfg.cy - refH * 0.5
    local bold = cfg.bold
    local glyphs = run.glyphs
    local rel = run.rel
    local pen = 0

    for i = 1, count do
        local ch = chars[i]
        rel[i] = pen
        if ch == " " then
            local g = glyphs[i]
            if g then
                g.n.on = false
                if g.twin then g.twin.on = false end
            end
        else
            local g = glyphs[i]
            if not g then
                g = {
                    n = mkNode(mkTextObj(ch, size, font, run.color, cfg.layer), 0, topY, true),
                    twin = nil,
                }
                glyphs[i] = g
            end
            g.n.o.Text = ch
            g.n.o.Color = run.color
            g.n.by = topY
            g.n.on = true
            if bold then
                if not g.twin then
                    g.twin = mkNode(mkTextObj(ch, size, font, run.color, cfg.layer), 0, topY, true)
                end
                g.twin.o.Text = ch
                g.twin.o.Color = run.color
                g.twin.by = topY
                g.twin.on = true
            end
        end
        pen = pen + widths[i] + tracking
    end

    for i = count + 1, #glyphs do
        local g = glyphs[i]
        if g then
            g.n.on = false
            if g.twin then g.twin.on = false end
        end
    end

    run.count = count
    run.width = total
    run.text = text
    placeRun(run)
end

-- Plain single Text object (no tracking): names' values, handles, distances...
local function mkPlain(cfg)
    -- cfg: x, cy, size, font, color, align, maxW, layer
    local obj = mkTextObj("", cfg.size, cfg.font, cfg.color, cfg.layer)
    return {
        cfg = cfg, o = obj, n = mkNode(obj, cfg.x, cfg.cy, false),
        width = 0, color = cfg.color, text = "",
    }
end

local function plainSet(item, text, color)
    local cfg = item.cfg
    local s = tostring(text or "")
    if color then item.color = color end

    local fitSize = cfg.size
    if type(item.o.Size) ~= "number" or item.o.Size ~= fitSize then
        pcall(function() item.o.Size = fitSize end)
    end
    local maxW = cfg.maxW
    if maxW then
        local function fits(candidate)
            item.o.Text = candidate
            local ok, b = pcall(function() return item.o.TextBounds end)
            if ok and typeof(b) == "Vector2" and b.X > 0 then return b.X <= maxW end
            local w = 0
            for i = 1, #candidate do w = w + probeMetric(candidate:sub(i, i), fitSize, cfg.font) end
            return w <= maxW
        end
        if cfg.fitMin then
            while fitSize > cfg.fitMin and not fits(s) do
                fitSize = math.max(cfg.fitMin, fitSize - 0.5)
                pcall(function() item.o.Size = fitSize end)
            end
        end
        if not fits(s) then
            local cut = s
            while #cut > 0 do
                cut = cut:sub(1, #cut - 1)
                if fits(cut .. "...") then break end
            end
            s = cut .. "..."
        end
    end

    item.o.Text = s
    item.o.Color = item.color

    local ok, b = pcall(function() return item.o.TextBounds end)
    local w, hh
    if ok and typeof(b) == "Vector2" and b.X > 0 and b.Y > 0 then
        w, hh = b.X, b.Y
    else
        w = 0
        for i = 1, #s do w = w + probeMetric(s:sub(i, i), fitSize, cfg.font) end
        hh = fitSize * 1.25
    end

    item.width = w
    item.text = s
    if cfg.align == "right" then item.n.bx = cfg.x - w else item.n.bx = cfg.x end
    item.n.by = cfg.cy - hh * 0.5
    item.n.on = s ~= ""
    return w
end
local function pluralStuds(n)
    local v = floor(tonumber(n) or 0)
    return tostring(v) .. ((v == 1 or v == -1) and " stud" or " studs")
end

local function hash(str)
    local h = 2166136261
    for i = 1, #str do
        h = bit32.bxor(h, str:byte(i))
        h = bit32.band(h * 16777619, 0xFFFFFFFF)
    end
    return string.format("%08x", h)
end

-- ============================================================================
-- Avatar pipeline: userId / rbxthumb / http(s) URL / local path -> Image.Data
-- ============================================================================

local img, imgNode
local IMG_W, IMG_H = 72, 72          -- the layout sets these to the tile's inner box
local currentView = { noTarget = true }
local avatarCache = {}               -- key -> { bytes | uri | asset }
local avatarState = { key = nil, token = 0, spec = nil, pending = false, failures = 0, nextTry = 0 }
local imgLoadedKey = nil

-- Drawing Image takes raw PNG/JPEG bytes in .Data (same as the Fust panel);
-- .Uri takes a CDN url. Anything that is not real image bytes is rejected so a
-- JSON body can never be fed to the image object as if it were a picture.
local function isImageBytes(value)
    if type(value) ~= "string" or #value <= 24 then return false end
    return value:sub(1, 4) == "\137PNG" or value:sub(1, 3) == "\255\216\255"
end

local function headshotUrl(uid)
    return "https://thumbnails.roblox.com/v1/users/avatar-headshot?userIds=" .. uid
        .. "&size=100x100&format=Png&isCircular=false"
end

local function describeAvatar(spec)
    if spec == nil then return nil end
    local s = tostring(spec)
    if s == "" then return nil end

    local uid = s:match("^%s*(%d+)%s*$")
    if uid then return "u" .. uid, headshotUrl(uid) end

    if s:sub(1, 11) == "rbxthumb://" then
        local kind = s:match("type=([%w_]+)") or "AvatarHeadShot"
        local tid = s:match("id=(%d+)")
        if tid then
            if kind == "AvatarHeadShot" then return "u" .. tid, headshotUrl(tid) end
            local seg = (kind == "AvatarBust") and "avatar-bust" or "avatar"
            return "t" .. seg .. tid,
                "https://thumbnails.roblox.com/v1/users/" .. seg .. "?userIds=" .. tid
                .. "&size=100x100&format=Png&isCircular=false"
        end
    end

    local aid = s:match("^rbxassetid://(%d+)")
    if aid then
        return "a" .. aid, "https://assetdelivery.roblox.com/v1/asset/?id=" .. aid
    end

    if s:match("^https?://") then
        return "h" .. hash(s), s
    end

    return "f" .. hash(s), nil, s
end

-- Alternative GET through request/http_request for executors where
-- game:HttpGet is stripped or returns nil.
local function requestGet(url)
    local fns = {}
    local ok1, f1 = pcall(function() return http_request end)
    if ok1 and type(f1) == "function" then fns[#fns + 1] = f1 end
    local ok2, f2 = pcall(function() return request end)
    if ok2 and type(f2) == "function" then fns[#fns + 1] = f2 end
    local ok3, synlib = pcall(function() return syn end)
    if ok3 and type(synlib) == "table" and type(synlib.request) == "function" then
        fns[#fns + 1] = synlib.request
    end
    for i = 1, #fns do
        local ok, res = pcall(fns[i], { Url = url, Method = "GET" })
        if ok and type(res) == "table" then
            local body = res.Body or res.body
            if type(body) == "string" and #body > 0 then return body end
        end
    end
    return nil
end

local function httpGetBody(url, nocache)
    local ok, body
    if nocache then
        ok, body = pcall(function() return game:HttpGet(url, true) end)
        if ok and type(body) == "string" and #body > 0 then return body end
    end
    ok, body = pcall(function() return game:HttpGet(url) end)
    if ok and type(body) == "string" and #body > 0 then return body end

    local okh, hg = pcall(function() return httpget end)
    if okh and type(hg) == "function" then
        if nocache then
            ok, body = pcall(hg, url, true)
            if ok and type(body) == "string" and #body > 0 then return body end
        end
        ok, body = pcall(hg, url)
        if ok and type(body) == "string" and #body > 0 then return body end
    end
    return requestGet(url)
end

local function decodeImageUrl(body)
    local imageUrl = body:match('"imageUrl"%s*:%s*"([^"]+)"')
    if imageUrl and imageUrl ~= "" and imageUrl ~= "null" then
        return (imageUrl:gsub("\\/", "/"))
    end
    return nil
end

-- Roblox's thumbnail endpoint can answer Pending for a few seconds on a fresh
-- avatar; poll briefly before giving up. Returns raw bytes, or the CDN url when
-- the bytes fetch failed so the caller can fall back to Image.Uri.
local THUMB_RETRY_WAITS = { 0.25, 0.5, 0.75, 1, 1.25 }

local function fetchImageBytes(url)
    for attempt = 0, #THUMB_RETRY_WAITS do
        local body = httpGetBody(url, true)
        if body then
            if isImageBytes(body) then return body end
            local imageUrl = decodeImageUrl(body)
            if imageUrl then
                local raw = httpGetBody(imageUrl, true)
                if isImageBytes(raw) then return raw end
                return nil, imageUrl
            end
            -- any non-Pending body without an imageUrl is a hard answer
            if not body:find('"state"%s*:%s*"Pending"') then return nil end
        end
        local waitFor = THUMB_RETRY_WAITS[attempt + 1]
        if not waitFor then break end
        task.wait(waitFor)
    end
    return nil
end

local function applyData(value)
    if type(value) ~= "string" or value == "" then return false end
    return pcall(function()
        img.Data = value
        img.Size = V2(IMG_W, IMG_H)
    end)
end

local function applyUri(value)
    if type(value) ~= "string" or value == "" then return false end
    return pcall(function()
        img.Uri = value
        img.Size = V2(IMG_W, IMG_H)
    end)
end

local function applyAvatarEntry(entry)
    if type(entry) ~= "table" then return false end
    if type(entry.bytes) == "string" and isImageBytes(entry.bytes) then
        if applyData(entry.bytes) then return true end
    end
    if type(entry.uri) == "string" and entry.uri ~= "" then
        if applyUri(entry.uri) then return true end
        if applyData(entry.uri) then return true end
    end
    if type(entry.asset) == "string" and entry.asset ~= "" then
        if applyData(entry.asset) then return true end
    end
    return false
end

local function resolveAvatar(url, passthrough)
    if url then
        local bytes, uri = fetchImageBytes(url)
        if bytes then return { bytes = bytes } end
        if uri then return { uri = uri } end
    end
    if passthrough then
        if isImageBytes(passthrough) then return { bytes = passthrough } end
        local okf, exists = pcall(function()
            return type(isfile) == "function" and isfile(passthrough)
        end)
        if okf and exists == true and type(readfile) == "function" then
            local okr, data = pcall(readfile, passthrough)
            if okr and isImageBytes(data) then return { bytes = data } end
        end
        local gca = getcustomasset or (syn and syn.getcustomasset)
        if gca then
            local okg, res = pcall(gca, passthrough)
            if okg and type(res) == "string" and #res > 0 then return { asset = res } end
        end
    end
    return nil
end

local function noteAvatarFailure()
    avatarState.failures = avatarState.failures + 1
    local delay = math.min(0.4 * (2 ^ math.min(avatarState.failures - 1, 6)), 15)
    avatarState.nextTry = os.clock() + delay
end

local function requestAvatar(spec)
    local key, url, passthrough = describeAvatar(spec)
    local sameKey = (key == avatarState.key)
    if sameKey then
        if key == nil then return end
        if avatarState.pending or imgLoadedKey == key then return end
        if os.clock() < avatarState.nextTry then return end
    end

    avatarState.key = key
    avatarState.spec = spec
    avatarState.token = avatarState.token + 1
    local token = avatarState.token
    avatarState.pending = false
    imgLoadedKey = nil
    if not sameKey then
        avatarState.failures = 0
        avatarState.nextTry = 0
    end

    if not key then return end

    local cached = avatarCache[key]
    if cached ~= nil then
        if applyAvatarEntry(cached) then
            imgLoadedKey = key
            avatarState.failures = 0
            avatarState.nextTry = 0
            imgNode.on = (not currentView.noTarget) and imgLoadedKey == avatarState.key
            applyAll()
            return
        end
        avatarCache[key] = nil
    end

    avatarState.pending = true
    task.spawn(function()
        local entry = resolveAvatar(url, passthrough)
        if avatarState.token ~= token then return end
        avatarState.pending = false
        if entry and applyAvatarEntry(entry) then
            avatarCache[key] = entry
            avatarState.failures = 0
            avatarState.nextTry = 0
            imgLoadedKey = key
        else
            imgLoadedKey = nil
            noteAvatarFailure()
        end
        imgNode.on = (not currentView.noTarget) and imgLoadedKey ~= nil and imgLoadedKey == avatarState.key
        applyAll()
    end)
end

-- Called from the bridge poll: retries a failed or throttled headshot with
-- backoff while the same target stays on screen.
local function retryAvatar()
    local spec = avatarState.spec
    if spec == nil then return end
    if avatarState.pending or imgLoadedKey == avatarState.key then return end
    if os.clock() < avatarState.nextTry then return end
    requestAvatar(spec)
end

-- ============================================================================
-- Reticle layout (432 x 226). Every coordinate is a CSS px of .vault--c.
-- ============================================================================

local OP_PANEL = 0.86            -- rgba(10,10,13,.86)
local OP_PANEL_DRAG = 0.92       -- rgba(12,12,16,.92)
local OP_RULE = 0.09             -- rgba(255,255,255,.09)
local OP_RULE_DRAG = 0.16        -- rgba(255,255,255,.16)
local OP_EDGE = 0.16             -- rgba(255,255,255,.16) tile border
local OP_CHIP_BG = 0.035         -- rgba(255,255,255,.035)
local OP_CHIP_EDGE = 0.14        -- rgba(255,255,255,.14)
local OP_DIVIDER = 0.14          -- rgba(255,255,255,.14)
local OP_TRACK = 0.09            -- rgba(255,255,255,.09)
local OP_CHIP_LIVE = 0.4         -- rgba(255,80,80,.4)

local WHITE = C3(255, 255, 255)

local function alphaOutline(color, opacity, layer)
    local box = mkOutline(color, layer)
    box.t.o.Transparency = opacity
    box.b.o.Transparency = opacity
    box.l.o.Transparency = opacity
    box.r.o.Transparency = opacity
    return box
end

local function boxAlpha(box, opacity)
    box.t.o.Transparency = opacity
    box.b.o.Transparency = opacity
    box.l.o.Transparency = opacity
    box.r.o.Transparency = opacity
end

img = newDraw("Image")
img.Transparency = 1
img.Color = C3(255, 255, 255)
img.Rounding = 0
img.ZIndex = Z_BASE + L_FILL      -- above the tile plate, under the tile border
img.Size = V2(72, 72)
img.Visible = false
imgNode = mkNode(img, 15, 54, false)

-- slab + four L corner brackets (12x12, 2px, #e12626) ----------------------
local panelBg = mkRect(L_BG, C.bg, 0, 0, W, H, OP_PANEL)
do
    local function arm(x, y, w, h)
        mkRect(L_MARK, C.corner, x, y, w, h)
    end
    arm(0, 0, 12, 2)
    arm(0, 0, 2, 12)
    arm(W - 12, 0, 12, 2)
    arm(W - 2, 0, 2, 12)
    arm(0, H - 2, 12, 2)
    arm(0, H - 12, 2, 12)
    arm(W - 12, H - 2, 12, 2)
    arm(W - 2, H - 12, 2, 12)
end

-- top bar: y 11..42, bottom rule at 41; content row y 13..31, centre 22 ----
local topRule = mkRect(L_LINE, WHITE, 14, 41, 404, 1, OP_RULE)

local brandRun = mkRun({ x = 16, cy = 22, size = 11, font = FONT_UI, color = C.brand, tracking = 2.6, bold = 0.45, layer = L_TEXT })
local slashRun = mkRun({ x = 0, cy = 22, size = 11, font = FONT_UI, color = C.slash, layer = L_TEXT })
local titleRun = mkRun({ x = 0, cy = 22, size = 11, font = FONT_UI, color = C.title, tracking = 1.2, layer = L_TEXT })
local chipRun = mkRun({ x = 0, cy = 22, size = 8.5, font = FONT_UI, color = C.chipIdle, tracking = 1.2, layer = L_TEXT })
local chipBox = alphaOutline(WHITE, OP_CHIP_EDGE, L_MARK)
runSet(brandRun, "VAULT")
runSet(slashRun, "/")
runSet(titleRun, "0:0")

local gripNodes = {}
for row = 0, 1 do
    for col = 0, 2 do
        local cx = 402 + 2.5 + col * 5
        local cy = 18 + 2 + row * 4
        gripNodes[#gripNodes + 1] = mkRect(L_MARK, C.grip, cx - 1, cy - 1, 2, 2, 0.34)
    end
end

-- tile 74x74 at 14,53; 1px translucent border; image inside at 15,54 --------
mkRect(L_PLATE, C.tileBg, 14, 53, 74, 74)
local tileBox = alphaOutline(WHITE, OP_EDGE, L_MARK)
outlineSet(tileBox, 14, 53, 74, 74)

local emptyA = mkRun({ x = 51, cy = 83.25, size = 9, font = FONT_MONO, color = C.empty, tracking = 1.4, bold = 0.3, align = "center", layer = L_TEXT })
local emptyB = mkRun({ x = 51, cy = 96.75, size = 9, font = FONT_MONO, color = C.empty, tracking = 1.4, bold = 0.3, align = "center", layer = L_TEXT })

-- who column: x 100..418; name line 70..90, sub line 95..110 ---------------
local nameRun = mkRun({ x = 100, cy = 80, size = 16.5, font = FONT_UI, color = C.name, tracking = 0.1, bold = 0.5, maxW = 318, layer = L_TEXT })
local handleCfg = { x = 100, cy = 102.5, size = 11.5, font = FONT_UI, color = C.handle, maxW = 200, layer = L_TEXT }
local handleItem = mkPlain(handleCfg)
local distCfg = { x = 0, cy = 102.5, size = 11.5, font = FONT_UI, color = C.dist, layer = L_TEXT }
local distItem = mkPlain(distCfg)
local divider = mkRect(L_MARK, WHITE, 0, 95, 1, 15, OP_DIVIDER)

-- chips: y 138, 4 cols 96.5 gap 6, h 43; label at +9,+150.5; value at +9,+165.5
-- The Fust bridge fills them with VISIBLE, STATUS, WEAPON, ACTION (ADS /
-- RELOADING). The vault chips CHEATER / MANIPULATED / MONEY stay commented
-- in render() for another game.
local CHIP_W, CHIP_H, CHIP_Y = 96.5, 43, 138
local chipCols = {}
for i = 1, 4 do
    local x = 14 + (i - 1) * (CHIP_W + 6)
    mkRect(L_PLATE, WHITE, x, CHIP_Y, CHIP_W, CHIP_H, OP_CHIP_BG)
    local box = alphaOutline(WHITE, OP_CHIP_EDGE, L_MARK)
    outlineSet(box, x, CHIP_Y, CHIP_W, CHIP_H)
    local label = mkRun({ x = x + 9, cy = 150.5, size = 8.5, font = FONT_UI, color = C.chipLabel, tracking = 1.1, bold = 0.25, maxW = CHIP_W - 18, layer = L_TEXT })
    local val = mkPlain({ x = x + 9, cy = 165.5, size = 11.5, font = FONT_UI, color = C.bad, maxW = CHIP_W - 18, fitMin = 9, layer = L_TEXT })
    chipCols[i] = { label = label, val = val }
end

local function setChip(i, key, value, color)
    local chip = chipCols[i]
    runSet(chip.label, key, C.chipLabel)
    plainSet(chip.val, value, color)
end

-- HP meter: full width 404 at x 14; label row centre 197.5, track 404x4 at 208
runSet(mkRun({ x = 14, cy = 197.5 + 0.35 * 0.5, size = 9, font = FONT_UI, color = C.meterKey, tracking = 1.2, layer = L_TEXT }), "HP")
local hpVal = mkPlain({ x = 418, cy = 197.5, size = 9.5, font = FONT_UI, color = C.meterVal, align = "right", layer = L_TEXT })
mkRect(L_PLATE, WHITE, 14, 208, 404, 4, OP_TRACK)
local hpFill = mkRect(L_FILL, C.hp, 14, 208, 0, 4)

--[[ LEGACY ARMOR meter (commented out - Fust has no armor stat). For a game
-- with armor, narrow HP to 195 wide at x 14 (label, value at 209, track,
-- fill all 195) and uncomment this track:
runSet(mkRun({ x = 223, cy = 197.5 + 0.35 * 0.5, size = 9, font = FONT_UI, color = C.meterKey, tracking = 1.2, layer = L_TEXT }), "ARMOR")
local armorVal = mkPlain({ x = 418, cy = 197.5, size = 9.5, font = FONT_UI, color = C.meterVal, align = "right", layer = L_TEXT })
mkRect(L_PLATE, WHITE, 223, 208, 195, 4, OP_TRACK)
local armorFill = mkRect(L_FILL, C.armor, 223, 208, 0, 4)
]]

-- ============================================================================
-- State + view + render
-- ============================================================================

local function trimStr(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function numOr(v, fallback)
    local n = tonumber(v)
    if n == nil or n ~= n then return fallback end
    return n
end

local function round(n)
    return floor(n + 0.5)
end

local DASH = "\226\128\148" -- U+2014: placeholder when a field has no value

local function fmtMoney(n)
    local out = tostring(math.max(0, floor(tonumber(n) or 0)))
    while true do
        local nextOut = out:gsub("^(-?%d+)(%d%d%d)", "%1,%2")
        if nextOut == out then break end
        out = nextOut
    end
    return "$" .. out
end

local BASE = {
    noTarget = false, name = "", handle = "", distance = 0,
    visible = true, status = "", weapon = "None",
    ads = false, reloading = false,
    health = 0, maxHealth = 100,
    -- legacy vault fields (used by the commented CHEATER / MANIPULATED / MONEY / ARMOR cells)
    cheater = false, manipulated = false, money = 0,
    armor = 0, maxArmor = 100,
}

local function sanitize(raw)
    local src = type(raw) == "table" and raw or {}
    local out = {}
    out.noTarget = src.noTarget == true
    out.name = type(src.name) == "string" and src.name:sub(1, 40) or BASE.name
    out.handle = type(src.handle) == "string" and src.handle:sub(1, 40) or BASE.handle
    out.distance = math.max(0, round(numOr(src.distance, BASE.distance)))
    if type(src.visible) == "boolean" then
        out.visible = src.visible
    else
        out.visible = BASE.visible
    end
    out.status = type(src.status) == "string" and trimStr(src.status):upper():sub(1, 24) or ""
    out.weapon = type(src.weapon) == "string" and trimStr(src.weapon):sub(1, 40) or ""
    if out.weapon == "" then out.weapon = BASE.weapon end
    out.ads = src.ads == true
    out.reloading = src.reloading == true
    out.maxHealth = clamp(round(numOr(src.maxHealth, BASE.maxHealth)), 1, 9999)
    out.health = clamp(round(numOr(src.health, BASE.health)), 0, out.maxHealth)
    -- legacy vault fields
    out.cheater = src.cheater == true
    out.manipulated = src.manipulated == true
    out.money = math.max(0, round(numOr(src.money, BASE.money)))
    out.maxArmor = clamp(round(numOr(src.maxArmor, BASE.maxArmor)), 1, 9999)
    out.armor = clamp(round(numOr(src.armor, BASE.armor)), 0, out.maxArmor)
    return out
end

local function viewOf(t)
    if t.noTarget then
        return {
            noTarget = true, name = "No Target", handle = "", dist = 0,
            visible = true, status = DASH, weapon = DASH, action = DASH, actionTone = "idle",
            health = 0, maxHealth = 0,
            cheater = false, manipulated = false, money = 0, armor = 0, maxArmor = 0,
        }
    end
    local name = trimStr(t.name)
    if name == "" then name = "unnamed" end
    local handle = (trimStr(t.handle):gsub("^@+", ""))
    local status = t.status
    if status == "" then status = t.visible and "EXPOSED" or "COVERED" end
    local ads, reloading = t.ads == true, t.reloading == true
    local action, actionTone
    if reloading and ads then
        action, actionTone = "ADS+RELOAD", "reload"
    elseif reloading then
        action, actionTone = "RELOADING", "reload"
    elseif ads then
        action, actionTone = "ADS", "ads"
    else
        action, actionTone = DASH, "idle"
    end
    return {
        noTarget = false, name = name, handle = handle, dist = t.distance,
        visible = t.visible == true, status = status, weapon = t.weapon,
        action = action, actionTone = actionTone,
        health = t.health, maxHealth = t.maxHealth,
        cheater = t.cheater == true, manipulated = t.manipulated == true,
        money = t.money, armor = t.armor, maxArmor = t.maxArmor,
    }
end

-- Starts in the NO TARGET state; the Fust bridge fills it live.
local state = sanitize({ noTarget = true })

local function layoutTop(stateTxt, stateCol, edgeCol, edgeAlpha)
    local x = 16
    brandRun.cfg.x = x
    placeRun(brandRun)
    x = x + brandRun.width + 7
    slashRun.cfg.x = x
    placeRun(slashRun)
    x = x + slashRun.width + 7
    titleRun.cfg.x = x
    placeRun(titleRun)
    x = x + titleRun.width + 7 + 4          -- gap 7 + c__state margin-left 4

    runSet(chipRun, stateTxt, stateCol)
    chipRun.cfg.x = x + 7
    placeRun(chipRun)
    outlineSet(chipBox, x, 13, chipRun.width + 14, 18, edgeCol)
    boxAlpha(chipBox, edgeAlpha)
end

local function render()
    local v = viewOf(state)
    currentView.noTarget = v.noTarget

    layoutTop(
        v.noTarget and "NO TARGET" or "LOCKED",
        v.noTarget and C.chipIdle or C.chipLive,
        v.noTarget and WHITE or C.chipLineOn,
        v.noTarget and OP_CHIP_EDGE or OP_CHIP_LIVE
    )

    runSet(nameRun, v.name, C.name)

    -- sub row flows: handle, gap 10, divider 1px, gap 10, dist
    local distTxt = pluralStuds(v.dist)
    local distW = plainSet(distItem, distTxt, C.dist)
    local handleTxt = v.handle ~= "" and ("@" .. v.handle) or "—"
    local handleMaxW = 318 - 21 - distW
    if handleMaxW < 24 then handleMaxW = 24 end
    handleCfg.maxW = handleMaxW
    local handleW = plainSet(handleItem, handleTxt, C.handle)
    handleItem.n.bx = 100

    local divX = 100 + handleW + 10
    setRect(divider, divX, 95, 1, 15)
    distItem.n.bx = divX + 11

    -- VISIBLE / STATUS / WEAPON / ACTION: Fust live fields (bridge / manual API)
    setChip(1, "VISIBLE", v.visible and "true" or "false", v.visible and C.good or C.bad)
    setChip(2, "STATUS", v.status, v.status == "EXPOSED" and C.good or (v.status == "COVERED" and C.bad or C.chipIdle))
    setChip(3, "WEAPON", v.weapon, v.weapon:lower() == "none" and C.chipIdle or C.name)
    setChip(4, "ACTION", v.action, v.actionTone == "reload" and C.reload or (v.actionTone == "ads" and C.ads or C.chipIdle))
    --[[ LEGACY vault chips: comment the four setChip lines above and uncomment
    --   these for CHEATER / MANIPULATED / MONEY.
    setChip(1, "VISIBLE", v.visible and "true" or "false", v.visible and C.good or C.bad)
    setChip(2, "CHEATER", v.cheater and "true" or "false", v.cheater and C.good or C.bad)
    setChip(3, "MANIPULATED", v.manipulated and "true" or "false", v.manipulated and C.good or C.bad)
    setChip(4, "MONEY", fmtMoney(v.money), C.bad)
    ]]

    local active = v.maxHealth > 0
    local label = active and (tostring(round(clamp(v.health, 0, v.maxHealth))) .. "/" .. tostring(round(v.maxHealth))) or "0/0"
    plainSet(hpVal, label, C.meterVal)
    local w = active and (clamp(v.health, 0, v.maxHealth) / v.maxHealth) * 404 or 0
    setRect(hpFill, 14, 208, w, 4)
    --[[ LEGACY armor meter (uncomment with the ARMOR track in the layout):
    local armorOn = v.maxArmor > 0
    local armorLabel = armorOn and (tostring(round(clamp(v.armor, 0, v.maxArmor))) .. "/" .. tostring(round(v.maxArmor))) or "0/0"
    plainSet(armorVal, armorLabel, C.meterVal)
    local aw = armorOn and (clamp(v.armor, 0, v.maxArmor) / v.maxArmor) * 195 or 0
    setRect(armorFill, 223, 208, aw, 4)
    ]]

    if v.noTarget then
        runSet(emptyA, "NO")
        runSet(emptyB, "TARGET")
    else
        runSet(emptyA, "")
        runSet(emptyB, "")
    end
    imgNode.on = (not v.noTarget) and imgLoadedKey ~= nil and imgLoadedKey == avatarState.key

    applyAll()
end

-- ============================================================================
-- Drag + hover (top bar, y 0..42), viewport clamp
-- ============================================================================

local function viewportSize()
    local cam = Workspace.CurrentCamera
    local vp = cam and cam.ViewportSize
    if vp and vp.X > 0 and vp.Y > 0 then return vp.X, vp.Y end
    return 1920, 1080
end

local vw0, vh0 = viewportSize()
px = math.max(0, vw0 - W - 24)
py = clamp(84, 0, math.max(0, vh0 - 32))

local conns = {}
local destroyed = false
local dragging = false
local hover = false
local dragStart, startPX, startPY

local function updateHeaderLook()
    if dragging then
        panelBg.o.Color = C.bgDrag
        panelBg.o.Transparency = OP_PANEL_DRAG
        topRule.o.Transparency = OP_RULE_DRAG
    else
        panelBg.o.Color = C.bg
        panelBg.o.Transparency = OP_PANEL
        topRule.o.Transparency = OP_RULE
    end
    local gripOpacity = dragging and 1 or (hover and 0.8 or 0.34)
    for i = 1, #gripNodes do
        gripNodes[i].o.Transparency = gripOpacity
    end
end

-- Drawing coordinates start at the true top-left of the screen; InputObject.Position
-- is in GUI space with the top-bar inset already subtracted. Add the live inset
-- so hit tests and drag deltas sit exactly on what is drawn.
local GuiService = game:GetService("GuiService")
local guiInset = V2(0, 0)
local function refreshInputInset()
    local ok, inset = pcall(function() return GuiService:GetGuiInset() end)
    if ok and inset and type(inset.X) == "number" and type(inset.Y) == "number" then
        guiInset = V2(inset.X, inset.Y)
    end
end
refreshInputInset()

local function pointOf(input)
    return V2(input.Position.X + guiInset.X, input.Position.Y + guiInset.Y)
end

local function overHeader(point)
    if not visible then return false end
    local lx, ly = point.X - px, point.Y - py
    return lx >= 0 and lx <= W and ly >= 0 and ly <= HEADER_H
end

conns[#conns + 1] = UserInputService.InputBegan:Connect(function(input)
    if not visible or dragging then return end
    local t = input.UserInputType
    if t ~= Enum.UserInputType.MouseButton1 and t ~= Enum.UserInputType.Touch then return end
    refreshInputInset()
    local point = pointOf(input)
    if not overHeader(point) then return end
    dragging = true
    dragStart = point
    startPX, startPY = px, py
    updateHeaderLook()
end)

conns[#conns + 1] = UserInputService.InputChanged:Connect(function(input)
    local t = input.UserInputType
    if dragging then
        if t ~= Enum.UserInputType.MouseMovement and t ~= Enum.UserInputType.Touch then return end
        local point = pointOf(input)
        local vw, vh = viewportSize()
        px = clamp(startPX + (point.X - dragStart.X), 0, math.max(0, vw - W))
        py = clamp(startPY + (point.Y - dragStart.Y), 0, math.max(0, vh - 32))
        applyAll()
    elseif t == Enum.UserInputType.MouseMovement and visible then
        local now = overHeader(pointOf(input))
        if now ~= hover then
            hover = now
            updateHeaderLook()
        end
    end
end)

conns[#conns + 1] = UserInputService.InputEnded:Connect(function(input)
    if not dragging then return end
    local t = input.UserInputType
    if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
        dragging = false
        hover = t == Enum.UserInputType.MouseButton1 and overHeader(pointOf(input)) or false
        updateHeaderLook()
    end
end)

-- ============================================================================
-- Fust bridge: mirror CoreGui.VaultTargetInfo (read-only, Fust is untouched)
-- ============================================================================

local FUST_GUI_NAME = "VaultTargetInfo"
local BRIDGE_POLL = 0.08
local BULLET = "\226\128\162"   -- U+2022: Fust's InfoLabel separator
local MIDDOT = "\194\183"      -- U+00B7: fallback separator

local bridge = {
    enabled = true,
    hasTarget = false,
    sig = false,
    lastPoll = -1,
    hiddenPanel = nil,
    hiddenVisible = true,
}

local function restoreNativePanel()
    if not bridge.hiddenPanel then return end
    local frame, vis = bridge.hiddenPanel, bridge.hiddenVisible
    bridge.hiddenPanel = nil
    pcall(function() frame.Visible = vis end)
end

local function hideNativePanel(frame)
    if not frame then return end
    if bridge.hiddenPanel == frame then
        local ok, vis = pcall(function() return frame.Visible end)
        if ok and vis then pcall(function() frame.Visible = false end) end
        return
    end
    restoreNativePanel()
    local ok, vis = pcall(function() return frame.Visible end)
    bridge.hiddenVisible = (not ok) or vis ~= false
    bridge.hiddenPanel = frame
    pcall(function() frame.Visible = false end)
end

local function childOf(parent, name)
    if not parent then return nil end
    local ok, obj = pcall(function() return parent:FindFirstChild(name) end)
    if ok then return obj end
    return nil
end

local function childText(parent, name)
    local obj = childOf(parent, name)
    if not obj then return "" end
    local ok, value = pcall(function() return obj.Text end)
    if ok and type(value) == "string" then return value end
    return ""
end

local function stripTrailSeps(s)
    s = trimStr(s)
    while true do
        local before = s
        s = s:gsub("%s+$", "")
        if s:sub(-3) == BULLET then
            s = s:sub(1, -4)
        elseif s:sub(-2) == MIDDOT then
            s = s:sub(1, -3)
        elseif s:sub(-1) == "|" or s:sub(-1) == ":" then
            s = s:sub(1, -2)
        elseif s:sub(-1) == "-" and s:sub(-2, -2) == " " then
            s = s:sub(1, -2)
        end
        if s == before then break end
    end
    return trimStr(s)
end

local function parseFustInfo(info)
    info = trimStr(info or "")
    if info == "" then return "None", 0 end
    local dist = info:match("(%d+)%s*studs?%s*$")
    if not dist then
        local only = stripTrailSeps(info)
        return only ~= "" and only or "None", 0
    end
    local pos = info:match("()%d+%s*studs?%s*$")
    local head = pos and info:sub(1, pos - 1) or ""
    local weapon = stripTrailSeps(head)
    if weapon == "" then weapon = "None" end
    return weapon, tonumber(dist) or 0
end

local function parseFustName(raw)
    raw = trimStr(raw or "")
    if raw == "" then return "No Target", "" end
    local display, user = raw:match("^(.*)%s+%(%s*(@[^%(%)]+)%)$")
    if display then
        display = trimStr(display)
        if display ~= "" then
            return display:sub(1, 40), (trimStr(user):gsub("^@+", ""))
        end
    end
    return raw:sub(1, 40), ""
end

local function formatItemId(id)
    return (tostring(id):gsub("_", " "):gsub("(%a)([%w]*)", function(a, b) return a:upper() .. b end))
end

-- NameLabel is "Display (@Username)" or just "Username". Match that player in
-- Players so the HUD always has both the DisplayName and the @Username (even
-- when they are identical), the UserId for the real headshot, the held tool's
-- ItemId, and Fust's character attributes:
--   ch:GetAttribute("LookAds") == true   -> ADS
--   ch:GetAttribute("GunReload") ~= "0"  -> RELOADING
local function findFustPlayer(name, handle)
    local username = handle ~= "" and handle or name
    if username == "" then return nil end
    local ok, found = pcall(function() return Players:FindFirstChild(username) end)
    if ok and found then return found end
    local okList, list = pcall(function() return Players:GetPlayers() end)
    if okList and type(list) == "table" then
        for i = 1, #list do
            local p = list[i]
            local okName, pname = pcall(function() return p.Name end)
            if okName and pname == username then return p end
        end
    end
    return nil
end

local function readFustFrame(frame)
    local ok, data = pcall(function()
        local parsedName, parsedHandle = parseFustName(childText(frame, "NameLabel"))
        local weapon, distance = parseFustInfo(childText(frame, "InfoLabel"))
        local visRaw = trimStr(childText(frame, "VisLabel")):upper()
        local status = visRaw ~= "" and visRaw:sub(1, 24) or "COVERED"
        local visible = status == "EXPOSED"

        local name, handle = parsedName, parsedHandle
        local uid, ads, reloading = nil, false, false
        local player = findFustPlayer(parsedName, parsedHandle)
        if player then
            local okN, pname = pcall(function() return player.Name end)
            local okD, pdname = pcall(function() return player.DisplayName end)
            local okU, puid = pcall(function() return player.UserId end)
            if okN and type(pname) == "string" and pname ~= "" then handle = pname end
            if okD and type(pdname) == "string" and pdname ~= "" then
                name = pdname
            elseif okN and type(pname) == "string" and pname ~= "" then
                name = pname
            end
            if handle == "" then handle = name end
            if okU and type(puid) == "number" and puid > 0 then uid = floor(puid) end

            local okC, ch = pcall(function() return player.Character end)
            if okC and ch then
                -- held tool ItemId (the inventory viewer's weapon name)
                local okT, tool = pcall(function() return ch:FindFirstChildOfClass("Tool") end)
                if okT and tool then
                    local okI, itemId = pcall(function() return tool:GetAttribute("ItemId") end)
                    if okI and type(itemId) == "string" and itemId ~= "" then
                        weapon = formatItemId(itemId)
                    else
                        local okTN, tname = pcall(function() return tool.Name end)
                        if okTN and type(tname) == "string" and tname ~= "" and weapon == "None" then
                            weapon = tname
                        end
                    end
                end
                -- inventory viewer status hooks
                local okA, a = pcall(function() return ch:GetAttribute("LookAds") end)
                ads = okA and a == true
                local okR, gr = pcall(function() return ch:GetAttribute("GunReload") end)
                reloading = okR and gr ~= nil and gr ~= false and tostring(gr) ~= "0"
            end
        end

        local health, maxHealth = 100, 100
        local hpBg = childOf(frame, "HpBg")
        if hpBg then
            local cur, cap = childText(hpBg, "HpText"):match("^%s*(%d+)%s*/%s*(%d+)%s*$")
            if cur then
                health = tonumber(cur) or 100
                maxHealth = math.max(1, tonumber(cap) or 100)
            else
                local fill = childOf(hpBg, "HpFill")
                local frac = 1
                if fill then
                    local okFrac, value = pcall(function() return fill.Size.X.Scale end)
                    if okFrac and type(value) == "number" then frac = clamp(value, 0, 1) end
                end
                health = round(frac * 100)
                maxHealth = 100
            end
        end

        local avatar = nil
        if uid then
            avatar = uid
        else
            local pfp = childOf(frame, "PFP")
            if pfp then
                local okImg, value = pcall(function() return pfp.Image end)
                if okImg and type(value) == "string"
                    and (value:match("^https?://") or value:sub(1, 11) == "rbxthumb://") then
                    avatar = value
                end
            end
        end

        return {
            name = name, handle = handle, distance = distance,
            visible = visible, status = status, weapon = weapon,
            ads = ads, reloading = reloading,
            health = health, maxHealth = maxHealth, avatar = avatar,
        }
    end)
    if ok and type(data) == "table" then return data end
    return nil
end

local function bridgeSignature(data)
    return table.concat({
        tostring(data.name), tostring(data.handle), tostring(data.distance),
        tostring(data.visible), tostring(data.status), tostring(data.weapon),
        tostring(data.ads), tostring(data.reloading),
        tostring(data.health), tostring(data.maxHealth), tostring(data.avatar),
    }, "\31")
end

local function clearBridgeTarget()
    bridge.hasTarget = false
    bridge.sig = false
    state = sanitize({ noTarget = true })
    requestAvatar(nil)
    render()
end

local function pollBridge()
    if destroyed or not bridge.enabled or CoreGui == nil then return end
    local ok, sg = pcall(function() return CoreGui:FindFirstChild(FUST_GUI_NAME) end)
    if not ok then return end

    if not sg then
        restoreNativePanel()
        if bridge.hasTarget then clearBridgeTarget() end
        return
    end

    local frame = childOf(sg, "Panel")
    if frame then hideNativePanel(frame) end

    local enabled = false
    pcall(function() enabled = sg.Enabled == true end)

    local data = nil
    if enabled and frame then data = readFustFrame(frame) end

    if data then
        local sig = bridgeSignature(data)
        if sig ~= bridge.sig then
            bridge.sig = sig
            bridge.hasTarget = true
            state = sanitize(data)
            requestAvatar(data.avatar)
            render()
        end
    elseif bridge.hasTarget or bridge.sig ~= false then
        clearBridgeTarget()
    end
end

conns[#conns + 1] = RunService.RenderStepped:Connect(function()
    if destroyed or not bridge.enabled then return end
    local now = os.clock()
    if now - bridge.lastPoll < BRIDGE_POLL then return end
    bridge.lastPoll = now
    pollBridge()
    retryAvatar()
end)

-- ============================================================================
-- Public API (getgenv().VaultReticleHUD)
-- ============================================================================

local api = {}

local function shutdown()
    if destroyed then return end
    destroyed = true
    restoreNativePanel()
    for i = 1, #conns do
        pcall(function() conns[i]:Disconnect() end)
    end
    table.clear(conns)
    for i = 1, #nodes do
        pcall(function() nodes[i].o:Remove() end)
    end
    table.clear(nodes)
    if ENV[GLOBAL_NAME] == api then
        ENV[GLOBAL_NAME] = nil
    end
end

function api:setTarget(raw)
    state = sanitize(raw)
    requestAvatar(type(raw) == "table" and raw.avatar or nil)
    render()
    return api
end

function api:clearTarget()
    state = sanitize({ noTarget = true })
    requestAvatar(nil)
    render()
    return api
end

function api:setVisible(on)
    visible = on ~= false
    if not visible then
        dragging = false
        hover = false
        updateHeaderLook()
    end
    applyAll()
    return api
end

function api:setPosition(x, y)
    px = tonumber(x) or px
    py = tonumber(y) or py
    applyAll()
    return api
end

function api:setBridge(on)
    local enabled = on ~= false
    if bridge.enabled == enabled then return api end
    bridge.enabled = enabled
    bridge.hasTarget = false
    bridge.sig = false
    if not enabled then
        restoreNativePanel()
    else
        bridge.lastPoll = -1
        pollBridge()
    end
    return api
end

function api:refresh()
    render()
    return api
end

function api:getFrame()
    return { x = px, y = py, w = W, h = H, visible = visible }
end
api.frame = api.getFrame

function api:destroy()
    shutdown()
end

ENV[GLOBAL_NAME] = api
render()
updateHeaderLook()
pollBridge()
