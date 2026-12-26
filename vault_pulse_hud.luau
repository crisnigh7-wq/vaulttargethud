-- language: Luau, file: vault_pulse_hud.luau, runtime: Roblox executor Drawing API, target: Vault target HUD - Pulse (design 1, 456x175)
--[[
  Vault - Target HUD - Pulse (vitals bar concept, 456x175)
  Gradient card, ring-gauge avatar, ECG trace, dashed rule, status pill with
  pulsing dot, HP readout and ticked HP track.

  Execute it after the Fust script. It mirrors CoreGui.VaultTargetInfo live
  (read-only; the Fust script is untouched):
    NameLabel.Text  -> player matched in Players -> DisplayName + @Username,
                       headshot via UserId (PFP.Image is the fallback)
    VisLabel.Text   -> EXPOSED / COVERED -> status pill
    InfoLabel.Text  -> weapon (held tool ItemId when readable) + studs
    HpBg / HpText   -> HP readout, ring gauge and track
    Character       -> ACT: LookAds -> ADS, GunReload ~= "0" -> RELOADING
  No target (VaultTargetInfo missing or Enabled = false) shows NO TARGET.

  Manual API (call hud:setBridge(false) first if Fust is running):
    local hud = getgenv().VaultPulseHUD
    hud:setTarget({ name="yahiryh6", handle="yahiryh6", distance=1082,
                    visible=true, status="EXPOSED", weapon="Hunting Bow",
                    ads=false, reloading=false, health=100, maxHealth=100,
                    avatar=<userId | rbxthumb:// | http(s) URL | local path | PNG bytes> })\n    hud:clearTarget()        -- NO TARGET state
    hud:setBridge(true|false)
    hud:setVisible(false)    -- hide / show
    hud:setPosition(x, y)    -- top-left in screen px
    hud:getFrame()           -- { x, y, w, h, visible }
    hud:destroy()            -- removes every Drawing object and connection

  Drag: MouseButton1 / Touch anywhere on the card. Deltas come from InputChanged.
  One RenderStepped hook polls CoreGui.VaultTargetInfo every 0.08s and
  re-renders only when a field changes; the same hook animates the rec dot /
  pill glow and steps the ECG leader at 30fps.

  Rounded shapes: native Square.Rounding is probed at load and used when the
  executor honours it; otherwise corners are built from rects + discs / slices
  and outlines from lines + arc segments. The avatar is a 34x34 tile inside the
  ring, circle-cropped through Image.Rounding when the executor supports it.
  Raw PNG bytes go straight into Image.Data, CDN url fallback in Image.Uri.
]]

local DrawingLib = Drawing or (getgenv and getgenv().Drawing)
if type(DrawingLib) ~= "table" or type(DrawingLib.new) ~= "function" then
    warn("[Vault Pulse HUD] this executor has no Drawing library")
    return
end

local ENV = (getgenv and getgenv()) or _G
local GLOBAL_NAME = "VaultPulseHUD"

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
local FONT_ROUND = Fonts.Plex or Fonts.System or Fonts.UI or 0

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

local W, H = 456, 175
local Z_BASE = 20
local L_SHADOW, L_BG, L_LINE, L_PLATE, L_FILL, L_MARK, L_TEXT = -1, 0, 1, 2, 3, 4, 5

local conns = {}
local destroyed = false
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
            if n.place then
                n.place(px, py)
            else
                o.Position = V2(px + n.bx, py + n.by)
            end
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
    -- UTF-8 aware glyph split: multi-byte characters (em dash, middot) are one glyph
    local bi, blen = 1, #text
    while bi <= blen do
        local b = text:byte(bi)
        local step = 1
        if b >= 0xF0 then step = 4
        elseif b >= 0xE0 then step = 3
        elseif b >= 0xC0 then step = 2 end
        if bi + step - 1 > blen then step = 1 end
        local ch = text:sub(bi, bi + step - 1)
        bi = bi + step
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
-- Rounded shapes + lines + circles. Native Rounding is probed once: when the
-- executor honours it a rounded rect is one Drawing object; otherwise it is
-- built from rects + corner discs (opaque) or non-overlapping slices
-- (translucent) and outlines from straight lines + small arc segments.
-- ============================================================================

local roundOK = false
do
    local okNew, probe = pcall(newDraw, RECT_KIND)
    if okNew and probe ~= nil and probe ~= false then
        local okSet = pcall(function() probe.Rounding = 5 end)
        local okGet, val = pcall(function() return probe.Rounding end)
        roundOK = okSet and okGet and type(val) == "number" and math.abs(val - 5) < 0.01
        pcall(function() probe:Remove() end)
    end
end

local imgRoundOK = false
do
    local okNew, probe = pcall(newDraw, "Image")
    if okNew and probe ~= nil and probe ~= false then
        local okSet = pcall(function() probe.Rounding = 5 end)
        local okGet, val = pcall(function() return probe.Rounding end)
        imgRoundOK = okSet and okGet and type(val) == "number" and math.abs(val - 5) < 0.01
        pcall(function() probe:Remove() end)
    end
end

local function setZ(o, layer)
    pcall(function() o.ZIndex = Z_BASE + (layer or 0) end)
end

-- A straight Line node. Drawing lines carry From/To instead of Position, so
-- the node gets a custom place() that applyAll calls with the panel origin.
local function mkLine(layer, color, x1, y1, x2, y2, thickness, opacity)
    local o = newDraw("Line")
    o.Color = color
    o.Thickness = thickness or 1
    o.Transparency = opacity == nil and 1 or clamp(opacity, 0, 1)
    setZ(o, layer)
    o.From = V2(x1, y1)
    o.To = V2(x2, y2)
    o.Visible = false
    local n = mkNode(o, 0, 0, true)
    n.isLine = true
    n.lx1, n.ly1, n.lx2, n.ly2 = x1, y1, x2, y2
    n.place = function(ox, oy)
        o.From = V2(ox + n.lx1, oy + n.ly1)
        o.To = V2(ox + n.lx2, oy + n.ly2)
    end
    return n
end

local function setLine(n, x1, y1, x2, y2, color, opacity)
    n.lx1, n.ly1, n.lx2, n.ly2 = x1, y1, x2, y2
    if color then n.o.Color = color end
    if opacity ~= nil then n.o.Transparency = opacity end
    if n.place then n.place(px, py) end
end

local function tintNode(n, color, opacity)
    n.o.Color = color
    if opacity ~= nil then n.o.Transparency = opacity end
end

local function mkCircle(layer, color, cx, cy, radius, opacity, filled, thickness)
    local o = newDraw("Circle")
    o.Color = color
    o.Position = V2(cx, cy)
    o.Radius = radius
    o.Filled = filled ~= false
    o.Thickness = thickness or 1
    o.Transparency = opacity == nil and 1 or clamp(opacity, 0, 1)
    setZ(o, layer)
    o.Visible = false
    return mkNode(o, cx, cy, true)
end

local function tintGroup(grp, color, opacity)
    for i = 1, #grp.parts do
        local o = grp.parts[i].o
        o.Color = color
        if opacity ~= nil then o.Transparency = opacity end
    end
    return grp
end

local function alphaGroup(grp, opacity)
    for i = 1, #grp.parts do
        grp.parts[i].o.Transparency = opacity
    end
    return grp
end

-- Filled rounded rect. Returns { parts = { nodes... } }.
local function mkRoundFill(color, layer, x, y, w, h, r, opacity)
    opacity = opacity == nil and 1 or clamp(opacity, 0, 1)
    r = math.max(0, math.min(tonumber(r) or 0, math.min(w, h) * 0.5))
    local parts = {}

    if roundOK and r > 0.01 then
        local o = newDraw(RECT_KIND)
        o.Color = color
        o.Position = V2(x, y)
        o.Size = V2(w, h)
        o.Filled = true
        o.Thickness = 1
        o.Transparency = opacity
        o.Rounding = r
        setZ(o, layer)
        o.Visible = false
        parts[1] = mkNode(o, x, y, true)
        return { parts = parts }
    end

    if r <= 0.01 then
        parts[1] = mkRect(layer, color, x, y, w, h, opacity)
        return { parts = parts }
    end

    if opacity < 0.999 then
        -- translucent: horizontal slices, never overlapping, so alpha stays even
        local step = 2
        local bands = math.max(1, math.ceil(r / step))
        local midH = h - 2 * r
        if midH > 0.01 then
            parts[#parts + 1] = mkRect(layer, color, x, y + r, w, midH, opacity)
        end
        for bi = 0, bands - 1 do
            local d0 = bi * step
            local d1 = math.min(r, d0 + step)
            local hh = d1 - d0
            if hh > 0.01 then
                local dmid = (d0 + d1) * 0.5
                local cut = r - math.sqrt(math.max(0, r * r - (r - dmid) ^ 2))
                parts[#parts + 1] = mkRect(layer, color, x + cut, y + d0, w - 2 * cut, hh, opacity)
                parts[#parts + 1] = mkRect(layer, color, x + cut, y + h - d1, w - 2 * cut, hh, opacity)
            end
        end
        return { parts = parts }
    end

    -- opaque: centre band + four corner discs, overlaps invisible when opaque
    local vertical = (w - 2 * r) > 0.01
    local horizontal = (h - 2 * r) > 0.01
    if vertical then
        parts[#parts + 1] = mkRect(layer, color, x + r, y, w - 2 * r, h, opacity)
    end
    if horizontal then
        parts[#parts + 1] = mkRect(layer, color, x, y + r, w, h - 2 * r, opacity)
    end
    if not vertical and not horizontal then
        parts[#parts + 1] = mkCircle(layer, color, x + r, y + r, r, opacity)
    else
        parts[#parts + 1] = mkCircle(layer, color, x + r, y + r, r, opacity)
        parts[#parts + 1] = mkCircle(layer, color, x + w - r, y + r, r, opacity)
        if horizontal then
            parts[#parts + 1] = mkCircle(layer, color, x + r, y + h - r, r, opacity)
            parts[#parts + 1] = mkCircle(layer, color, x + w - r, y + h - r, r, opacity)
        end
    end
    return { parts = parts }
end

-- 1px (or thicker) rounded outline. Returns { parts = { nodes... } }.
local function mkRoundOutline(color, layer, x, y, w, h, r, thickness, opacity)
    thickness = thickness or 1
    opacity = opacity == nil and 1 or clamp(opacity, 0, 1)
    r = math.max(0, math.min(tonumber(r) or 0, math.min(w, h) * 0.5))
    local parts = {}

    if roundOK and r > 0.01 then
        local o = newDraw(RECT_KIND)
        o.Color = color
        o.Position = V2(x + thickness * 0.5, y + thickness * 0.5)
        o.Size = V2(w - thickness, h - thickness)
        o.Filled = false
        o.Thickness = thickness
        o.Transparency = opacity
        o.Rounding = r
        setZ(o, layer)
        o.Visible = false
        parts[1] = mkNode(o, x + thickness * 0.5, y + thickness * 0.5, true)
        return { parts = parts }
    end

    if r <= 0.01 then
        local box = mkOutline(color, layer)
        outlineSet(box, x, y, w, h)
        parts = { box.t, box.b, box.l, box.r }
        if opacity < 0.999 then alphaGroup({ parts = parts }, opacity) end
        return { parts = parts }
    end

    local half = thickness * 0.5
    local x0, y0, x1, y1 = x + half, y + half, x + w - half, y + h - half

    parts[#parts + 1] = mkLine(layer, color, x0 + r, y0, x1 - r, y0, thickness, opacity)
    parts[#parts + 1] = mkLine(layer, color, x0 + r, y1, x1 - r, y1, thickness, opacity)
    parts[#parts + 1] = mkLine(layer, color, x0, y0 + r, x0, y1 - r, thickness, opacity)
    parts[#parts + 1] = mkLine(layer, color, x1, y0 + r, x1, y1 - r, thickness, opacity)

    local SEGS = 5
    local function arc(cx, cy, a0, a1)
        local prevX, prevY
        for s = 0, SEGS do
            local a = a0 + (a1 - a0) * (s / SEGS)
            local ax, ay = cx + math.cos(a) * r, cy + math.sin(a) * r
            if prevX then
                parts[#parts + 1] = mkLine(layer, color, prevX, prevY, ax, ay, thickness, opacity)
            end
            prevX, prevY = ax, ay
        end
    end
    arc(x0 + r, y0 + r, math.pi, math.pi * 1.5)
    arc(x1 - r, y0 + r, math.pi * 1.5, math.pi * 2)
    arc(x1 - r, y1 - r, 0, math.pi * 0.5)
    arc(x0 + r, y1 - r, math.pi * 0.5, math.pi)

    return { parts = parts }
end

-- Half-circle caps for rings/arcs: returns a list of line nodes spanning
-- angles a0..a1 (radians, clockwise in screen space) around (cx, cy).
local function mkArcLines(layer, color, cx, cy, radius, a0, a1, segments, thickness, opacity)
    local lines = {}
    local prevX, prevY
    for s = 0, segments do
        local a = a0 + (a1 - a0) * (s / segments)
        local ax, ay = cx + math.cos(a) * radius, cy + math.sin(a) * radius
        if prevX then
            lines[#lines + 1] = mkLine(layer, color, prevX, prevY, ax, ay, thickness, opacity)
        end
        prevX, prevY = ax, ay
    end
    return lines
end

-- ============================================================================
-- Extra shapes for Pulse / Halo: per-corner rounded fills and resizable
-- capsule pills. Native Square.Rounding when the executor honours it; else
-- rects + discs (uniform opaque), horizontal slices (translucent / mixed
-- corners) and line arcs, so every corner stays round on every executor.
-- ============================================================================

local function mixrgb(r1, g1, b1, r2, g2, b2, t)
    t = clamp(t, 0, 1)
    return C3(floor(r1 + (r2 - r1) * t + 0.5),
              floor(g1 + (g2 - g1) * t + 0.5),
              floor(b1 + (b2 - b1) * t + 0.5))
end

local function radius_cut(r, d)
    if d >= r or r <= 0 then return 0 end
    return r - math.sqrt(math.max(0, r * r - (r - d) ^ 2))
end

-- radii order: topLeft, topRight, bottomRight, bottomLeft
local function mkRoundFillEx(color, layer, x, y, w, h, rTL, rTR, rBR, rBL, opacity)
    opacity = opacity == nil and 1 or clamp(opacity, 0, 1)
    local lim = math.min(w, h) * 0.5
    rTL = clamp(tonumber(rTL) or 0, 0, lim)
    rTR = clamp(tonumber(rTR) or 0, 0, lim)
    rBR = clamp(tonumber(rBR) or 0, 0, lim)
    rBL = clamp(tonumber(rBL) or 0, 0, lim)
    local parts = {}
    local same = math.abs(rTL - rTR) < 0.01 and math.abs(rTL - rBR) < 0.01 and math.abs(rTL - rBL) < 0.01
    local maxR = math.max(rTL, rTR, rBR, rBL)

    if roundOK and same and maxR > 0.01 then
        local o = newDraw(RECT_KIND)
        o.Color = color
        o.Position = V2(x, y)
        o.Size = V2(w, h)
        o.Filled = true
        o.Thickness = 1
        o.Transparency = opacity
        o.Rounding = maxR
        setZ(o, layer)
        o.Visible = false
        parts[1] = mkNode(o, x, y, true)
        return { parts = parts }
    end

    if maxR <= 0.01 then
        parts[1] = mkRect(layer, color, x, y, w, h, opacity)
        return { parts = parts }
    end

    if opacity >= 0.999 then
        -- opaque: exact geometry when each edge pair shares a radius
        -- (uniform corners, top-only caps, bottom-only bands, capsules)
        local topPair = math.abs(rTL - rTR) < 0.01
        local botPair = math.abs(rBL - rBR) < 0.01
        if topPair and botPair and (maxR <= 0.01 or rTL + rBL <= h + 0.01) then
            local rT, rB = rTL, rBL
            local midY0, midY1 = y + rT, y + h - rB
            if midY1 - midY0 > 0.01 then
                parts[#parts + 1] = mkRect(layer, color, x, midY0, w, midY1 - midY0, opacity)
            end
            local twinCap = math.abs(rT - rB) < 0.01 and math.abs((midY1 - midY0)) <= 0.01
            if rT > 0.01 then
                if w - 2 * rT > 0.01 then
                    parts[#parts + 1] = mkRect(layer, color, x + rT, y, w - 2 * rT, rT, opacity)
                end
                parts[#parts + 1] = mkCircle(layer, color, x + rT, y + rT, rT, opacity)
                if w - 2 * rT > 0.01 then
                    parts[#parts + 1] = mkCircle(layer, color, x + w - rT, y + rT, rT, opacity)
                end
            end
            if rB > 0.01 then
                if w - 2 * rB > 0.01 then
                    parts[#parts + 1] = mkRect(layer, color, x + rB, y + h - rB, w - 2 * rB, rB, opacity)
                end
                if not twinCap then
                    parts[#parts + 1] = mkCircle(layer, color, x + rB, y + h - rB, rB, opacity)
                    if w - 2 * rB > 0.01 then
                        parts[#parts + 1] = mkCircle(layer, color, x + w - rB, y + h - rB, rB, opacity)
                    end
                end
            end
            return { parts = parts }
        end
    end

    -- slices: one band per 2px of corner depth; colour-agnostic (opaque slices
    -- never overlap, translucent slices are non-overlapping horizontal slabs)
    local step = 2
    local topZone = math.max(rTL, rTR)
    local botZone = math.max(rBL, rBR)
    local midY0 = y + topZone
    local midY1 = y + h - botZone
    if midY1 - midY0 > 0.01 then
        parts[#parts + 1] = mkRect(layer, color, x, midY0, w, midY1 - midY0, opacity)
    end
    local topBands = math.max(1, ceil(topZone / step))
    for bi = 0, topBands - 1 do
        local d0 = bi * step
        local d1 = math.min(topZone, d0 + step)
        local hh = d1 - d0
        if hh > 0.01 then
            local cl = radius_cut(rTL, d1)
            local cr = radius_cut(rTR, d1)
            parts[#parts + 1] = mkRect(layer, color, x + cl, y + d0, w - cl - cr, hh, opacity)
        end
    end
    local botBands = math.max(1, ceil(botZone / step))
    for bi = 0, botBands - 1 do
        local d0 = bi * step
        local d1 = math.min(botZone, d0 + step)
        local hh = d1 - d0
        if hh > 0.01 then
            local cl = radius_cut(rBL, d1)
            local cr = radius_cut(rBR, d1)
            parts[#parts + 1] = mkRect(layer, color, x + cl, y + h - d1, w - cl - cr, hh, opacity)
        end
    end
    return { parts = parts }
end

-- Resizable capsule pill (radius = h / 2). Fill and 1px outline are created
-- once and moved / resized by pillSet, so labels of any width get a real pill
-- behind them without rebuilding objects.
local PILL_ARC_SEGS = 6

local function mkPill(color, layer, outlineColor, x, y, w, h, opacity)
    opacity = opacity == nil and 1 or clamp(opacity, 0, 1)
    local p = { kind = "parts", x = x, y = y, w = w, h = h, opacity = opacity }
    if roundOK then
        local fill = newDraw(RECT_KIND)
        fill.Color = color
        fill.Filled = true
        fill.Thickness = 1
        fill.Transparency = opacity
        setZ(fill, layer)
        fill.Visible = false
        p.kind = "native"
        p.fill = mkNode(fill, x, y, true)
        local line = newDraw(RECT_KIND)
        line.Color = outlineColor
        line.Filled = false
        line.Thickness = 1
        line.Transparency = 1
        setZ(line, layer + 1)
        line.Visible = false
        p.line = mkNode(line, x + 0.5, y + 0.5, true)
        p.fillObj, p.lineObj = fill, line
        p.outlineColor = outlineColor
    else
        p.mid = mkRect(layer, color, x, y, w, h, opacity)
        p.discL = mkCircle(layer, color, x, y, 1, opacity)
        p.discR = mkCircle(layer, color, x, y, 1, opacity)
        p.top = mkLine(layer + 1, outlineColor, 0, 0, 0, 0, 1, 1)
        p.bot = mkLine(layer + 1, outlineColor, 0, 0, 0, 0, 1, 1)
        p.arcL = mkArcLines(layer + 1, outlineColor, x, y, 1, 0, 0, PILL_ARC_SEGS, 1, 1)
        p.arcR = mkArcLines(layer + 1, outlineColor, x, y, 1, 0, 0, PILL_ARC_SEGS, 1, 1)
    end
    return p
end

local function pillSet(p, x, y, w, h, color, outlineColor, opacity)
    w = math.max(2, w)
    h = math.max(2, h)
    local r = h * 0.5
    p.x, p.y, p.w, p.h = x, y, w, h
    if color then p.color = color end
    if outlineColor then p.outlineColor = outlineColor end
    if opacity ~= nil then p.opacity = opacity end
    local c = p.color
    local oc = p.outlineColor
    local op = p.opacity
    if p.kind == "native" then
        local f = p.fillObj
        f.Color = c
        f.Transparency = op
        f.Rounding = r
        p.fill.bx, p.fill.by = x, y
        f.Size = V2(w, h)
        local l = p.lineObj
        l.Color = oc
        l.Rounding = math.max(0, r - 0.5)
        p.line.bx, p.line.by = x + 0.5, y + 0.5
        l.Size = V2(math.max(1, w - 1), math.max(1, h - 1))
        if p.fill then p.fill.on = true end
        p.line.on = true
        return
    end
    -- fill: middle rect + two half discs, tangent (no overlap, even alpha)
    p.mid.bx, p.mid.by = x + r, y
    p.mid.o.Size = V2(math.max(0.01, w - 2 * r), h)
    p.mid.o.Color = c
    p.mid.o.Transparency = op
    p.mid.on = true
    p.discL.bx, p.discL.by = x + r, y + r
    p.discL.o.Radius = r
    p.discL.o.Color = c
    p.discL.o.Transparency = op
    p.discL.on = true
    p.discR.bx, p.discR.by = x + w - r, y + r
    p.discR.o.Radius = r
    p.discR.o.Color = c
    p.discR.o.Transparency = op
    p.discR.on = true
    -- outline: top, bottom, left arc (pi/2 -> 3pi/2), right arc (-pi/2 -> pi/2)
    setLine(p.top, x + r, y + 0.5, x + w - r, y + 0.5, oc, 1)
    setLine(p.bot, x + r, y + h - 0.5, x + w - r, y + h - 0.5, oc, 1)
    local lcx, lcy = x + r, y + r
    local rcx, rcy = x + w - r, y + r
    for s = 1, #p.arcL do
        local t0 = (s - 1) / PILL_ARC_SEGS
        local t1 = s / PILL_ARC_SEGS
        local a0 = math.pi * 0.5 + math.pi * t0
        local a1 = math.pi * 0.5 + math.pi * t1
        setLine(p.arcL[s], lcx + math.cos(a0) * r, lcy + math.sin(a0) * r,
                          lcx + math.cos(a1) * r, lcy + math.sin(a1) * r, oc, 1)
        local b0 = -math.pi * 0.5 + math.pi * t0
        local b1 = -math.pi * 0.5 + math.pi * t1
        setLine(p.arcR[s], rcx + math.cos(b0) * r, rcy + math.sin(b0) * r,
                          rcx + math.cos(b1) * r, rcy + math.sin(b1) * r, oc, 1)
    end
end
-- ============================================================================
-- Avatar pipeline: userId / rbxthumb / http(s) URL / local path -> Image.Data
-- ============================================================================

local img, imgNode
local IMG_W, IMG_H = 34, 34          -- the layout sets these to the tile's inner box
local currentView = { noTarget = true }
local avatarCache = {}               -- key -> { bytes | uri | asset }
local avatarState = { key = nil, token = 0, spec = nil, pending = false, failures = 0, nextTry = 0 }
local imgLoadedKey = nil
local avatarChanged = nil -- layout assigns this so the tile fallback re-renders when bytes land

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
            if avatarChanged then
                avatarChanged()
            else
                imgNode.on = (not currentView.noTarget) and imgLoadedKey == avatarState.key
                applyAll()
            end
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
        if avatarChanged then
            avatarChanged()
        else
            imgNode.on = (not currentView.noTarget) and imgLoadedKey ~= nil and imgLoadedKey == avatarState.key
            applyAll()
        end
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
-- ============================================================================
-- Pulse layout (456 x 175). Vitals bar: gradient card, ring-gauge avatar,
-- ECG trace, dashed rule, status pill, HP readout + ticked track.
-- ============================================================================

local C = {
    shadow     = C3(0, 0, 0),
    bgTop      = C3(20, 24, 27),     -- #14181b
    bgB1       = C3(16, 19, 22),
    bgB2       = C3(13, 16, 19),
    bgB3       = C3(12, 14, 17),
    border     = C3(35, 39, 43),     -- rgba(255,255,255,.08) over card
    highlight  = C3(34, 38, 41),     -- inset top line rgba(255,255,255,.06)
    lime       = C3(198, 255, 58),   -- #c6ff3a
    red        = C3(255, 93, 85),    -- #ff5d55
    recText    = C3(154, 165, 177),  -- #9aa5b1
    id         = C3(139, 149, 161),  -- #8b95a1
    name       = C3(239, 242, 244),  -- #eff2f4
    sub        = C3(139, 149, 161),
    dotDim     = C3(75, 84, 95),     -- #4b545f
    discEdge   = C3(16, 20, 24),     -- #101418
    disc1      = C3(31, 38, 44),     -- #1f262c
    disc2      = C3(40, 49, 56),     -- #283138
    disc3      = C3(46, 56, 64),     -- #2e3840
    rim        = C3(36, 42, 47),
    initColor  = C3(231, 237, 242),  -- #e7edf2
    muted      = C3(111, 121, 133),  -- #6f7985
    tagBg      = C3(22, 25, 29),     -- rgba(255,255,255,.045) over card
    tagBorder  = C3(36, 40, 44),     -- rgba(255,255,255,.06) over card
    tagEm      = C3(102, 112, 124),  -- #66707c
    tagVal     = C3(213, 220, 227),  -- #d5dce3
    actionIdle = C3(139, 149, 161),
    ads        = C3(255, 176, 32),   -- #ffb020
    reload     = C3(255, 107, 94),   -- #ff6b5e
    pillOnBg   = C3(31, 39, 24),
    pillOnBd   = C3(84, 108, 35),
    pillOffBg  = C3(34, 24, 26),
    pillOffBd  = C3(99, 44, 43),
    pillOffTxt = C3(255, 128, 120),  -- #ff8078
    rule       = C3(31, 34, 37),     -- dashed rgba(255,255,255,.08)
    hpSmall    = C3(125, 135, 148),  -- #7d8794
    hpVal      = C3(239, 242, 244),
    hpLow      = C3(255, 109, 97),   -- #ff6d61
    track      = C3(31, 34, 37),     -- rgba(255,255,255,.08)
    fill       = C3(163, 235, 42),   -- between #7ddc1f and #c6ff3a
    fillLow    = C3(255, 86, 70),
    tick       = C3(9, 11, 13),
    ecgOff     = C3(72, 79, 86),
}

local R_CARD = 24

-- card: top colour, then bottom-rounded gradient bands ------------------------
mkRoundFill(C.bgTop, L_BG, 0, 0, W, H, R_CARD, 1)
mkRoundFillEx(C.bgB1, L_BG, 0, 76, W, H - 76, 0, 0, R_CARD, R_CARD, 1)
mkRoundFillEx(C.bgB2, L_BG, 0, 121, W, H - 121, 0, 0, R_CARD, R_CARD, 1)
mkRoundOutline(C.border, L_LINE, 0, 0, W, H, R_CARD, 1)
mkRect(L_LINE, C.highlight, 26, 1, W - 52, 1, 0.9)

-- top strip: rec dot + VITALS // LIVE, target id, grip dots ------------------
local recDot = mkCircle(L_MARK, C.lime, 19, 20.5, 3)
local recGlow = mkCircle(L_MARK, C.lime, 19, 20.5, 6.5, 0.2)
local recRun = mkRun({ x = 28, cy = 20.5, size = 9, font = FONT_MONO, color = C.recText, tracking = 1.44, maxW = 150, layer = L_TEXT })
runSet(recRun, "VITALS // LIVE")
local idRun = mkRun({ x = 420, cy = 20.5, size = 9, font = FONT_MONO, color = C.id, tracking = 1.44, align = "right", maxW = 140, layer = L_TEXT })
for gy = 0, 2 do
    for gx = 0, 1 do
        mkCircle(L_MARK, C.recText, 431 + gx * 5, 15 + gy * 5, 1, 0.45)
    end
end

-- avatar: 56x56 ring gauge at 16,37; inner disc 40px; headshot 34x34 ---------
local AV_X, AV_Y = 16, 37
local CX, CY = AV_X + 28, AV_Y + 28
mkCircle(L_PLATE, C.discEdge, CX, CY, 20, 1)
mkCircle(L_PLATE, C.disc1, CX - 3.5, CY - 5.5, 14, 1)
mkCircle(L_PLATE, C.disc2, CX - 4.5, CY - 6.5, 8.5, 1)
mkCircle(L_PLATE, C.disc3, CX - 5.5, CY - 7.5, 4, 1)
mkCircle(L_MARK, C.rim, CX, CY, 20, 1, false, 1)

local RING_R, RING_SEG = 24, 48
mkArcLines(L_MARK, C3(255, 255, 255), CX, CY, RING_R, -math.pi, math.pi, RING_SEG, 2.5, 0.11)
local ringGlow = mkArcLines(L_MARK, C.lime, CX, CY, RING_R, -math.pi, math.pi, RING_SEG, 5, 0.16)
local ringFg = mkArcLines(L_MARK, C.lime, CX, CY, RING_R, -math.pi, math.pi, RING_SEG, 2.5, 1)
local capStart = mkCircle(L_MARK, C.lime, CX, CY, 1.4)
local capEnd = mkCircle(L_MARK, C.lime, CX, CY, 1.4)

img = newDraw("Image")
img.Transparency = 1
img.Color = C3(255, 255, 255)
img.ZIndex = Z_BASE + L_FILL
img.Size = V2(34, 34)
if imgRoundOK then pcall(function() img.Rounding = 17 end) end
img.Visible = false
imgNode = mkNode(img, CX - 17, CY - 17, false)
local initRun = mkRun({ x = CX, cy = CY, size = 20, font = FONT_ROUND, color = C.initColor, bold = 0.6, align = "center", layer = L_TEXT })

-- who block: name, handle . dist, WPN / ACT tags -----------------------------
local WHO_X = 85
local nameRun = mkRun({ x = WHO_X, cy = 48, size = 20, font = FONT_UI, color = C.name, bold = 0.65, maxW = 212, layer = L_TEXT })
local handleRun = mkRun({ x = WHO_X, cy = 68.5, size = 10, font = FONT_MONO, color = C.sub, tracking = 0.2, maxW = 110, layer = L_TEXT })
local subDot = mkCircle(L_MARK, C.dotDim, WHO_X, 68.5, 1.5)
local distRun = mkRun({ x = WHO_X, cy = 68.5, size = 10, font = FONT_MONO, color = C.sub, tracking = 0.2, maxW = 140, layer = L_TEXT })

local TAG_Y, TAG_H = 83, 19
local TAG1_X, TAG1_W = 85, 146
local TAG2_X, TAG2_W = 237, 100
mkRoundFill(C.tagBg, L_PLATE, TAG1_X, TAG_Y, TAG1_W, TAG_H, 7, 1)
mkRoundOutline(C.tagBorder, L_LINE, TAG1_X, TAG_Y, TAG1_W, TAG_H, 7, 1)
mkRoundFill(C.tagBg, L_PLATE, TAG2_X, TAG_Y, TAG2_W, TAG_H, 7, 1)
mkRoundOutline(C.tagBorder, L_LINE, TAG2_X, TAG_Y, TAG2_W, TAG_H, 7, 1)
local TAG_CY = TAG_Y + TAG_H * 0.5
local emWpn = mkRun({ x = TAG1_X + 7, cy = TAG_CY, size = 8, font = FONT_MONO, color = C.tagEm, tracking = 1.12, layer = L_TEXT })
runSet(emWpn, "WPN")
local valWpn = mkRun({ x = TAG1_X + 26, cy = TAG_CY, size = 10, font = FONT_MONO, color = C.tagVal, maxW = 110, layer = L_TEXT })
local emAct = mkRun({ x = TAG2_X + 7, cy = TAG_CY, size = 8, font = FONT_MONO, color = C.tagEm, tracking = 1.12, layer = L_TEXT })
runSet(emAct, "ACT")
local valAct = mkRun({ x = TAG2_X + 26, cy = TAG_CY, size = 10, font = FONT_MONO, color = C.actionIdle, maxW = 62, layer = L_TEXT })
valWpn.cfg.x = TAG1_X + 7 + emWpn.width + 6
valAct.cfg.x = TAG2_X + 7 + emAct.width + 6

-- status pill: 90x26 at 350,37 -------------------------------------------------
local PILL_X, PILL_Y, PILL_W, PILL_H = 350, 37, 90, 26
local pillFill = mkRoundFill(C.pillOffBg, L_PLATE, PILL_X, PILL_Y, PILL_W, PILL_H, 13, 1)
local pillLine = mkRoundOutline(C.pillOffBd, L_MARK, PILL_X, PILL_Y, PILL_W, PILL_H, 13, 1)
local pillGlow = mkCircle(L_MARK, C.red, PILL_X + 13, PILL_Y + 13, 6, 0.2)
local pillDot = mkCircle(L_MARK, C.red, PILL_X + 13, PILL_Y + 13, 3, 1)
local pillRun = mkRun({ x = PILL_X + 22, cy = PILL_Y + 13.2, size = 9, font = FONT_MONO, tracking = 1.08, bold = 0.45, maxW = 56, layer = L_TEXT })

-- dashed rule at y 114 ---------------------------------------------------------
for dx = 16, 432, 8 do
    mkRect(L_LINE, C.rule, dx, 114, 4, 1, 1)
end

-- ECG: scaled 170x22 trace at 16,130.5 (250x24) --------------------------------
local ECG_X, ECG_Y, ECG_W, ECG_H = 16, 130.5, 250, 24
local ECG_RAW = { {0,14},{30,14},{36,14},{40,6},{45,19},{50,3},{55,14},{86,14},{92,14},{96,8},{100,17},{104,5},{109,14},{170,14} }
local pts = {}
for i = 1, #ECG_RAW do
    pts[i] = { ECG_X + ECG_RAW[i][1] * ECG_W / 170, ECG_Y + ECG_RAW[i][2] * ECG_H / 22 }
end
local ecgBase, ecgGlow = {}, {}
for i = 1, #pts - 1 do
    ecgGlow[i] = mkLine(L_MARK, C.lime, pts[i][1], pts[i][2], pts[i + 1][1], pts[i + 1][2], 4, 0.14)
    ecgBase[i] = mkLine(L_MARK, C.lime, pts[i][1], pts[i][2], pts[i + 1][1], pts[i + 1][2], 1.5, 0.95)
end
local lead = {}
for i = 1, 3 do
    lead[i] = mkLine(L_TEXT, C.lime, ECG_X, ECG_Y, ECG_X, ECG_Y, 2.5, 1)
end

-- HP block: readout row + track with ticks ------------------------------------
local HP_X, HP_W, HP_Y = 282, 158, 153
local smallRun = mkRun({ x = HP_X + HP_W, cy = 138, size = 9, font = FONT_MONO, color = C.hpSmall, tracking = 0.72, align = "right", maxW = 110, layer = L_TEXT })
local hpRun = mkRun({ x = HP_X + 70, cy = 136, size = 19, font = FONT_ROUND, color = C.hpVal, bold = 0.7, align = "right", maxW = 80, layer = L_TEXT })
mkRoundFill(C.track, L_PLATE, HP_X, HP_Y, HP_W, 6, 3, 1)
local fillNode = mkRect(L_FILL, C.fill, HP_X + 2, HP_Y + 1, 0.01, 4, 1)
for k = 1, 10 do
    mkRect(L_MARK, C.tick, HP_X + 15 * k - 0.75, HP_Y, 1.5, 6, 0.8)
end

-- ============================================================================
-- Render: Fust live fields (or the manual API target) -> Pulse
-- ============================================================================

local lowNow = false
local noTargetNow = true

local function setRing(segs, ratio, color, opacity)
    local a0 = -math.pi / 2
    local d = math.pi * 2 / RING_SEG
    local endA = a0 + ratio * math.pi * 2
    for k = 1, RING_SEG do
        local n = segs[k]
        local sA = a0 + (k - 1) * d
        if sA >= endA - 0.0001 then
            n.on = false
            n.o.Visible = false
        else
            local eA = math.min(sA + d, endA)
            n.on = true
            setLine(n, CX + math.cos(sA) * RING_R, CY + math.sin(sA) * RING_R,
                      CX + math.cos(eA) * RING_R, CY + math.sin(eA) * RING_R, color, opacity)
        end
    end
end

local function render()
    local v = viewOf(state)
    currentView = v
    local ratio = v.maxHealth > 0 and clamp(v.health / v.maxHealth, 0, 1) or 0
    local low = (not v.noTarget) and ratio <= 0.3
    local imgOn = (not v.noTarget) and imgLoadedKey ~= nil and imgLoadedKey == avatarState.key
    lowNow, noTargetNow = low, v.noTarget

    local initText = "?"
    if v.noTarget then
        runSet(idRun, "-----", C.id)
        runSet(nameRun, "NO TARGET", C.muted)
        runSet(handleRun, "", C.sub)
        subDot.on = false
        distRun.cfg.x = WHO_X
        runSet(distRun, "0 studs", C.sub)
        runSet(valWpn, DASH, C.tagVal)
        runSet(valAct, DASH, C.actionIdle)
    else
        local hh = hash(v.handle ~= "" and v.handle or v.name):upper()
        runSet(idRun, hh:sub(1, 2) .. "-" .. hh:sub(3, 5), C.id)
        runSet(nameRun, v.name, C.name)
        runSet(handleRun, v.handle ~= "" and ("@" .. v.handle) or "", C.sub)
        local hw = handleRun.width
        if v.handle ~= "" then
            subDot.on = true
            subDot.bx = WHO_X + hw + 7.5
            distRun.cfg.x = WHO_X + hw + 15
        else
            subDot.on = false
            distRun.cfg.x = WHO_X
        end
        runSet(distRun, pluralStuds(v.dist), C.sub)
        runSet(valWpn, v.weapon, v.weapon == "None" and C.muted or C.tagVal)
        local tone = C.actionIdle
        if v.actionTone == "ads" then tone = C.ads elseif v.actionTone == "reload" then tone = C.reload end
        runSet(valAct, v.action, tone)
        initText = v.name:sub(1, 1):upper()
    end

    -- status pill
    local exposed = (not v.noTarget) and v.visible
    local pillColor = exposed and C.lime or C.red
    tintGroup(pillFill, exposed and C.pillOnBg or C.pillOffBg)
    tintGroup(pillLine, exposed and C.pillOnBd or C.pillOffBd)
    tintNode(pillDot, pillColor, 1)
    tintNode(pillGlow, pillColor, 0.2)
    runSet(pillRun, v.status, exposed and C.lime or C.pillOffTxt)

    -- ring gauge + avatar
    local ringColor = low and C.red or C.lime
    setRing(ringGlow, ratio, ringColor, 0.16)
    setRing(ringFg, ratio, ringColor, 1)
    if ratio > 0.004 then
        local a0 = -math.pi / 2
        local endA = a0 + ratio * math.pi * 2
        capStart.on, capEnd.on = true, true
        capStart.bx, capStart.by = CX + math.cos(a0) * RING_R, CY + math.sin(a0) * RING_R
        capEnd.bx, capEnd.by = CX + math.cos(endA) * RING_R, CY + math.sin(endA) * RING_R
        tintNode(capStart, ringColor, 1)
        tintNode(capEnd, ringColor, 1)
    else
        capStart.on, capEnd.on = false, false
        capStart.o.Visible, capEnd.o.Visible = false, false
    end
    imgNode.on = imgOn
    runSet(initRun, (imgOn or v.noTarget) and "" or initText, C.initColor)

    -- HP readout + ticked track
    runSet(smallRun, "/ " .. tostring(round(v.maxHealth)) .. " HP", C.hpSmall)
    hpRun.cfg.x = HP_X + HP_W - smallRun.width - 5
    runSet(hpRun, tostring(round(clamp(v.health, 0, v.maxHealth))), low and C.hpLow or C.hpVal)
    if ratio <= 0.0001 then
        fillNode.on = false
        fillNode.o.Visible = false
    else
        fillNode.on = true
        setRect(fillNode, HP_X + 2, HP_Y + 1, (HP_W - 4) * ratio, 4, low and C.fillLow or C.fill)
    end

    -- ECG colours
    local ecgColor = v.noTarget and C.ecgOff or (low and C.red or C.lime)
    for i = 1, #ecgBase do
        tintNode(ecgBase[i], ecgColor, v.noTarget and 0.55 or 0.95)
        tintNode(ecgGlow[i], ecgColor, v.noTarget and 0.0 or 0.14)
    end
    for i = 1, #lead do
        if v.noTarget then
            lead[i].on = false
            lead[i].o.Visible = false
        else
            lead[i].o.Color = low and C.red or C.lime
        end
    end

    applyAll()
end

avatarChanged = render

-- rec dot pulse, pill glow pulse, ECG leader at 30fps -------------------------
local lastTick = 0
local NSEG = #ecgBase

conns[#conns + 1] = RunService.RenderStepped:Connect(function()
    if destroyed or not visible then return end
    local t = os.clock()
    local wave = 0.5 + 0.5 * math.cos((t % 2.2) / 2.2 * math.pi * 2)
    recDot.o.Transparency = 0.25 + 0.75 * wave
    recGlow.o.Transparency = 0.06 + 0.2 * wave
    pillGlow.o.Transparency = 0.08 + 0.2 * wave
    if t - lastTick < 1 / 30 then return end
    lastTick = t
    if noTargetNow then return end
    local period = lowNow and 0.8 or 2.6
    local s = ((t % period) / period) * NSEG
    local baseIdx = floor(s)
    local color = lowNow and C.red or C.lime
    for j = 0, 2 do
        local k = ((baseIdx + j - 1) % NSEG) + 1
        local a, b = pts[k], pts[k + 1]
        local n = lead[j + 1]
        n.on = true
        setLine(n, a[1], a[2], b[1], b[2], color, 1)
        if visible then n.o.Visible = true end
    end
end)
-- ============================================================================
-- Drag (whole panel) + viewport clamp
-- ============================================================================

local function viewportSize()
    local cam = Workspace.CurrentCamera
    local vp = cam and cam.ViewportSize
    if vp and vp.X > 0 and vp.Y > 0 then return vp.X, vp.Y end
    return 1920, 1080
end

local vw0, vh0 = viewportSize()
px = math.max(0, vw0 - W - 24)
py = clamp(84, 0, math.max(0, vh0 - H - 24))

local dragging = false
local dragStart, startPX, startPY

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

local function overPanel(point)
    if not visible then return false end
    local lx, ly = point.X - px, point.Y - py
    return lx >= 0 and lx <= W and ly >= 0 and ly <= H
end

conns[#conns + 1] = UserInputService.InputBegan:Connect(function(input)
    if destroyed or not visible or dragging then return end
    local t = input.UserInputType
    if t ~= Enum.UserInputType.MouseButton1 and t ~= Enum.UserInputType.Touch then return end
    refreshInputInset()
    local point = pointOf(input)
    if not overPanel(point) then return end
    dragging = true
    dragStart = point
    startPX, startPY = px, py
end)

conns[#conns + 1] = UserInputService.InputChanged:Connect(function(input)
    if destroyed or not dragging then return end
    local t = input.UserInputType
    if t ~= Enum.UserInputType.MouseMovement and t ~= Enum.UserInputType.Touch then return end
    local point = pointOf(input)
    local vw, vh = viewportSize()
    px = clamp(startPX + (point.X - dragStart.X), 0, math.max(0, vw - W))
    py = clamp(startPY + (point.Y - dragStart.Y), 0, math.max(0, vh - H))
    applyAll()
end)

conns[#conns + 1] = UserInputService.InputEnded:Connect(function(input)
    if not dragging then return end
    local t = input.UserInputType
    if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
        dragging = false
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
-- Public API (getgenv().VaultPulseHUD)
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
    if not visible then dragging = false end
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
pollBridge()
