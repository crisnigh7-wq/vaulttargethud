local DrawingLib = Drawing or (getgenv and getgenv().Drawing)
if type(DrawingLib) ~= "table" or type(DrawingLib.new) ~= "function" then
    warn("[Vault TALLY] this executor has no Drawing library")
    return
end

local ENV = (getgenv and getgenv()) or _G
local GLOBAL_NAME = "VaultTallyHUD"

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
            warn("[Vault TALLY] this executor supports neither Drawing Rectangle nor Square")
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


-- language: Luau, file: vault_tally_hud.luau, runtime: Roblox executor Drawing API, target: Vault Field Instruments - 01 TALLY (session logger)
--[[
  Vault Field Instruments - 01 TALLY  (session logger, 440x246)
  Near 1:1 Drawing port of vault-mockups/tally.html: printed session tape with
  pin-feed perforated edges, a mirrored 30-slot event trace (kills rise green,
  headshots rise taller amber with a cap, deaths drop red below the baseline),
  an inline readout strip (KILLS / DEATHS / HEADSHOTS / K/D + top colour ticks),
  live timer with REC/HOLD dot and the optional killfeed line.

  Wired read-only to Fust v27.2 (Fust itself is untouched):
    ReplicatedStorage.Fust.Remotes.KillFeed.OnClientEvent -> data.kills[]
      killerId/killer == LocalPlayer, skip entry.npc -> kills (+ headshots when entry.head)
      victimId/victim == LocalPlayer, skip entry.npc -> deaths
      feed line: "YOU > HEADSHOT > victim" / "YOU > KILL > victim" / "killer > KILL > YOU"
    getgenv().vaultFust.killCounter.getStats() -> seeds KILLS/DEATHS/HEADSHOTS if
      the script is executed mid-session and covers the remote if it is not ready
    CoreGui.VaultSessionTracker -> hidden while the bridge runs, restored on destroy

  Execute after Fust. Manual API (getgenv().VaultTallyHUD):
    local hud = getgenv().VaultTallyHUD
    hud:setBridge(false)                         -- stop reading Fust, show native panel again
    hud:setState({ timer=430, running=true, kills=5, deaths=2, headshots=2,
                   events={"kill","death","kill","head","death","kill","head"},
                   feed="YOU ▸ HEADSHOT ▸ player_112" })
    hud:push("kill" | "head" | "death", label)   -- manual event
    hud:reset()                                  -- zero the session
    hud:getState()
    hud:setVisible(false) / setPosition(x, y) / getFrame() / destroy()

  Drag: MouseButton1 or Touch anywhere in the 440x246 panel. One RenderStepped
  hook accumulates the timer, polls the remote/killCounter every 0.5s and only
  re-renders when something changed.
]]

-- ============================================================================
-- 01 TALLY — panel geometry, static objects, render
-- ============================================================================

W, H = 440, 246
defaultPosition("right", 96)

local TRI = "\226\150\184"       -- U+25B8 small right-pointing triangle (CSS ▸)
local EM = "\226\128\148"        -- U+2014 em dash (CSS —)
local SLOTS = 30

local state = {
    timer = 0, running = true,
    kills = 0, deaths = 0, headshots = 0,
    events = {}, feed = nil,
}
local bridge = { enabled = true, lastPoll = -1 }
local U = {}

do
    local LY = { bg = 0, edge = 1, dot = 2, frame = 3, fill = 4, line = 5, mark = 6, text = 7 }

    -- panel plate
    mkRect(LY.bg, P.panel, 0, 0, W, H)
    mkRect(LY.mark, mix(P.panel, rgb(255, 255, 255), 0.05), 1, 1, W - 2, 1)
    U.border = mkOutline(LY.frame, P.line, 0, 0, W, H, 1)

    -- pin-feed perforated tape edges
    local edgeCol, holeCol = rgb(10, 13, 17), rgb(4, 5, 10)
    mkRect(LY.edge, edgeCol, 1, 1, 10, H - 2)
    mkRect(LY.edge, edgeCol, W - 11, 1, 10, H - 2)
    mkRect(LY.line, P.line, 11, 1, 1, H - 2)
    mkRect(LY.line, P.line, W - 12, 1, 1, H - 2)
    local yy = 9
    while yy < H - 4 do
        mkCircle(LY.dot, holeCol, 6, yy, 2.1, true)
        mkCircle(LY.dot, holeCol, W - 6, yy, 2.1, true)
        yy += 13
    end

    -- header
    mkRect(LY.mark, P.text, 26, 19, 4, 4)
    mkRect(LY.mark, mix(P.panel, P.text, 0.55), 32, 19, 4, 4)
    mkRect(LY.mark, mix(P.panel, P.text, 0.25), 38, 19, 4, 4)
    U.lblSession = mkRun({ x = 46, cy = 21.5, size = 8.5, font = FONT_MONO, color = P.muted, tracking = 1.5, bold = 0.3, layer = LY.text })
    runSet(U.lblSession, "SESSION TAPE")
    U.timer = mkRun({ x = 414, cy = 22, size = 17, font = FONT_MONO, color = P.bright, tracking = 0.8, bold = 0.5, align = "right", layer = LY.text })
    runSet(U.timer, "00:00")
    U.runLbl = mkRun({ x = 0, cy = 22, size = 8.5, font = FONT_MONO, color = P.bright, tracking = 1.4, bold = 0.4, align = "right", layer = LY.text })
    runSet(U.runLbl, "REC")
    U.liveDot = mkCircle(LY.mark, P.info, 0, 22, 3, true)

    -- scope meta row
    U.metaL = mkRun({ x = 26, cy = 45, size = 8.5, font = FONT_MONO, color = P.muted, tracking = 1.5, bold = 0.3, layer = LY.text })
    runSet(U.metaL, "EVENT TRACE")
    U.metaR = mkRun({ x = 414, cy = 45, size = 8.5, font = FONT_MONO, color = P.dim, tracking = 1.3, bold = 0.3, align = "right", layer = LY.text })
    runSet(U.metaR, "0 EVENTS")

    -- event trace track (30 slots, mirrored around y+32 baseline)
    local tx, ty, tw, th = 26, 56, 388, 60
    U.track = { x = tx, y = ty, w = tw, h = th }
    mkRect(LY.fill, P.track, tx, ty, tw, th)
    local slotW = tw / SLOTS
    for i = 1, SLOTS - 1 do
        mkRect(LY.line, P.faint, tx + floor(i * slotW), ty + 1, 1, th - 2)
    end
    mkRect(LY.mark, P.groove, tx, ty + 32, tw, 1)
    mkOutline(LY.line, P.line, tx, ty, tw, th, 1)
    mkRect(LY.mark, P.groove, tx + tw - 1, ty + 1, 1, th - 2)
    mkRect(LY.mark, P.bright, tx + tw - 3, ty + 1, 3, 3)

    -- 30 pooled tick bars + head caps (hidden until an event lands in the slot)
    U.ticks = {}
    for i = 1, SLOTS do
        local bar = mkRect(LY.mark, P.good, 0, 0, 2, 10)
        local cap = mkRect(LY.mark, P.warn, 0, 0, 4, 4)
        show(bar, false)
        show(cap, false)
        U.ticks[i] = { bar = bar, cap = cap }
    end

    -- stats strip
    local sx, sy, sw, sh = 26, 127, 388, 70
    mkRect(LY.fill, P.inset, sx, sy, sw, sh)
    for i = 1, 3 do
        mkRect(LY.line, P.line, sx + i * 97, sy + 1, 1, sh - 2)
    end
    mkOutline(LY.line, P.line, sx, sy, sw, sh, 1)

    local cells = {
        { label = "KILLS", color = P.good, key = "kills", size = 23, accent = false },
        { label = "DEATHS", color = P.bad, key = "deaths", size = 23, accent = false },
        { label = "HEADSHOTS", color = P.warn, key = "headshots", size = 23, accent = false },
        { label = "K/D", color = P.info, key = "kd", size = 25, accent = true },
    }
    U.vals = {}
    for i = 1, 4 do
        local c = cells[i]
        local cx = sx + (i - 1) * 97
        mkRect(LY.mark, c.color, cx + 10, sy + 1, 18, 2)
        mkRect(LY.mark, c.color, cx + 10, sy + 11, 5, 5)
        local lab = mkRun({ x = cx + 20, cy = sy + 14.5, size = 8, font = FONT_MONO, color = P.muted, tracking = 1.25, bold = 0.3, layer = LY.text })
        runSet(lab, c.label)
        local val = mkRun({ x = cx + 10, cy = sy + 38.5, size = c.size, font = FONT_UI, color = c.accent and c.color or P.bright, tracking = 0.2, bold = 0.7, layer = LY.text })
        runSet(val, "0")
        U.vals[c.key] = val
    end

    -- feed row
    mkRect(LY.line, P.line, 26, 207, 388, 1)
    U.feedLbl = mkRun({ x = 26, cy = 221, size = 8, font = FONT_MONO, color = P.dim, tracking = 1.5, bold = 0.3, layer = LY.text })
    runSet(U.feedLbl, "FEED")
    -- feed is split on the ▸ separator: text runs plus vector arrows, because
    -- Drawing fonts drop U+25B8 to a literal "?". Up to 4 parts / 3 arrows.
    U.feedSegs = {}
    for i = 1, 4 do
        local seg = mkRun({ x = 62, cy = 221, size = 10, font = FONT_MONO, color = rgb(198, 207, 219), tracking = 0.1, bold = 0, layer = LY.text })
        runSet(seg, "")
        U.feedSegs[i] = seg
    end
    U.feedArrows = {}
    local arrowCol = rgb(198, 207, 219)
    for i = 1, 3 do
        local top = mkLine(LY.text, arrowCol, 0, 0, 0, 0, 2)
        local bot = mkLine(LY.text, arrowCol, 0, 0, 0, 0, 2)
        local back = mkLine(LY.text, arrowCol, 0, 0, 0, 0, 2)
        show(top, false)
        show(bot, false)
        show(back, false)
        U.feedArrows[i] = { top = top, bot = bot, back = back }
    end
end

-- ============================================================================
-- render + state
-- ============================================================================

local function fmtTime(sec)
    sec = math.max(0, floor(sec))
    local h = floor(sec / 3600)
    local m = floor((sec % 3600) / 60)
    local s = sec % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
    return string.format("%02d:%02d", m, s)
end

local function layoutHeader()
    U.runLbl.cfg.x = 414 - U.timer.width - 8
    placeRun(U.runLbl)
    U.liveDot.bx = U.runLbl.cfg.x - U.runLbl.width - 9
    U.liveDot.o.Color = state.running and P.info or P.dim
end

local lastDrawn = { timer = "", feed = "", count = -1 }

local FEED_CY = 221
local ARROW_W, ARROW_H, ARROW_GAP = 5.5, 3.5, 5
local ARROW_SLOT = ARROW_GAP * 2 + ARROW_W

local function splitFeed(text)
    local parts, s = {}, 1
    while true do
        local i, j = string.find(text, TRI, s, true)
        if not i then break end
        parts[#parts + 1] = text:sub(s, i - 1)
        s = j + 1
    end
    parts[#parts + 1] = text:sub(s)
    local out = {}
    for k = 1, #parts do
        local p = parts[k]:match("^%s*(.-)%s*$")
        if p ~= "" then out[#out + 1] = p end
    end
    if #out == 0 then out[1] = text end
    return out
end

-- lays the feed out left to right: segment, vector arrow, segment, ...,
-- dropping trailing parts and ellipsizing the last kept one when it overflows
local function layoutFeed(text, color)
    local parts = splitFeed(text)
    local segs, arrows = U.feedSegs, U.feedArrows
    local n = #parts
    if n > #segs then n = #segs end
    for i = 1, #segs do
        local seg = segs[i]
        seg.cfg.maxW = nil
        if i <= n then
            seg.cfg.x = 0
            runSet(seg, parts[i], color)
        else
            runSet(seg, "", color)
        end
    end

    local x0 = 26 + U.feedLbl.width + 8
    local avail = 414 - x0
    local total = 0
    for i = 1, n do total += segs[i].width + (i > 1 and ARROW_SLOT or 0) end
    while n > 1 and total > avail do
        total -= segs[n].width + ARROW_SLOT
        runSet(segs[n], "", color)
        n -= 1
    end
    if n >= 1 and total > avail then
        local seg = segs[n]
        local base = total - seg.width
        seg.cfg.maxW = math.max(12, avail - base)
        runSet(seg, parts[n], color)
    end

    local pen = x0
    for i = 1, n do
        if i > 1 then
            local a = arrows[i - 1]
            local ax = pen + ARROW_GAP
            setLine(a.top, ax, FEED_CY - ARROW_H, ax + ARROW_W, FEED_CY, color)
            setLine(a.bot, ax, FEED_CY + ARROW_H, ax + ARROW_W, FEED_CY, color)
            setLine(a.back, ax, FEED_CY - ARROW_H, ax, FEED_CY + ARROW_H, color)
            show(a.top, true)
            show(a.bot, true)
            show(a.back, true)
            pen += ARROW_SLOT
        end
        local seg = segs[i]
        seg.cfg.x = pen
        placeRun(seg)
        pen += seg.width
    end
    for i = math.max(1, n), #arrows do
        local a = arrows[i]
        show(a.top, false)
        show(a.bot, false)
        show(a.back, false)
    end
end

local function render()
    -- timer + live dot
    local tstr = fmtTime(state.timer)
    if tstr ~= lastDrawn.timer then
        runSet(U.timer, tstr)
        lastDrawn.timer = tstr
    end
    runSet(U.runLbl, state.running and "REC" or "HOLD")
    layoutHeader()

    -- stat readouts
    local kd = state.deaths > 0 and string.format("%.2f", state.kills / state.deaths)
        or (state.kills > 0 and string.format("%.2f", state.kills) or EM)
    local kv, dv, hv = tostring(state.kills), tostring(state.deaths), tostring(state.headshots)
    if U.vals.kills.text ~= kv then runSet(U.vals.kills, kv) end
    if U.vals.deaths.text ~= dv then runSet(U.vals.deaths, dv) end
    if U.vals.headshots.text ~= hv then runSet(U.vals.headshots, hv) end
    if U.vals.kd.text ~= kd then runSet(U.vals.kd, kd) end

    -- event trace (oldest -> newest, last 30)
    local ev = state.events
    local n = #ev
    local start = math.max(1, n - SLOTS + 1)
    local shown = n > 0 and (n - start + 1) or 0
    local offset = SLOTS - shown
    local tr = U.track
    local slotW = tr.w / SLOTS
    for s = 1, SLOTS do
        local tk = U.ticks[s]
        local j = s - offset
        if j >= 1 and j <= shown then
            local evi = start + j - 1
            local kind = ev[evi]
            local cx = tr.x + (s - 0.5) * slotW
            local age = 1 - (j / shown)
            if kind == "death" then
                local col = mix(P.bad, P.track, age * 0.55)
                setRect(tk.bar, cx - 1, tr.y + 34, 2, 9, col)
                show(tk.bar, true)
                show(tk.cap, false)
            else
                local isHead = kind == "head" or kind == "headshot"
                local base = isHead and P.warn or P.good
                local col = mix(base, P.track, age * 0.55)
                local hh = isHead and 20 or 11
                setRect(tk.bar, cx - 1, tr.y + 32 - hh, 2, hh, col)
                show(tk.bar, true)
                if isHead then
                    setRect(tk.cap, cx - 2, tr.y + 32 - hh - 4, 4, 4, col)
                    show(tk.cap, true)
                else
                    show(tk.cap, false)
                end
            end
        else
            show(tk.bar, false)
            show(tk.cap, false)
        end
    end
    local countTxt = n .. " EVENT" .. (n == 1 and "" or "S")
    if countTxt ~= lastDrawn.count then
        runSet(U.metaR, countTxt)
        lastDrawn.count = countTxt
    end

    -- feed line
    local feedText, feedCol
    if state.feed ~= nil and state.feed ~= "" then
        feedText, feedCol = tostring(state.feed), rgb(198, 207, 219)
    else
        feedText, feedCol = EM .. " no feed yet " .. EM, P.dim
    end
    if feedText ~= lastDrawn.feed then
        layoutFeed(feedText, feedCol)
        lastDrawn.feed = feedText
    end

    applyAll()
end

-- ============================================================================
-- Fust bridge: KillFeed remote + vaultFust.killCounter fallback
-- ============================================================================

local myId = (LocalPlayer and LocalPlayer.UserId) or 0
local myName = (LocalPlayer and LocalPlayer.Name) or ""
local hookedRemote = nil
local seeded = false
local lastDeathAt = -10        -- dedupe deaths across Humanoid.Died + KillFeed
local deathsHooked = false

local function pushEvent(kind)
    state.events[#state.events + 1] = kind
    while #state.events > 200 do table.remove(state.events, 1) end
end

-- single entry point for a local death; dedupes so Died + KillFeed can't double-count
local function registerDeath(killerName)
    local now = os.clock()
    if now - lastDeathAt < 1.5 then
        -- already counted by the other source this death; just enrich the feed line
        if killerName then state.feed = tostring(killerName) .. " " .. TRI .. " KILL " .. TRI .. " YOU" end
        return false
    end
    lastDeathAt = now
    state.deaths += 1
    pushEvent("death")
    state.feed = tostring(killerName or "ENEMY") .. " " .. TRI .. " KILL " .. TRI .. " YOU"
    seeded = true
    return true
end

local function handleKillFeed(data)
    if type(data) ~= "table" or type(data.kills) ~= "table" then return end
    local changed = false
    for _, entry in ipairs(data.kills) do
        if type(entry) == "table" then
            local isMyKill = (entry.killerId ~= nil and entry.killerId == myId) or (entry.killer ~= nil and entry.killer == myName)
            local isMyDeath = (entry.victimId ~= nil and entry.victimId == myId) or (entry.victim ~= nil and entry.victim == myName)
            if isMyKill and not entry.npc then
                state.kills += 1
                local victim = tostring(entry.victim or "target")
                if entry.head then
                    state.headshots += 1
                    pushEvent("head")
                    state.feed = "YOU " .. TRI .. " HEADSHOT " .. TRI .. " " .. victim
                else
                    pushEvent("kill")
                    state.feed = "YOU " .. TRI .. " KILL " .. TRI .. " " .. victim
                end
                changed = true
            end
            if isMyDeath and not entry.npc then
                if registerDeath(entry.killer) then changed = true end
            end
        end
    end
    if changed then render() end
end

local function findKillFeed()
    local ok, rs = pcall(function() return game:GetService("ReplicatedStorage") end)
    if not ok or not rs then return nil end
    local fust = rs:FindFirstChild("Fust")
    local remotes = fust and fust:FindFirstChild("Remotes")
    local kf = remotes and remotes:FindFirstChild("KillFeed")
    return kf
end

local function hookRemote()
    local kf = findKillFeed()
    if not kf or kf == hookedRemote then return end
    local ok, conn = pcall(function() return kf.OnClientEvent:Connect(handleKillFeed) end)
    if ok and conn then
        hookedRemote = kf
        conns[#conns + 1] = conn
    end
end

-- Count deaths from the local Humanoid.Died event — reliable and independent of the
-- KillFeed payload shape (which names the victim field differently than the killer one).
local function hookDeaths()
    if deathsHooked or not LocalPlayer then return end
    deathsHooked = true
    local function bindChar(char)
        if not char then return end
        local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 5)
        if not hum then return end
        conns[#conns + 1] = hum.Died:Connect(function()
            if destroyed then return end
            if registerDeath(nil) then render() end
        end)
    end
    pcall(bindChar, LocalPlayer.Character)
    conns[#conns + 1] = LocalPlayer.CharacterAdded:Connect(function(c) pcall(bindChar, c) end)
end

local function syncFromStats()
    local ok, stats = pcall(function()
        local vf = ENV.vaultFust
        return vf and vf.killCounter and vf.killCounter.getStats and vf.killCounter.getStats()
    end)
    if not ok or type(stats) ~= "table" then return end
    local k = tonumber(stats.kills) or 0
    local d = tonumber(stats.deaths) or 0
    local h = tonumber(stats.headshots) or 0
    if not seeded then
        seeded = true
        state.kills = math.max(state.kills, k)
        state.deaths = math.max(state.deaths, d)
        state.headshots = math.max(state.headshots, h)
        return
    end
    local dk, dd, dh = k - state.kills, d - state.deaths, h - state.headshots
    if dk <= 0 and dd <= 0 then return end
    if dk > 0 then
        for _ = 1, dk do
            local head = dh > 0
            if head then dh -= 1 end
            pushEvent(head and "head" or "kill")
            state.kills += 1
            if head then state.headshots += 1 end
        end
        state.feed = "YOU " .. TRI .. " +" .. dk .. " KILL" .. (dk == 1 and "" or "S")
    end
    if dd > 0 then
        for _ = 1, dd do pushEvent("death") end
        state.deaths += dd
        state.feed = "DEATH " .. TRI .. " +" .. dd
    end
    render()
end

-- ============================================================================
-- loop + public API
-- ============================================================================

local lastStep = os.clock()

local function tickTimer(now)
    local dt = now - lastStep
    lastStep = now
    if state.running then state.timer = state.timer + dt end
    local tstr = fmtTime(state.timer)
    if tstr ~= lastDrawn.timer then
        runSet(U.timer, tstr)
        lastDrawn.timer = tstr
        layoutHeader()
        applyAll()
    end
end

conns[#conns + 1] = RunService.RenderStepped:Connect(function()
    if destroyed or not visible then
        lastStep = os.clock()
        return
    end
    local now = os.clock()
    tickTimer(now)
    if now - bridge.lastPoll < 0.5 then return end
    bridge.lastPoll = now
    if not bridge.enabled then return end
    hookRemote()
    hookDeaths()
    syncFromStats()
    if hiddenNative == nil or (hiddenNative and hiddenNative.gui) then
        suppressNative("VaultSessionTracker")
    end
end)

local function copyEvents()
    local out = {}
    for i = 1, #state.events do out[i] = state.events[i] end
    return out
end

function api:push(kind, label)
    kind = tostring(kind or "kill")
    if kind == "head" or kind == "headshot" then
        state.kills += 1
        state.headshots += 1
        pushEvent("head")
        state.feed = "YOU " .. TRI .. " HEADSHOT " .. TRI .. " " .. tostring(label or "target")
    elseif kind == "death" then
        state.deaths += 1
        pushEvent("death")
        state.feed = tostring(label or "ENEMY") .. " " .. TRI .. " KILL " .. TRI .. " YOU"
    else
        state.kills += 1
        pushEvent("kill")
        state.feed = "YOU " .. TRI .. " KILL " .. TRI .. " " .. tostring(label or "target")
    end
    seeded = true
    render()
    return api
end

function api:reset()
    state.timer = 0
    state.running = true
    state.kills, state.deaths, state.headshots = 0, 0, 0
    state.events = {}
    state.feed = nil
    seeded = true
    lastStep = os.clock()
    render()
    return api
end

function api:setState(t)
    if type(t) ~= "table" then return api end
    if tonumber(t.timer) then state.timer = tonumber(t.timer) end
    if type(t.running) == "boolean" then state.running = t.running end
    if tonumber(t.kills) then state.kills = floor(tonumber(t.kills)) end
    if tonumber(t.deaths) then state.deaths = floor(tonumber(t.deaths)) end
    if tonumber(t.headshots) then state.headshots = floor(tonumber(t.headshots)) end
    if type(t.events) == "table" then
        state.events = {}
        for i = 1, #t.events do
            local e = t.events[i]
            if type(e) == "table" then e = e.type end
            if e ~= nil then pushEvent(tostring(e)) end
        end
    end
    if t.feed ~= nil or t.feed == false then state.feed = t.feed and tostring(t.feed) or nil end
    seeded = true
    lastStep = os.clock()
    render()
    return api
end

function api:getState()
    return {
        timer = state.timer, running = state.running,
        kills = state.kills, deaths = state.deaths, headshots = state.headshots,
        events = copyEvents(), feed = state.feed,
    }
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

ENV[GLOBAL_NAME] = api
render()
if bridge.enabled then
    hookRemote()
    syncFromStats()
    suppressNative("VaultSessionTracker")
end
