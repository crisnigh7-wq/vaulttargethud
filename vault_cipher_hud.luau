local DrawingLib = Drawing or (getgenv and getgenv().Drawing)
if type(DrawingLib) ~= "table" or type(DrawingLib.new) ~= "function" then
    warn("[Vault CIPHER] this executor has no Drawing library")
    return
end

local ENV = (getgenv and getgenv()) or _G
local GLOBAL_NAME = "VaultCipherHUD"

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
            warn("[Vault CIPHER] this executor supports neither Drawing Rectangle nor Square")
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


-- language: Luau, file: vault_cipher_hud.luau, runtime: Roblox executor Drawing API, target: Vault Field Instruments - 04 CIPHER (relay station solver)
--[[
  Vault Field Instruments - 04 CIPHER  (relay station solver, 392 wide, height fits content)
  Near 1:1 Drawing port of vault-mockups/cipher.html: a relay patch-bay. Header
  with the vault mark and a state stamp (IDLE muted / SCANNING info with
  blinking dot / SOLVED solid green / AMBIGUOUS warn / UNPARSED bad), the
  status line, a wire carrying four 54px colour sockets joined by chevrons
  (filled = solid colour lamp with letter + colour name, unfilled = dashed
  ring with "?" that pulses info while scanning; CHEVRONS pulse with it), the
  CLUE BOARDS strip (C1-C4 cells with READ / SCAN / ERR / WAIT and n/4 PARSED),
  and the footer ORDER  Y > G > R > B + 24 ORDERS CHECKED / n ORDERS FIT /
  SCANNING / CLUE ERROR / STANDBY.

  Wired read-only to Fust v27.2 (Fust itself is untouched):
    Workspace.Map.Monuments.RelayStation (within 250 studs of local root)
      Puzzle children named ClueBoard -> SurfaceGui -> Title ("N / 4") + Text
    The four clue sentences are parsed and solved here exactly the way Fust's
    own solver does it (adjacency idioms, AFTER/BEFORE with RIGHT/DIRECTLY/
    IMMEDIATELY, FIRST/SECOND/THIRD/LAST, negations, all 24 orders checked):
      < 4 boards readable -> SCANNING (missing cells scan)
      any clue unrecognised -> UNPARSED
      1 order fits        -> SOLVED, order on the wire
      2+ orders fit       -> AMBIGUOUS, order + "n orders fit ..." line
      0 orders fit        -> UNPARSED, "No order fits ..." line, clues READ
    CoreGui.VaultRelaySolver -> hidden while the bridge runs, restored on destroy

  Execute after Fust. Manual API (getgenv().VaultCipherHUD):
    local hud = getgenv().VaultCipherHUD
    hud:setBridge(false)
    hud:setState({ state = "solved", order = { "Y", "G", "R", "B" } })   -- presets: idle|scanning|solved|ambiguous|unparsed
    hud:setState({ state = "ambiguous", order = { "G", "Y", "B", "R" }, ambiguousCount = 3 })
    hud:setState({ state = "unparsed", clues = { "parsed", "parsed", "parsed", "unparsed" }, message = "..." })
    hud:shuffle()
    hud:getState()
    hud:setVisible(false) / setPosition(x, y) / getFrame() / destroy()

  Drag: MouseButton1 or Touch anywhere in the panel. One RenderStepped hook
  animates the scan pulse at 30fps only while something is scanning, and polls
  the monument every 0.5s, rebuilding only when the solved state changed.
]]

-- ============================================================================
-- 04 CIPHER — constants, presets, helpers, static plate
-- ============================================================================

W, H = 392, 260
defaultPosition("center", 120)

local EM = "\226\128\148"       -- em dash
local LDQ = "\226\128\156"      -- left double quote
local RDQ = "\226\128\157"      -- right double quote
local LY = { bg = 0, fill = 1, line = 2, mark = 3, icon = 4, text = 5 }
local X0, X1, CW = 15, 377, 362

local COL = {
    R = { c = P.relayR, name = "RED" },
    B = { c = P.relayB, name = "BLUE" },
    G = { c = P.relayG, name = "GREEN" },
    Y = { c = P.relayY, name = "YELLOW" },
}
local CLUE_ST = { parsed = "READ", scanning = "SCAN", unparsed = "ERR", pending = "WAIT" }
local PRESETS = {
    idle = { word = "IDLE", color = P.muted, msg = "Walk near the monument to scan the clue boards.", clues = { "pending", "pending", "pending", "pending" } },
    scanning = { word = "SCANNING", color = P.info, msg = "Scanning clue boards " .. EM .. " 2 of 4 parsed.", clues = { "parsed", "parsed", "scanning", "scanning" }, scan = true },
    solved = { word = "SOLVED", color = P.good, msg = "Solved " .. EM .. " throw in this order:", clues = { "parsed", "parsed", "parsed", "parsed" }, solid = true },
    ambiguous = { word = "AMBIGUOUS", color = P.warn, msg = nil, clues = { "parsed", "parsed", "parsed", "parsed" } },
    unparsed = { word = "UNPARSED", color = P.bad, msg = "Unrecognized clue " .. EM .. " tell me the exact wording:", clues = { "parsed", "parsed", "parsed", "unparsed" } },
}

local state = { state = "idle", order = {}, clues = nil, message = nil, ambiguousCount = 3 }
local bridge = { enabled = true }
local U = {}
local builtSig = nil

local plate = mkRect(LY.bg, P.panel, 0, 0, W, H)
local topHi = mkRect(LY.mark, mix(P.panel, rgb(255, 255, 255), 0.05), 1, 1, W - 2, 1)
local borderBox = mkOutline(LY.line, P.line, 0, 0, W, H, 1)

local function splitChars(text)
    local out = {}
    local i, len = 1, #text
    while i <= len do
        local b = text:byte(i)
        local step = 1
        if b >= 0xF0 then step = 4 elseif b >= 0xE0 then step = 3 elseif b >= 0xC0 then step = 2 end
        if i + step - 1 > len then step = 1 end
        out[#out + 1] = text:sub(i, i + step - 1)
        i += step
    end
    return out
end

local function measureText(text, size, font, tracking)
    local w, n = 0, 0
    for _, ch in ipairs(splitChars(tostring(text or ""))) do
        w += probeMetric(ch, size, font)
        n += 1
    end
    if n > 1 then w += (tracking or 0) * (n - 1) end
    return w
end

local function fitEllipsis(text, maxW, size, font, tracking)
    text = tostring(text or "")
    if measureText(text, size, font, tracking) <= maxW then return text end
    local chars = splitChars(text)
    while #chars > 0 do
        table.remove(chars)
        local cand = table.concat(chars) .. "..."
        if measureText(cand, size, font, tracking) <= maxW then return cand end
    end
    return "..."
end

local function wrapMessage(text, maxW, size, font, maxLines)
    local lines = wrapText(tostring(text or ""), maxW, size, font, nil)
    if #lines == 0 then lines = { "" } end
    if maxLines and #lines > maxLines then
        local kept = {}
        for i = 1, maxLines do kept[i] = lines[i] end
        kept[maxLines] = fitEllipsis(kept[maxLines] .. " ...", maxW, size, font, 0.06)
        lines = kept
    end
    return lines
end

local function stateSig()
    local order = type(state.order) == "table" and table.concat(state.order, ",") or ""
    local clues = type(state.clues) == "table" and table.concat(state.clues, ",") or "-"
    return table.concat({ tostring(state.state), order, clues, tostring(state.message), tostring(state.ambiguousCount) }, "\30")
end

-- ============================================================================
-- 04 CIPHER — layout + build
-- ============================================================================

local BASE_DASH, BASE_Q = rgb(59, 68, 82), rgb(89, 98, 115)
local BASE_ARROW = rgb(63, 73, 87)

local function build()
    local sig = stateSig()
    if sig == builtSig then return end
    builtSig = sig
    clearDyn()
    U = {}
    local m = #nodes + 1

    local st = PRESETS[state.state] and state.state or "idle"
    local def = PRESETS[st]

    -- clues: state override or the preset's defaults, validated + padded to 4
    local srcClues = type(state.clues) == "table" and state.clues or def.clues
    local clues, parsedN = {}, 0
    for i = 1, 4 do
        local c = srcClues[i]
        if c ~= "parsed" and c ~= "scanning" and c ~= "unparsed" then c = "pending" end
        clues[i] = c
        if c == "parsed" then parsedN += 1 end
    end

    -- order: only shown (and only valid) for solved / ambiguous, four letters
    local order = {}
    if (st == "solved" or st == "ambiguous") and type(state.order) == "table" and #state.order == 4 then
        local okAll = true
        for i = 1, 4 do
            local L = tostring(state.order[i]):upper()
            if COL[L] then order[i] = L else okAll = false end
        end
        if not okAll then order = {} end
    end

    local amb = tonumber(state.ambiguousCount) or 3
    if amb == 0 then amb = 3 end
    local msg = state.message ~= nil and tostring(state.message) or def.msg
    if msg == nil then msg = tostring(amb) .. " orders fit (clues ambiguous), showing one" end

    -- head: brand left, state stamp right
    local y = 13
    local wordW = measureText(def.word, 8.5, FONT_MONO, 1.36)
    local sw = ceil(wordW + 27)
    local sx = X1 - sw
    local solid = def.solid == true
    local sc = def.color
    mkRect(LY.fill, solid and sc or mix(P.panel, rgb(255, 255, 255), 0.02), sx, y, sw, 20)
    mkOutline(LY.line, sc, sx, y, sw, 20, 1)
    local textCol = solid and rgb(10, 12, 16) or sc
    local stampDot = mkCircle(LY.mark, textCol, sx + 10.5, y + 10, 2.5, true)
    local stampRun = mkRun({ x = sx + 19, cy = y + 10, size = 8.5, font = FONT_MONO, color = textCol, tracking = 1.36, bold = 0.7, layer = LY.text })
    runSet(stampRun, def.word)
    U.stamp = { dot = stampDot, color = sc, scan = def.scan == true }

    mkRect(LY.mark, P.text, X0, y + 8, 4, 4)
    mkRect(LY.mark, mix(P.panel, P.text, 0.55), X0 + 6, y + 8, 4, 4)
    mkRect(LY.mark, mix(P.panel, P.text, 0.25), X0 + 12, y + 8, 4, 4)
    local brand = mkRun({ x = X0 + 20, cy = y + 10, size = 8.5, font = FONT_MONO, color = P.muted, tracking = 1.5, bold = 0.3, layer = LY.text })
    runSet(brand, "RELAY STATION")
    y += 20

    -- status message
    local msgTop = y + 9
    local msgLines = wrapMessage(msg, CW, 12.5, FONT_UI, 3)
    local msgH = math.max(34, #msgLines * 17.5)
    for i = 1, #msgLines do
        local mr = mkRun({ x = X0, cy = msgTop + 8.75 + (i - 1) * 17.5, size = 12.5, font = FONT_UI, color = rgb(174, 184, 198), tracking = 0.06, bold = 0.3, maxW = CW, layer = LY.text })
        runSet(mr, msgLines[i])
    end

    -- wire + sockets
    local wireTop = msgTop + msgH + 4
    local innerX, innerW = X0 + 2, CW - 4
    local sockW, arrowW = 54, 10
    local gap = (innerW - 4 * sockW - 3 * arrowW) / 6
    local step = sockW + arrowW + 2 * gap
    local ringCy = wireTop + 45

    local wl0, wl1 = X0 + 24, X1 - 24
    mkRect(LY.line, mix(P.panel, rgb(255, 255, 255), 0.05), wl0, ringCy, 5, 1)
    mkRect(LY.line, mix(P.panel, rgb(255, 255, 255), 0.11), wl0 + 5, ringCy, 8, 1)
    mkRect(LY.line, mix(P.panel, rgb(255, 255, 255), 0.18), wl0 + 13, ringCy, wl1 - wl0 - 26, 1)
    mkRect(LY.line, mix(P.panel, rgb(255, 255, 255), 0.11), wl1 - 13, ringCy, 8, 1)
    mkRect(LY.line, mix(P.panel, rgb(255, 255, 255), 0.05), wl1 - 5, ringCy, 5, 1)

    local scanRings = {}
    for i = 1, 4 do
        local cx = innerX + (i - 1) * step + sockW * 0.5
        local L = order[i]
        local cdef = L and COL[L] or nil
        local filled = cdef ~= nil
        mkCircle(LY.fill, rgb(10, 13, 17), cx, ringCy, 27, true)
        local idxColor = filled and rgb(201, 209, 220) or P.dim
        local idxRun = mkRun({ x = cx, cy = wireTop + 8, size = 8, font = FONT_MONO, color = idxColor, tracking = 0.96, bold = 0.5, align = "center", layer = LY.text })
        runSet(idxRun, string.format("%02d", i))
        if filled then
            mkCircle(LY.line, mix(P.panel, rgb(255, 255, 255), 0.05), cx, ringCy, 31, true)
            mkCircle(LY.mark, cdef.c, cx, ringCy, 27, true)
            local letRun = mkRun({ x = cx, cy = ringCy, size = 22, font = FONT_UI, color = rgb(10, 12, 16), tracking = 0.3, bold = 0.8, align = "center", layer = LY.text })
            runSet(letRun, L)
        else
            local dashes = {}
            local count = 13
            for k = 0, count - 1 do
                local a0 = (k / count) * math.pi * 2
                local a1 = a0 + (math.pi * 2 / count) * 0.58
                local r = 26
                dashes[#dashes + 1] = mkLine(LY.mark, BASE_DASH,
                    cx + math.cos(a0) * r, ringCy + math.sin(a0) * r,
                    cx + math.cos(a1) * r, ringCy + math.sin(a1) * r, 2)
            end
            local qRun = mkRun({ x = cx, cy = ringCy, size = 22, font = FONT_UI, color = BASE_Q, tracking = 0.3, bold = 0.7, align = "center", layer = LY.text })
            runSet(qRun, "?")
            scanRings[#scanRings + 1] = { dashes = dashes, q = qRun, delay = (i - 1) * 0.15 }
        end
        local colColor = filled and rgb(185, 194, 207) or P.dim
        local colRun = mkRun({ x = cx, cy = wireTop + 82, size = 7.5, font = FONT_MONO, color = colColor, tracking = 1.05, bold = 0.4, align = "center", layer = LY.text })
        runSet(colRun, cdef and cdef.name or EM)
    end

    -- chevron arrows between the sockets
    local arrowNodes = {}
    local aPts = { { 2.857, 2.143 }, { 7.143, 6.0 }, { 2.857, 9.857 } }
    for i = 1, 3 do
        local ax = innerX + (i - 1) * step + sockW + gap
        local top = wireTop + 39
        for k = 1, 2 do
            local p1, p2 = aPts[k], aPts[k + 1]
            arrowNodes[#arrowNodes + 1] = mkLine(LY.mark, BASE_ARROW, ax + p1[1], top + p1[2], ax + p2[1], top + p2[2], 2)
        end
    end

    -- clue boards
    local cluesTop = wireTop + 87.5 + 12
    mkRect(LY.line, P.line, X0, cluesTop, CW, 1)
    local hcy = cluesTop + 15.25
    local chL = mkRun({ x = X0, cy = hcy, size = 8.5, font = FONT_MONO, color = P.muted, tracking = 1.5, bold = 0.3, layer = LY.text })
    runSet(chL, "CLUE BOARDS")
    local chR = mkRun({ x = X1, cy = hcy, size = 8.5, font = FONT_MONO, color = P.muted, tracking = 1.5, bold = 0.3, align = "right", layer = LY.text })
    runSet(chR, parsedN .. "/4 PARSED")

    local cellW = (CW - 15) / 4
    local cellTop = cluesTop + 26.5
    local scanCells = {}
    for i = 1, 4 do
        local c = clues[i]
        local x = X0 + (i - 1) * (cellW + 5)
        local bg = rgb(10, 13, 17)
        local border = P.line
        local stCol = rgb(76, 85, 99)
        if c == "parsed" then
            border = mix(P.panel, rgb(255, 255, 255), 0.14)
            stCol = rgb(223, 230, 238)
        elseif c == "scanning" then
            stCol = P.info
        elseif c == "unparsed" then
            border = mix(P.panel, P.bad, 0.45)
            bg = mix(rgb(10, 13, 17), P.bad, 0.06)
            stCol = P.bad
        end
        mkRect(LY.fill, bg, x, cellTop, cellW, 24)
        mkOutline(LY.line, border, x, cellTop, cellW, 24, 1)
        local cl = mkRun({ x = x + 8, cy = cellTop + 12, size = 8, font = FONT_MONO, color = P.dim, tracking = 0.64, bold = 0.5, layer = LY.text })
        runSet(cl, "C" .. i)
        local label = CLUE_ST[c] or "WAIT"
        local tw = measureText(label, 8, FONT_MONO, 0.64)
        local tr = mkRun({ x = x + cellW - 8, cy = cellTop + 12, size = 8, font = FONT_MONO, color = stCol, tracking = 0.64, bold = 0.7, align = "right", layer = LY.text })
        runSet(tr, label)
        local sdot = mkCircle(LY.mark, stCol, x + cellW - 8 - tw - 6, cellTop + 12, 2, true)
        if c == "scanning" then
            scanCells[#scanCells + 1] = { dot = sdot, run = tr, label = label }
        end
    end
    local cluesBottom = cellTop + 24

    -- footer
    local footTop = cluesBottom + 10
    local fcy = footTop + 4.5
    local orderTxt = #order == 4 and ("ORDER  " .. table.concat(order, " > ")) or ("ORDER  " .. EM)
    local fo = mkRun({ x = X0, cy = fcy, size = 8, font = FONT_MONO, color = rgb(174, 184, 198), tracking = 1.12, bold = 0.5, layer = LY.text })
    runSet(fo, orderTxt)
    local perm
    if st == "solved" then perm = "24 ORDERS CHECKED"
    elseif st == "ambiguous" then perm = tostring(amb) .. " ORDERS FIT"
    elseif st == "scanning" then perm = "SCANNING"
    elseif st == "unparsed" then perm = "CLUE ERROR"
    else perm = "STANDBY" end
    local fp = mkRun({ x = X1, cy = fcy, size = 8, font = FONT_MONO, color = P.dim, tracking = 1.12, bold = 0.5, align = "right", layer = LY.text })
    runSet(fp, perm)

    H = footTop + 20
    setRect(plate, 0, 0, W, H)
    setRect(topHi, 1, 1, W - 2, 1)
    outlineSet(borderBox, 0, 0, W, H, P.line, 1)
    U.scanRings = scanRings
    U.arrows = arrowNodes
    U.scanCells = scanCells
    U.scanning = def.scan == true or #scanRings > 0 or #scanCells > 0
    markDynRange(m)

    local vw, vh = viewportSize()
    px = clamp(px, 0, math.max(0, vw - W))
    py = clamp(py, 0, math.max(0, vh - H))
    applyAll()
end

-- ============================================================================
-- 04 CIPHER — scan pulse animation
-- ============================================================================

local function wave(now, period, delay)
    local p = ((now - delay) % period) / period
    return 0.5 - 0.5 * math.cos(p * math.pi * 2)
end

local function scanTick(now)
    if U.scanning ~= true then return end
    if U.stamp and U.stamp.scan then
        U.stamp.dot.o.Color = mix(U.stamp.color, P.panel, 0.75 * wave(now, 1.0, 0))
    end
    local rings = U.scanRings
    for i = 1, #rings do
        local ring = rings[i]
        local w = wave(now, 1.2, ring.delay)
        local dc = mix(BASE_DASH, P.info, w)
        for k = 1, #ring.dashes do ring.dashes[k].o.Color = dc end
        if ring.lastW ~= w then
            ring.lastW = w
            runSet(ring.q, "?", mix(BASE_Q, P.info, w))
        end
    end
    local arrows = U.arrows
    local ac = mix(BASE_ARROW, P.info, wave(now, 1.2, 0))
    for i = 1, #arrows do arrows[i].o.Color = ac end
    local cells = U.scanCells
    local cc = mix(P.info, P.panel, 0.75 * wave(now, 1.0, 0))
    for i = 1, #cells do
        local c = cells[i]
        c.dot.o.Color = cc
        if c.lastW ~= cc then
            c.lastW = cc
            runSet(c.run, c.label, cc)
        end
    end
end

-- ============================================================================
-- 04 CIPHER — Fust bridge: read the 4 ClueBoards, parse, brute-force 24 orders
-- ============================================================================

local COLORS = { "RED", "BLUE", "GREEN", "YELLOW" }

local function find_color(text)
    for i = 1, #COLORS do
        if text:find(COLORS[i], 1, true) then return COLORS[i] end
    end
    return nil
end

local function find_pair(upper)
    local a, b = upper:match("(%u+)%s+AND%s+(%u+)")
    return a and find_color(a), b and find_color(b)
end

local function color_nearest(upper, pos, direction)
    local best, bestDist = nil, math.huge
    for i = 1, #COLORS do
        local c = COLORS[i]
        local searchStart = 1
        while true do
            local s, e = upper:find(c, searchStart, true)
            if not s then break end
            if direction < 0 and e <= pos then
                local dist = pos - e
                if dist < bestDist then best, bestDist = c, dist end
            elseif direction > 0 and s >= pos then
                local dist = s - pos
                if dist < bestDist then best, bestDist = c, dist end
            end
            searchStart = s + 1
        end
    end
    return best
end

local function parse_clue(text)
    local upper = text:upper()
    local isNeg = upper:find("NOT", 1, true) ~= nil or upper:find("N'T", 1, true) ~= nil
        or upper:find("NEVER", 1, true) ~= nil

    local idioms = { "BACK TO BACK", "AFTER THE OTHER", "ONE AFTER ANOTHER", "NEXT TO EACH OTHER", "SIDE BY SIDE" }
    for i = 1, #idioms do
        if upper:find(idioms[i], 1, true) then
            local a, b = find_pair(upper)
            if a and b then
                return { kind = isNeg and "notadjacent" or "adjacent", a = a, b = b }
            end
        end
    end

    local immediate = upper:find("RIGHT", 1, true) ~= nil or upper:find("DIRECTLY", 1, true) ~= nil
        or upper:find("IMMEDIATELY", 1, true) ~= nil

    local afterPos = upper:find("AFTER", 1, true)
    if afterPos and not isNeg then
        local x, y = color_nearest(upper, afterPos, -1), color_nearest(upper, afterPos, 1)
        if x and y then
            if immediate then
                return { kind = "orderadjacent", first = y, second = x }
            end
            return { kind = "precedence", before = y, after = x }
        end
    end

    local beforePos = upper:find("BEFORE", 1, true)
    if beforePos and not isNeg then
        local x, y = color_nearest(upper, beforePos, -1), color_nearest(upper, beforePos, 1)
        if x and y then
            if immediate then
                return { kind = "orderadjacent", first = x, second = y }
            end
            return { kind = "precedence", before = x, after = y }
        end
    end

    if upper:find("FIRST", 1, true) or upper:find("SECOND", 1, true)
        or upper:find("THIRD", 1, true) or upper:find("LAST", 1, true) then
        local c = find_color(upper)
        local pos
        if upper:find("FIRST", 1, true) then pos = 1
        elseif upper:find("SECOND", 1, true) then pos = 2
        elseif upper:find("THIRD", 1, true) then pos = 3
        elseif upper:find("LAST", 1, true) then pos = 4 end
        if c and pos then
            return { kind = isNeg and "notposition" or "position", color = c, pos = pos }
        end
    end
    return nil
end

local ALL_ORDERS = {}
do
    local function permute(list, k)
        if k == 4 then
            ALL_ORDERS[#ALL_ORDERS + 1] = { list[1], list[2], list[3], list[4] }
            return
        end
        for i = k, 4 do
            list[k], list[i] = list[i], list[k]
            permute(list, k + 1)
            list[k], list[i] = list[i], list[k]
        end
    end
    permute({ "RED", "BLUE", "GREEN", "YELLOW" }, 1)
end

local function order_satisfies(order, con)
    if con.kind == "position" then
        return order[con.pos] == con.color
    elseif con.kind == "notposition" then
        return order[con.pos] ~= con.color
    elseif con.kind == "adjacent" then
        for i = 1, 3 do
            if (order[i] == con.a and order[i + 1] == con.b) or (order[i] == con.b and order[i + 1] == con.a) then
                return true
            end
        end
        return false
    elseif con.kind == "notadjacent" then
        for i = 1, 3 do
            if (order[i] == con.a and order[i + 1] == con.b) or (order[i] == con.b and order[i + 1] == con.a) then
                return false
            end
        end
        return true
    elseif con.kind == "orderadjacent" then
        for i = 1, 3 do
            if order[i] == con.first and order[i + 1] == con.second then return true end
        end
        return false
    elseif con.kind == "precedence" then
        local beforeIdx, afterIdx
        for i = 1, 4 do
            if order[i] == con.before then beforeIdx = i end
            if order[i] == con.after then afterIdx = i end
        end
        return beforeIdx ~= nil and afterIdx ~= nil and beforeIdx < afterIdx
    end
    return true
end

-- ============================================================================
-- 04 CIPHER — live relay read, loop, API, boot
-- ============================================================================

local function relay_node()
    local ok, relay = pcall(function()
        local map = Workspace:FindFirstChild("Map")
        local mons = map and map:FindFirstChild("Monuments")
        return mons and mons:FindFirstChild("RelayStation")
    end)
    if ok then return relay end
    return nil
end

local function read_boards(relay)
    local ok, clues, found = pcall(function()
        local puzzle = relay:FindFirstChild("Puzzle")
        if not puzzle then return nil, 0 end
        local out, n = {}, 0
        for _, child in ipairs(puzzle:GetChildren()) do
            if child.Name == "ClueBoard" then
                local sg = child:FindFirstChildOfClass("SurfaceGui")
                local title = sg and sg:FindFirstChild("Title", true)
                local body = sg and sg:FindFirstChild("Text", true)
                if title and body then
                    local idx = tonumber(tostring(title.Text):match("(%d+)%s*/%s*%d+"))
                    if idx and idx >= 1 and idx <= 4 and not out[idx] then
                        out[idx] = tostring(body.Text)
                        n += 1
                    end
                end
            end
        end
        return out, n
    end)
    if ok and type(clues) == "table" then return clues, found end
    return {}, 0
end

local function letters_of(order)
    local out = {}
    for i = 1, 4 do out[i] = order[i]:sub(1, 1) end
    return out
end

-- Returns a VaultPanel-style patch for whatever the monument says right now
local function read_state()
    local relay = relay_node()
    local me = LocalPlayer
    local char = me and me.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if not relay or not root then return { state = "idle" } end
    local ok, pivot = pcall(function() return relay:GetPivot().Position end)
    if not ok or typeof(pivot) ~= "Vector3" or (pivot - root.Position).Magnitude >= 250 then
        return { state = "idle" }
    end

    local clues, found = read_boards(relay)
    if found < 4 then
        local clueStates, parsedN = {}, 0
        for i = 1, 4 do
            if clues[i] ~= nil then
                if parse_clue(clues[i]) then
                    clueStates[i] = "parsed"
                    parsedN += 1
                else
                    clueStates[i] = "unparsed"
                end
            else
                clueStates[i] = "scanning"
            end
        end
        return {
            state = "scanning",
            clues = clueStates,
            message = "Scanning clue boards " .. EM .. " " .. parsedN .. " of 4 parsed.",
        }
    end

    local cons, unparsed, clueStates = {}, {}, {}
    for i = 1, 4 do
        local con = parse_clue(clues[i])
        if con then
            cons[#cons + 1] = con
            clueStates[i] = "parsed"
        else
            unparsed[#unparsed + 1] = clues[i]
            clueStates[i] = "unparsed"
        end
    end
    if #unparsed > 0 then
        return {
            state = "unparsed",
            clues = clueStates,
            message = "Unrecognized clue " .. EM .. " tell me the exact wording: " .. LDQ .. unparsed[1] .. RDQ,
        }
    end

    local solutions = {}
    for i = 1, #ALL_ORDERS do
        local order = ALL_ORDERS[i]
        local okAll = true
        for k = 1, #cons do
            if not order_satisfies(order, cons[k]) then okAll = false; break end
        end
        if okAll then solutions[#solutions + 1] = order end
    end

    if #solutions == 1 then
        return { state = "solved", clues = clueStates, order = letters_of(solutions[1]) }
    elseif #solutions == 0 then
        return {
            state = "unparsed",
            clues = { "parsed", "parsed", "parsed", "parsed" },
            message = "No order fits all 4 clues " .. EM .. " raw text: " .. table.concat(clues, " / "),
        }
    else
        return { state = "ambiguous", clues = clueStates, order = letters_of(solutions[1]), ambiguousCount = #solutions }
    end
end

local function patchSig(p)
    return table.concat({
        tostring(p.state),
        type(p.order) == "table" and table.concat(p.order, ",") or "",
        type(p.clues) == "table" and table.concat(p.clues, ",") or "",
        tostring(p.message),
        tostring(p.ambiguousCount),
    }, "\30")
end

local function applyBridgePatch(p)
    state.state = PRESETS[p.state] and p.state or "idle"
    state.clues = type(p.clues) == "table" and p.clues or nil
    state.message = p.message ~= nil and tostring(p.message) or nil
    if type(p.order) == "table" then
        local ord = {}
        for i = 1, math.min(4, #p.order) do ord[i] = tostring(p.order[i]):upper() end
        state.order = ord
    end
    if tonumber(p.ambiguousCount) then state.ambiguousCount = tonumber(p.ambiguousCount) end
end

local lastPoll = -1
local bridgeSig = nil

conns[#conns + 1] = RunService.RenderStepped:Connect(function()
    if destroyed or not visible then return end
    local now = os.clock()
    if U.scanning == true then scanTick(now) end
    if now - lastPoll < 0.5 then return end
    lastPoll = now
    if not bridge.enabled then return end
    suppressNative("VaultRelaySolver")
    local patch = read_state()
    local sig = patchSig(patch)
    if sig ~= bridgeSig then
        bridgeSig = sig
        applyBridgePatch(patch)
        build()
    end
end)

-- ============================================================================
-- public API
-- ============================================================================

function api:setState(patch)
    if type(patch) ~= "table" then return api:getState() end
    local touched = false
    if patch.state ~= nil then
        if PRESETS[patch.state] then state.state = patch.state end
        if patch.clues == nil or patch.clues == false then state.clues = nil end
        if patch.message == nil or patch.message == false then state.message = nil end
        touched = true
    end
    if patch.order ~= nil then
        local ord = {}
        if type(patch.order) == "table" then
            for i = 1, math.min(4, #patch.order) do ord[i] = tostring(patch.order[i]):upper() end
        end
        state.order = ord
        touched = true
    end
    if type(patch.clues) == "table" then
        local cl = {}
        for i = 1, math.min(4, #patch.clues) do
            local c = patch.clues[i]
            if c ~= "parsed" and c ~= "scanning" and c ~= "unparsed" and c ~= "pending" then c = "pending" end
            cl[i] = c
        end
        state.clues = cl
        touched = true
    end
    if patch.message ~= nil then
        if patch.message == false then
            state.message = nil
        else
            state.message = tostring(patch.message)
        end
        touched = true
    end
    if tonumber(patch.ambiguousCount) then
        state.ambiguousCount = tonumber(patch.ambiguousCount)
        touched = true
    end
    if touched then build() end
    return api:getState()
end

function api:getState()
    local order = {}
    if type(state.order) == "table" then
        for i = 1, #state.order do order[i] = state.order[i] end
    end
    local clues = nil
    if type(state.clues) == "table" then
        clues = {}
        for i = 1, #state.clues do clues[i] = state.clues[i] end
    end
    return { state = state.state, order = order, clues = clues, message = state.message, ambiguousCount = state.ambiguousCount }
end

function api:shuffle()
    if #state.order ~= 4 then return api end
    local base = table.concat(state.order)
    local a = { state.order[1], state.order[2], state.order[3], state.order[4] }
    local guard = 0
    repeat
        for i = 4, 2, -1 do
            local j = math.random(i)
            a[i], a[j] = a[j], a[i]
        end
        guard += 1
    until table.concat(a) ~= base or guard > 40
    state.order = a
    build()
    return api
end

function api:setBridge(on)
    bridge.enabled = on ~= false
    if bridge.enabled then
        bridgeSig = nil
        lastPoll = -1
    else
        restoreNative()
    end
    return api
end

-- boot
build()
ENV[GLOBAL_NAME] = api
if bridge.enabled then
    suppressNative("VaultRelaySolver")
    local patch = read_state()
    bridgeSig = patchSig(patch)
    applyBridgePatch(patch)
    build()
end
