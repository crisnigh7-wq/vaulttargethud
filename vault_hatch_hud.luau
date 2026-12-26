local DrawingLib = Drawing or (getgenv and getgenv().Drawing)
if type(DrawingLib) ~= "table" or type(DrawingLib.new) ~= "function" then
    warn("[Vault HATCH] this executor has no Drawing library")
    return
end

local ENV = (getgenv and getgenv()) or _G
local GLOBAL_NAME = "VaultHatchHUD"

do
    local old = ENV[GLOBAL_NAME]
    if type(old) == "table" and type(old.destroy) == "function" then
        pcall(function() old:destroy() end)
    end
end

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local CoreGui = nil
pcall(function() CoreGui = game:GetService("CoreGui") end)
local LocalPlayer = Players.LocalPlayer

local newDraw = DrawingLib.new

-- Executor compat: classic Drawing exposes filled rects as "Square", newer as "Rectangle".
local RECT_KIND = "Rectangle"
do
    local ok, probe = pcall(newDraw, "Rectangle")
    if ok and probe ~= nil and probe ~= false then
        pcall(function() probe:Remove() end)
    else
        local ok2, probe2 = pcall(newDraw, "Square")
        if ok2 and probe2 ~= nil and probe2 ~= false then
            RECT_KIND = "Square"
            pcall(function() probe2:Remove() end)
        else
            warn("[Vault HATCH] this executor supports neither Drawing Rectangle nor Square")
            return
        end
    end
end

local V2 = Vector2.new
local C3 = Color3.fromRGB
local floor, ceil, clamp, abs = math.floor, math.ceil, math.clamp, math.abs
local Fonts = DrawingLib.Fonts or {}
local FONT_MONO = Fonts.Monospace or Fonts.Mono or 3
local FONT_UI = Fonts.UI or Fonts.Plex or Fonts.System or 0
local FONT_BOLD = FONT_UI

-- Vault HUD font selector: the main script sets getgenv().VaultHudFont to one of
-- the five Drawing font ids (0 UI, 1 System, 2 Plex, 3 Monospace, 4 Montserrat).
-- Read once at load; reload the panel to apply a new pick (same as the target HUDs).
do
    local sel = tonumber(getgenv and getgenv().VaultHudFont)
    if sel and sel >= 0 and sel <= 4 then
        FONT_UI, FONT_BOLD, FONT_MONO = sel, sel, sel
    end
end

local function rgb(r, g, b)
    return C3(r, g, b)
end

local function mix(a, b, t)
    t = clamp(t, 0, 1)
    -- a.R / b.R are Color3 components (0..1); scale back to 0..255 for fromRGB
    local r = floor((a.R * (1 - t) + b.R * t) * 255 + 0.5)
    local g = floor((a.G * (1 - t) + b.G * t) * 255 + 0.5)
    local bl = floor((a.B * (1 - t) + b.B * t) * 255 + 0.5)
    return C3(clamp(r, 0, 255), clamp(g, 0, 255), clamp(bl, 0, 255))
end

-- Shared set palette: dark hairline industrial, colour only for data semantics.
local P = {
    bg = rgb(6, 7, 9),
    panel = rgb(15, 18, 24), panelTop = rgb(17, 21, 27), panelBot = rgb(12, 15, 20),
    inset = rgb(8, 10, 14), track = rgb(7, 9, 13), row = rgb(19, 22, 28), field = rgb(20, 23, 29),
    line = rgb(35, 38, 44), line2 = rgb(52, 56, 64), faint = rgb(24, 27, 33), groove = rgb(38, 43, 51),
    text = rgb(238, 241, 245), bright = rgb(244, 246, 249), muted = rgb(138, 147, 162), dim = rgb(91, 100, 114), ghost = rgb(80, 88, 102),
    good = rgb(75, 224, 123), bad = rgb(255, 93, 85), warn = rgb(242, 193, 78), info = rgb(76, 201, 240),
    amber = rgb(255, 194, 77), violet = rgb(177, 140, 255), steel = rgb(106, 169, 255), mint = rgb(111, 224, 166), rose = rgb(255, 155, 176),
    relayR = rgb(232, 86, 77), relayB = rgb(76, 141, 255), relayG = rgb(67, 209, 122), relayY = rgb(232, 194, 58),
    ink = rgb(10, 12, 16),
}

local Z_BASE = 20
local L_BG, L_PLATE, L_FILL, L_MARK, L_TEXT = 0, 1, 2, 3, 5

local W, H = 0, 0
local px, py = 0, 0
local visible = true
local nodes = {}
local conns = {}
local destroyed = false

-- Native Fust ScreenGuis this HUD replaces (hidden while the bridge runs)
local hiddenNative = nil

local function mkNode(obj, bx, by, on)
    local n = { o = obj, bx = bx or 0, by = by or 0, on = on ~= false }
    nodes[#nodes + 1] = n
    return n
end

-- write-on-change: only touch Position/Visible when the computed value differs
-- from what was last written (per-node _lx/_ly/_lv cache). On a drag this runs
-- for every node on every mouse move; skipping unchanged writes is the win.
local function applyAll()
    local vis = visible
    for i = 1, #nodes do
        local n = nodes[i]
        local o = n.o
        if vis and n.on then
            if n.place then
                n.place(px, py)
            else
                local nx, ny = px + n.bx, py + n.by
                if n._lx ~= nx or n._ly ~= ny then
                    o.Position = V2(nx, ny)
                    n._lx, n._ly = nx, ny
                end
            end
            if n._lv ~= true then o.Visible = true; n._lv = true end
        elseif n._lv ~= false then
            o.Visible = false; n._lv = false
        end
    end
end

-- Lynx style: Transparency is opacity (1 = solid, 0 = invisible). Every fill in
-- this file passes 1 on purpose and uses opaque blended colours, so overlaps
-- never show seams and nothing underneath bleeds through.
local function mkRect(layer, color, x, y, w, h)
    local r = newDraw(RECT_KIND)
    r.Color = color
    r.Position = V2(x, y)
    r.Size = V2(w, h)
    r.Filled = true
    r.Thickness = 1
    r.Transparency = 1
    r.ZIndex = Z_BASE + layer
    r.Visible = false
    return mkNode(r, x, y, true)
end

local function setRect(n, x, y, w, h, color)
    n.bx, n.by = x, y
    if n._lw ~= w or n._lh ~= h then n.o.Size = V2(w, h); n._lw, n._lh = w, h end
    if color and n._lc ~= color then n.o.Color = color; n._lc = color end
end

local function show(n, on)
    n.on = on ~= false
end

-- Native Rounding is probed once: honoured executors get true rounded corners,
-- the rest get crisp 0px corners (all panels stay readable either way).
local roundOK = false
do
    local ok, probe = pcall(newDraw, RECT_KIND)
    if ok and probe ~= nil and probe ~= false then
        local okSet = pcall(function() probe.Rounding = 5 end)
        local okGet, val = pcall(function() return probe.Rounding end)
        roundOK = okSet and okGet and type(val) == "number" and math.abs(val - 5) < 0.01
        pcall(function() probe:Remove() end)
    end
end

local function mkRoundFill(color, layer, x, y, w, h, r)
    local n = mkRect(layer, color, x, y, w, h)
    if roundOK and r and r > 0 then pcall(function() n.o.Rounding = r end) end
    return n
end

-- 1px/2px border from four opaque strips (outline rectangles differ per executor)
local function mkOutline(layer, color, x, y, w, h, t)
    t = t or 1
    local box = {
        t = mkRect(layer, color, x, y, w, t),
        b = mkRect(layer, color, x, y + h - t, w, t),
        l = mkRect(layer, color, x, y, t, h),
        r = mkRect(layer, color, x + w - t, y, t, h),
        x = x, y = y, w = w, h = h, tk = t,
    }
    return box
end

local function outlineSet(box, x, y, w, h, color, t)
    t = t or box.tk or 1
    box.x, box.y, box.w, box.h, box.tk = x, y, w, h, t
    setRect(box.t, x, y, w, t, color)
    setRect(box.b, x, y + h - t, w, t, color)
    setRect(box.l, x, y, t, h, color)
    setRect(box.r, x + w - t, y, t, h, color)
end

local function outlineColor(box, color)
    box.t.o.Color = color
    box.b.o.Color = color
    box.l.o.Color = color
    box.r.o.Color = color
end

-- Straight Line node: Drawing lines carry From/To, so the node gets a custom
-- place() that applyAll calls with the panel origin.
local function mkLine(layer, color, x1, y1, x2, y2, thickness)
    local o = newDraw("Line")
    o.Color = color
    o.Thickness = thickness or 1
    o.Transparency = 1
    o.ZIndex = Z_BASE + layer
    o.From = V2(x1, y1)
    o.To = V2(x2, y2)
    o.Visible = false
    local n = mkNode(o, 0, 0, true)
    n.isLine = true
    n.lx1, n.ly1, n.lx2, n.ly2 = x1, y1, x2, y2
    n.place = function(ox, oy)
        local fx, fy = ox + n.lx1, oy + n.ly1
        local tx, ty = ox + n.lx2, oy + n.ly2
        if n._fx ~= fx or n._fy ~= fy then o.From = V2(fx, fy); n._fx, n._fy = fx, fy end
        if n._tx ~= tx or n._ty ~= ty then o.To = V2(tx, ty); n._tx, n._ty = tx, ty end
    end
    return n
end

local function setLine(n, x1, y1, x2, y2, color, thickness)
    n.lx1, n.ly1, n.lx2, n.ly2 = x1, y1, x2, y2
    if color then n.o.Color = color end
    if thickness then n.o.Thickness = thickness end
    if n.place and visible then n.place(px, py) end
end

local function mkCircle(layer, color, cx, cy, radius, filled, thickness)
    local o = newDraw("Circle")
    o.Color = color
    o.Position = V2(cx, cy)
    o.Radius = radius
    o.Filled = filled ~= false
    o.Thickness = thickness or 1
    o.Transparency = 1
    o.ZIndex = Z_BASE + layer
    o.Visible = false
    return mkNode(o, cx, cy, true)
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
            pw = size * (mono and 0.62 or 0.56)
        end
        ph = size * 1.2
    end
    pcall(function() probe:Remove() end)
    metricW[key] = pw
    metricH[key] = ph
    return pw, ph
end

-- A run is real letter-spaced text: one glyph per character plus an optional
-- twin offset by cfg.bold px (Drawing.Text has no weight, so 600/700 is a
-- double draw, the same way the CSS weight reads).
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
    if bold == 0 then bold = nil end   -- bold 0 is "no twin", not a zero-offset double draw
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

-- Plain single Text object (no tracking): values, names, wrapped lines.
local function mkPlain(cfg)
    -- cfg: x, cy, size, font, color, align, maxW, fitMin, layer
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
    if cfg.align == "right" then item.n.bx = cfg.x - w elseif cfg.align == "center" then item.n.bx = cfg.x - w * 0.5 else item.n.bx = cfg.x end
    item.n.by = cfg.cy - hh * 0.5
    item.n.on = s ~= ""
    return w
end

-- Word wrap for multi-line status text (2 lines max in these panels).
local function wrapText(text, maxW, size, font, maxLines)
    local lines, cur, curW = {}, "", 0
    local word = ""
    local spaceW = probeMetric(" ", size, font)
    local function pushLine()
        lines[#lines + 1] = cur
        cur, curW = "", 0
    end
    local function flushWord()
        if word == "" then return end
        local ww = 0
        local i, n = 1, #word
        while i <= n do
            local b = word:byte(i)
            local step = 1
            if b >= 0xF0 then step = 4 elseif b >= 0xE0 then step = 3 elseif b >= 0xC0 then step = 2 end
            if i + step - 1 > n then step = 1 end
            ww = ww + probeMetric(word:sub(i, i + step - 1), size, font)
            i = i + step
        end
        if curW > 0 and curW + spaceW + ww > maxW then pushLine() end
        if curW > 0 then cur = cur .. " "; curW = curW + spaceW end
        cur = cur .. word
        curW = curW + ww
        word = ""
    end
    local i, n = 1, #text
    while i <= n do
        local b = text:byte(i)
        local step = 1
        if b >= 0xF0 then step = 4 elseif b >= 0xE0 then step = 3 elseif b >= 0xC0 then step = 2 end
        if i + step - 1 > n then step = 1 end
        local ch = text:sub(i, i + step - 1)
        i = i + step
        if ch == "\n" then
            flushWord()
            pushLine()
        elseif ch == " " then
            flushWord()
        else
            word = word .. ch
        end
    end
    flushWord()
    if cur ~= "" or #lines == 0 then pushLine() end
    if maxLines and #lines > maxLines then
        local kept = {}
        for k = 1, maxLines do kept[k] = lines[k] end
        lines = kept
    end
    return lines
end

-- Dynamic nodes: build inside `local mark = #nodes + 1 ... markDynRange(mark)`,
-- tear down later with clearDyn() (removes the Drawing objects too).
local dynNodes = {}

local function markDynRange(fromIndex)
    for i = fromIndex, #nodes do
        local n = nodes[i]
        if not n._dyn then
            n._dyn = true
            dynNodes[#dynNodes + 1] = n
        end
    end
end

local function clearDyn()
    if #dynNodes == 0 then return end
    local doomed = {}
    for i = 1, #dynNodes do
        doomed[dynNodes[i]] = true
        pcall(function() dynNodes[i].o:Remove() end)
    end
    local keep = {}
    for i = 1, #nodes do
        local n = nodes[i]
        if not doomed[n] then keep[#keep + 1] = n end
    end
    nodes = keep
    dynNodes = {}
end

-- ============================================================================
-- Viewport, drag (whole panel) + native Fust GUI suppression
-- ============================================================================

local function viewportSize()
    local cam = Workspace.CurrentCamera
    local vp = cam and cam.ViewportSize
    if vp and vp.X > 0 and vp.Y > 0 then return vp.X, vp.Y end
    return 1920, 1080
end

local function defaultPosition(mode, offY)
    local vw, vh = viewportSize()
    offY = offY or 84
    if mode == "left" then
        px = 24
    elseif mode == "center" then
        px = floor(math.max(0, (vw - W) * 0.5))
    else
        px = math.max(0, vw - W - 24)
    end
    py = clamp(offY, 0, math.max(0, vh - H - 24))
end

local dragging = false
local dragStart, startPX, startPY

-- Drawing coordinates start at the true top-left of the screen; InputObject.Position
-- is GUI space with the top-bar inset already subtracted. Add the live inset so hit
-- tests and drag deltas sit exactly on what is drawn.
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

local function locateGui(name)
    local roots = {}
    local okH, hui = pcall(function() return gethui and gethui() end)
    if okH and hui then roots[#roots + 1] = hui end
    if CoreGui then roots[#roots + 1] = CoreGui end
    if LocalPlayer then
        local okP, pg = pcall(function() return LocalPlayer:FindFirstChild("PlayerGui") end)
        if okP and pg then roots[#roots + 1] = pg end
    end
    for i = 1, #roots do
        local ok, g = pcall(function() return roots[i]:FindFirstChild(name) end)
        if ok and g then return g end
    end
    return nil
end

local function restoreNative()
    if not hiddenNative then return end
    local h = hiddenNative
    hiddenNative = nil
    pcall(function() h.gui.Enabled = h.enabled end)
end

-- Keeps the Fust panel hidden even if Fust itself re-enables it; the original
-- Enabled value is remembered once so destroy() puts it back.
local function suppressNative(name)
    local g = locateGui(name)
    if not g then return false end
    if hiddenNative and hiddenNative.gui == g then
        local ok, en = pcall(function() return g.Enabled end)
        if ok and en then pcall(function() g.Enabled = false end) end
        return true
    end
    restoreNative()
    local ok, en = pcall(function() return g.Enabled end)
    hiddenNative = { gui = g, enabled = (not ok) or en ~= false }
    pcall(function() g.Enabled = false end)
    return true
end

local function trimStr(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- ============================================================================
-- Public API shell (each panel adds its own methods before publishing)
-- ============================================================================

local api = {}

local function shutdown()
    if destroyed then return end
    destroyed = true
    restoreNative()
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

function api:getFrame()
    return { x = px, y = py, w = W, h = H, visible = visible }
end
api.frame = api.getFrame

function api:destroy()
    shutdown()
end


-- language: Luau, file: vault_hatch_hud.luau, runtime: Roblox executor Drawing API, target: Vault Field Instruments - 03 HATCH (secret bunker status)
--[[
  Vault Field Instruments - 03 HATCH  (secret bunker status, 364x218)
  Near 1:1 Drawing port of vault-mockups/hatch.html: a bolted wall access plate
  with a hazard-striped lintel and a recessed roller shutter. CLOSED shows the
  slats down; OPEN rolls them up into the header over a green-lit portal (real
  0.5s eased animation, slats clipped as the shutter travels). Accent bar, LED
  and the big OPEN/CLOSED word are keyed to the door. The keycard row carries
  a lit card graphic: amber + CARRYING when held, dim + NONE when not.

  Wired read-only to Fust v27.2 (Fust itself is untouched):
    Workspace.Map.Monuments.SecretBunker:GetAttribute("BunkerDoor")
      "Closed" -> CLOSED (red)   anything else -> OPEN (green)
    LocalPlayer.PlayerGui:GetAttribute("FustBunkerMark")
      typeof == "Vector3" -> CARRYING, otherwise NONE
    CoreGui.VaultBunkerNotify -> hidden while the bridge runs, restored on destroy

  Execute after Fust. Manual API (getgenv().VaultHatchHUD):
    local hud = getgenv().VaultHatchHUD
    hud:setBridge(false)
    hud:setState({ door = "open" | "closed", keycard = "carrying" | "none", monument = "Secret Bunker" })
    hud:getState()
    hud:setVisible(false) / setPosition(x, y) / getFrame() / destroy()

  Drag: MouseButton1 or Touch anywhere in the 364x218 panel. One RenderStepped
  hook polls the two attributes every 0.15s and only runs the shutter animation
  while it is travelling.
]]

-- ============================================================================
-- 03 HATCH — panel geometry, roller shutter, render
-- ============================================================================

W, H = 364, 218
defaultPosition("left", 140)

local EM = "\226\128\148"
local FX, FY, FW, FH = 16, 46, 92, 116
local IX, IY, IW, IH = 18, 48, 88, 112
local KX, KY, KW, KH = 123, 124, 225, 46
local CX, CY, CW, CH = 132, 133, 44, 28
local U = {}

local state = { door = "open", keycard = "none", monument = "Secret Bunker" }
local bridge = { enabled = true, lastPoll = -1 }
local anim = { start = -1, from = 0, to = 0, dur = 0.5, bottom = 0 }

local function targetBottom()
    return state.door == "closed" and (IY + IH) or IY
end

do
    -- every portal ring owns its own layer so the radial stack can never be
    -- reordered by an executor that groups equal-Z primitives by type:
    -- rings 4..13, portal filament 14, shutter 15, bar 16, frame/LED 17, text 18
    local LY = { bg = 0, fill = 3, portal = 4, line = 14, shutter = 15, bar = 16, mark = 17, text = 18 }
    local frameCol = rgb(59, 68, 82)
    local portalBg = rgb(5, 7, 10)

    -- plate + corner bolts
    mkRect(LY.bg, P.panel, 0, 0, W, H)
    mkRect(LY.mark, mix(P.panel, rgb(255, 255, 255), 0.05), 1, 1, W - 2, 1)
    U.border = mkOutline(LY.fill, P.line, 0, 0, W, H, 1)
    local boltCol = rgb(43, 51, 62)
    mkCircle(LY.mark, boltCol, 8, 8, 2, true)
    mkCircle(LY.mark, boltCol, W - 8, 8, 2, true)
    mkCircle(LY.mark, boltCol, 8, H - 8, 2, true)
    mkCircle(LY.mark, boltCol, W - 8, H - 8, 2, true)

    -- header
    mkRect(LY.mark, P.text, 16, 17, 4, 4)
    mkRect(LY.mark, mix(P.panel, P.text, 0.55), 22, 17, 4, 4)
    mkRect(LY.mark, mix(P.panel, P.text, 0.25), 28, 17, 4, 4)
    U.brand = mkRun({ x = 36, cy = 19, size = 8.5, font = FONT_MONO, color = P.muted, tracking = 1.5, bold = 0.3, layer = LY.text })
    runSet(U.brand, "BUNKER ACCESS")
    U.monLbl = mkRun({ x = 300, cy = 19, size = 8, font = FONT_MONO, color = P.dim, tracking = 1.5, bold = 0.4, align = "right", layer = LY.text })
    runSet(U.monLbl, "MONUMENT")
    U.monVal = mkPlain({ x = 348, cy = 19, size = 9, font = FONT_MONO, color = P.muted, align = "right", layer = LY.text })
    plainSet(U.monVal, "Secret Bunker")

    -- hazard lintel
    mkRect(LY.fill, rgb(217, 169, 58), FX, 34, FW, 6)
    for k = 0, 7 do
        local sx = 18 + k * 11
        if sx < FX + FW - 2 then
            local ex = math.min(sx + 6, FX + FW)
            local ey = 39.5 - 5 * ((ex - sx) / 6)
            mkLine(LY.shutter, rgb(21, 24, 31), sx, 39.5, ex, ey, 3)
        end
    end

    -- recessed frame well
    mkRect(LY.fill, portalBg, FX, FY, FW, FH)

    -- portal (always present, revealed as the shutter rolls up): ten opaque
    -- discs stepping from near-black green to the lamp core, each on its own
    -- layer, then the hot vertical filament above every ring and under the shutter
    local pcx, pcy = FX + 46, FY + 72
    local RING_N = 10
    for i = 1, RING_N do
        local k = (i - 1) / (RING_N - 1)
        local rad = 43 - k * 38
        local t = 0.03 + (k ^ 1.6) * 0.30
        mkCircle(LY.portal + (i - 1), mix(portalBg, P.good, t), pcx, pcy, rad, true)
    end
    mkRect(LY.line, mix(portalBg, rgb(190, 255, 214), 0.62), pcx - 1.5, FY + 37, 3, 62)

    -- shutter slats (9 rows of 11px slat + 2px gap, clipped to the well)
    U.slats = {}
    local slatCol, gapCol = rgb(42, 49, 61), rgb(22, 26, 34)
    for i = 1, 9 do
        local y0 = IY + (i - 1) * 13
        local body = mkRect(LY.shutter, slatCol, IX, y0, IW, 11)
        local gap = mkRect(LY.shutter, gapCol, IX, y0 + 11, IW, 2)
        show(body, false)
        show(gap, false)
        U.slats[i] = { y = y0, body = body, gap = gap }
    end
    U.bar = mkRect(LY.bar, rgb(13, 16, 22), IX, IY, IW, 9)
    U.barHi = mkRect(LY.bar, rgb(28, 32, 41), IX, IY, IW, 1)
    show(U.bar, false)
    show(U.barHi, false)

    -- LED + frame border over the shutter
    U.ledGlow = mkCircle(LY.mark, mix(rgb(20, 24, 30), P.good, 0.35), FX + FW - 8, FY + 8, 5.5, true)
    U.led = mkCircle(LY.mark, P.good, FX + FW - 8, FY + 8, 3, true)
    mkOutline(LY.mark, frameCol, FX, FY, FW, FH, 2)

    -- sill
    mkRect(LY.fill, rgb(44, 52, 64), 12, FY + FH + 4, 100, 2)
    mkRect(LY.fill, rgb(24, 29, 37), 12, FY + FH + 6, 100, 3)

    -- info column: door word
    U.doorLbl = mkRun({ x = KX, cy = 41, size = 8.5, font = FONT_MONO, color = P.muted, tracking = 1.5, bold = 0.3, layer = LY.text })
    runSet(U.doorLbl, "BUNKER DOOR")
    U.word = mkRun({ x = KX, cy = 68, size = 34, font = FONT_UI, color = P.good, tracking = 0.4, bold = 0.9, layer = LY.text })
    runSet(U.word, "OPEN")
    U.barAcc = mkRect(LY.mark, P.good, KX, 94, KW, 2)

    -- keycard row
    U.keyFill = mkRect(LY.fill, mix(P.panel, rgb(255, 255, 255), 0.022), KX, KY, KW, KH)
    U.keyBox = mkOutline(LY.portal, P.line, KX, KY, KW, KH, 1)
    U.cardFill = mkRect(LY.fill, rgb(12, 15, 20), CX, CY, CW, CH)
    U.cardBox = mkOutline(LY.shutter, rgb(58, 67, 80), CX, CY, CW, CH, 2)
    U.chip = mkRect(LY.bar, rgb(74, 83, 97), CX + 6, CY + 9, 10, 8)
    U.magnet = mkRect(LY.bar, rgb(58, 67, 80), CX + 26, CY + 6, 13, 3)
    U.keyLbl = mkRun({ x = 186, cy = 141, size = 8, font = FONT_MONO, color = P.muted, tracking = 1.4, bold = 0.3, layer = LY.text })
    runSet(U.keyLbl, "KEYCARD")
    U.keyDot = mkCircle(LY.mark, P.dim, 189, 158, 2.5, true)
    U.keyVal = mkRun({ x = 196, cy = 158, size = 12, font = FONT_MONO, color = P.dim, tracking = 1.4, bold = 0.5, layer = LY.text })
    runSet(U.keyVal, "NONE")

    -- footer
    mkRect(LY.fill, P.line, 16, 184, 332, 1)
    U.ilLbl = mkRun({ x = 16, cy = 199, size = 8, font = FONT_MONO, color = P.dim, tracking = 1.5, bold = 0.3, layer = LY.text })
    runSet(U.ilLbl, "INTERLOCK")
    U.ilHint = mkRun({ x = 76, cy = 199, size = 9.5, font = FONT_MONO, color = P.muted, tracking = 0.25, bold = 0, maxW = 348 - 76, layer = LY.text })
    runSet(U.ilHint, "Door only opens with the keycard")
end

-- ============================================================================
-- shutter layout + animation
-- ============================================================================

local function layoutShutter(bottom)
    for i = 1, #U.slats do
        local s = U.slats[i]
        local bh = clamp(bottom - s.y, 0, 11)
        if bh > 0.01 then
            setRect(s.body, IX, s.y, IW, bh)
            show(s.body, true)
        else
            show(s.body, false)
        end
        local gh = clamp(bottom - (s.y + 11), 0, 2)
        if gh > 0.01 then
            setRect(s.gap, IX, s.y + 11, IW, gh)
            show(s.gap, true)
        else
            show(s.gap, false)
        end
    end
    local barTop = bottom - 9
    local by = math.max(IY, barTop)
    local bhh = bottom - by
    if bhh > 0.01 and bottom > IY + 0.5 then
        setRect(U.bar, IX, by, IW, bhh)
        show(U.bar, true)
        if barTop >= IY then
            setRect(U.barHi, IX, barTop, IW, 1)
            show(U.barHi, true)
        else
            show(U.barHi, false)
        end
    else
        show(U.bar, false)
        show(U.barHi, false)
    end
end

local function setDoor(door, instant)
    state.door = door
    local target = targetBottom()
    if instant then
        anim.bottom = target
        anim.start = -1
    elseif math.abs(anim.bottom - target) > 0.01 then
        anim.from = anim.bottom
        anim.to = target
        anim.start = os.clock()
    end
    layoutShutter(anim.bottom)
end

local function render()
    local open = state.door ~= "closed"
    local acc = open and P.good or P.bad
    runSet(U.word, open and "OPEN" or "CLOSED", acc)
    U.barAcc.o.Color = acc
    U.led.o.Color = acc
    U.ledGlow.o.Color = mix(rgb(20, 24, 30), acc, 0.35)

    local carry = state.keycard == "carrying"
    local cardFillCol = carry and rgb(26, 24, 17) or rgb(12, 15, 20)
    setRect(U.keyFill, KX, KY, KW, KH, carry and mix(P.panel, P.amber, 0.055) or mix(P.panel, rgb(255, 255, 255), 0.022))
    outlineColor(U.keyBox, carry and mix(P.panel, P.amber, 0.42) or P.line)
    setRect(U.cardFill, CX, CY, CW, CH, cardFillCol)
    outlineColor(U.cardBox, carry and P.amber or rgb(58, 67, 80))
    U.chip.o.Color = carry and P.amber or rgb(74, 83, 97)
    U.magnet.o.Color = carry and mix(cardFillCol, P.amber, 0.55) or rgb(58, 67, 80)
    runSet(U.keyVal, carry and "CARRYING" or "NONE", carry and P.amber or P.dim)
    U.keyDot.o.Color = carry and P.amber or P.dim

    local mw = plainSet(U.monVal, state.monument ~= "" and state.monument or EM)
    U.monLbl.cfg.x = 348 - mw - 6
    placeRun(U.monLbl)

    applyAll()
end

-- ============================================================================
-- Fust bridge: BunkerDoor attribute + FustBunkerMark on PlayerGui
-- ============================================================================

local function readDoor()
    local ok, mon = pcall(function()
        local map = Workspace:FindFirstChild("Map")
        local mons = map and map:FindFirstChild("Monuments")
        return mons and mons:FindFirstChild("SecretBunker")
    end)
    if not ok or not mon then return nil end
    local ok2, attr = pcall(function() return mon:GetAttribute("BunkerDoor") end)
    if not ok2 or attr == nil then return nil end
    return tostring(attr):lower() == "closed" and "closed" or "open"
end

local function readKeycard()
    local ok, mark = pcall(function()
        local pg = LocalPlayer and LocalPlayer.PlayerGui
        return pg and pg:GetAttribute("FustBunkerMark")
    end)
    if ok and typeof(mark) == "Vector3" then return "carrying" end
    return "none"
end

local lastPoll = -1

conns[#conns + 1] = RunService.RenderStepped:Connect(function()
    if destroyed or not visible then return end
    local now = os.clock()
    if anim.start >= 0 then
        local t = clamp((now - anim.start) / anim.dur, 0, 1)
        local e = 1 - (1 - t) ^ 3
        anim.bottom = anim.from + (anim.to - anim.from) * e
        if t >= 1 then
            anim.bottom = anim.to
            anim.start = -1
        end
        layoutShutter(anim.bottom)
        applyAll()
    end
    if now - lastPoll < 0.15 then return end
    lastPoll = now
    if not bridge.enabled then return end
    suppressNative("VaultBunkerNotify")
    local d = readDoor()
    if d and d ~= state.door then
        setDoor(d, false)
        render()
    end
    local k = readKeycard()
    if k ~= state.keycard then
        state.keycard = k
        render()
    end
end)

-- ============================================================================
-- public API
-- ============================================================================

local function normDoor(v)
    if v == true then return "open" end
    local s = tostring(v or ""):lower()
    if s == "open" or s == "opened" or s == "true" or s == "1" then return "open" end
    return "closed"
end

local function normKey(v)
    if v == true then return "carrying" end
    local s = tostring(v or ""):lower()
    if s:find("carry", 1, true) or s:find("have", 1, true) or s == "true" or s == "1" then return "carrying" end
    return "none"
end

function api:setState(t)
    if type(t) ~= "table" then return api end
    if t.monument == false then
        state.monument = ""
    elseif t.monument ~= nil then
        state.monument = tostring(t.monument)
    end
    if t.keycard ~= nil then state.keycard = normKey(t.keycard) end
    if t.door ~= nil then setDoor(normDoor(t.door), false) end
    render()
    return api
end

function api:getState()
    return { door = state.door, keycard = state.keycard, monument = state.monument }
end

function api:setBridge(on)
    bridge.enabled = on ~= false
    if bridge.enabled then
        bridge.lastPoll = -1
    else
        restoreNative()
    end
    return api
end

-- boot: adopt live state instantly (no opening animation on execute)
if bridge.enabled then
    local d = readDoor()
    if d then state.door = d end
    state.keycard = readKeycard()
end
setDoor(state.door, true)
render()
ENV[GLOBAL_NAME] = api
if bridge.enabled then suppressNative("VaultBunkerNotify") end
