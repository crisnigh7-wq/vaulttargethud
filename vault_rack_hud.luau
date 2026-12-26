-- language: Luau, file: vault_rack_hud.luau, runtime: Roblox ScreenGui (executor), target: Vault Field Instruments - 02 RACK (gear manifest, GUI edition)
--[[
  Vault Field Instruments - 02 RACK  (inventory viewer, 416 wide, height fits content)
  GUI (ScreenGui) port of vault-mockups/rack.html, slot edition: gear manifest for
  whoever is under the crosshair. Vault topline with range readout, target name plus
  ADS / RELOADING stamps (RELOADING blinks), amber-bracketed weapon slab, skin / LASER
  tags, then sectioned rows HOLSTERED (violet), ARMOR (steel), CLOTHING (mint), PACK
  (rose). variant "simple" drops the names and the leader/count into compact wrapping
  rows. NO TARGET empty state with the dashed crosshair box.

  Every gear slot is a fixed square: dark solid fill #090c11, a ViewportFrame showing
  the real item model (Fust ItemIcons.NewView / Apply), a 2-3 letter placeholder code
  (ItemIcons.Abbr) when the render is unavailable, and the category-colour 2px border
  drawn on top of the render. Slot sizes: equipped 56x56, full row 44x44, simple row
  38x38. Full-row labels: 64px cell centred under the slot, top = slot bottom + 4px.

  Wired read-only to Fust v27.2 (Fust itself is untouched):
    same crosshair pick as Fust's inventory viewer: alive player within 2000
    studs, camera LookVector dot > 0.985, highest dot wins
    pChar Tool attrs ItemId / WSkin / Laser   -> weapon   (else SwingTool attr, else Unarmed)
    pChar.FustHolster children attr HolsterItem -> HOLSTERED rows
    pChar.FustWear children attr ItemId, name contains "armor" -> ARMOR, else CLOTHING
    pChar.FustPack children names -> PACK rows (model name mapped back to its item id)
    pChar attrs LookAds ("ADS") and GunReload ~= "0" ("RELOADING")
    CoreGui.VaultInvViewer -> hidden while the bridge runs, restored on destroy

  Execute after Fust. Manual API (getgenv().VaultRackHUD):
    local hud = getgenv().VaultRackHUD
    hud:setBridge(false)                      -- stop reading Fust, show native panel again
    hud:setVariant("simple")                  -- "full" | "simple"  (also setState({ variant = ... }))
    hud:setPlaceholder("empty")               -- "code" | "empty"  fallback when a render is unavailable
    hud:setState({ target = {                 -- any subset of the contract below
        name = "locomoco_331", distance = 1081, ads = false, reloading = false,
        weapon = { id = "assault_rifle", name = "Assault Rifle", skin = "gingerbread", laser = false },
        holster = { { id = "revolver", name = "Revolver" } },
        armor = { { id = "riot_helmet", name = "Riot Helmet" } },
        clothing = { { id = "hoodie", name = "Hoodie" } },
        pack = { { id = "small_backpack", name = "Small Backpack" } },
    } })
    hud:setState({ target = false })          -- clear to NO TARGET
    hud:getState()
    hud:setVisible(false) / setPosition(x, y) / getFrame() / destroy()

  Drag: MouseButton1 or Touch anywhere in the panel. One RenderStepped hook polls
  the crosshair target every 0.2s, rebuilds the layout only when the gear changed
  and just retypes the distance when it moved.
]]

local ENV = (getgenv and getgenv()) or _G
local GLOBAL_NAME = "VaultRackHUD"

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
local TextService = game:GetService("TextService")
local CoreGui = nil
pcall(function() CoreGui = game:GetService("CoreGui") end)
local LocalPlayer = Players.LocalPlayer

local UDim2 = UDim2
local C3 = Color3.fromRGB
local floor, ceil, clamp, max, min = math.floor, math.ceil, math.clamp, math.max, math.min
local T_X, T_Y = Enum.TextXAlignment, Enum.TextYAlignment

local function rgb(r, g, b)
    return C3(r, g, b)
end

local function mix(a, b, t)
    t = clamp(t, 0, 1)
    local r = floor((a.R * (1 - t) + b.R * t) * 255 + 0.5)
    local g = floor((a.G * (1 - t) + b.G * t) * 255 + 0.5)
    local bl = floor((a.B * (1 - t) + b.B * t) * 255 + 0.5)
    return C3(clamp(r, 0, 255), clamp(g, 0, 255), clamp(bl, 0, 255))
end

local P = {
    panel = rgb(15, 18, 24), panelTop = rgb(17, 21, 27), panelBot = rgb(12, 15, 20),
    panelEdge = rgb(37, 43, 52), slot = rgb(9, 12, 17),
    line = rgb(35, 38, 44), text = rgb(238, 241, 245), bright = rgb(244, 246, 249), name = rgb(245, 247, 250),
    muted = rgb(138, 147, 162), dim = rgb(91, 100, 114), soft = rgb(163, 173, 187), iname = rgb(199, 208, 220),
    white = rgb(255, 255, 255), bad = rgb(255, 93, 85), amber = rgb(255, 194, 77),
    violet = rgb(177, 140, 255), steel = rgb(106, 169, 255), mint = rgb(111, 224, 166), rose = rgb(255, 155, 176),
}

local SLOT_FILL = rgb(9, 12, 17)
local ROW_FILL = mix(P.panel, P.white, 0.02)
local ROW_LINE = mix(P.panel, P.white, 0.06)
local ROW_LABEL = rgb(163, 173, 187)
local MIDDOT = "\194\183"
local EM = "\226\128\148"

-- ============================================================================
-- Fonts + text measurement
-- ============================================================================

local function enumFont(names, fallback)
    for i = 1, #names do
        local ok, v = pcall(function() return Enum.Font[names[i]] end)
        if ok and typeof(v) == "EnumItem" then return v end
    end
    return Enum.Font[fallback]
end

local MONO_BOLD_FACE = nil
pcall(function()
    MONO_BOLD_FACE = Font.new("rbxasset://fonts/families/RobotoMono.json", Enum.FontWeight.Bold)
end)

local FONTS = {
    mono = { e = enumFont({ "RobotoMono" }, "Code") },
    monob = { e = enumFont({ "RobotoMono" }, "Code"), face = MONO_BOLD_FACE },
    ui = { e = enumFont({ "Gotham" }, "SourceSans") },
    uimed = { e = enumFont({ "GothamMedium", "Gotham" }, "SourceSansSemibold") },
    uibold = { e = enumFont({ "GothamBold", "Gotham" }, "SourceSansBold") },
}

-- Optional GUI custom fonts. The inventory viewer is real GUI, so unlike the
-- Drawing panels it CAN use the user's custom TTFs via FontFace. The host script
-- sets getgenv().VaultGuiFont to a font name; we reuse getgenv().VaultFonts if the
-- host already registered the family, otherwise fetch + register from the fonts
-- repo. "Default"/nil keeps the built-in Gotham / RobotoMono look.
local FONT_BASE = "https://raw.githubusercontent.com/crisnigh7-wq/test1234/main/fonts/"
local FONT_FILES = {
    Micro = "micro.ttf", Nokia = "nokia.ttf", Minecraftia = "minecraftia.ttf",
    ["Smallest Pixel"] = "smallest_pixel-7.ttf", Monaco = "monaco.ttf",
    Monocraft = "monocraft.ttf", ["FS Tahoma"] = "fs-tahoma-8px.ttf", Verdana = "verdana.ttf",
}

local function httpGet(url)
    local tries = {
        function() return game:HttpGetAsync(url) end,
        function() return game:HttpGet(url) end,
        function() return (syn and syn.request and syn.request({ Url = url, Method = "GET" }).Body) end,
        function() return (request and request({ Url = url, Method = "GET" }).Body) end,
        function() return (http and http.request and http.request({ Url = url, Method = "GET" }).Body) end,
    }
    for i = 1, #tries do
        local ok, res = pcall(tries[i])
        if ok and type(res) == "string" and res ~= "" then return res end
    end
    return nil
end

local customFace = nil
local customCache = {}
local function loadCustomFont(name)
    if type(name) ~= "string" or name == "" or name == "Default" then
        customFace = nil
        return true
    end
    if customCache[name] ~= nil then
        customFace = customCache[name] or nil
        return customFace ~= nil
    end
    local ok, face = pcall(function()
        -- 1) reuse a family the host script already registered (ESP font loader)
        local shared = getgenv and getgenv().VaultFonts
        if shared then
            if type(shared.Faces) == "table" and shared.Faces[name] then return shared.Faces[name] end
            if type(shared.Get) == "function" then local f = shared.Get(name); if f then return f end end
        end
        -- 2) fetch + register ourselves
        local file = FONT_FILES[name]
        if not file or not (writefile and getcustomasset) then return nil end
        local ttfPath = "vault_fonts_" .. file
        if not (isfile and isfile(ttfPath)) then
            local data = httpGet(FONT_BASE .. file)
            if not data then return nil end
            writefile(ttfPath, data)
        end
        local ttfAsset = getcustomasset(ttfPath)
        local descPath = ttfPath .. ".font"
        writefile(descPath, game:GetService("HttpService"):JSONEncode({
            name = name,
            faces = { { name = "Regular", weight = 400, style = "Normal", assetId = ttfAsset } },
        }))
        return Font.new(getcustomasset(descPath), Enum.FontWeight.Regular, Enum.FontStyle.Normal)
    end)
    customCache[name] = (ok and face) or false
    customFace = (ok and face) or nil
    return customFace ~= nil
end

local function applyFont(lbl, fkey)
    local f = FONTS[fkey] or FONTS.ui
    if customFace then
        if pcall(function() lbl.FontFace = customFace end) then return end
    end
    lbl.Font = f.e
    if f.face then pcall(function() lbl.FontFace = f.face end) end
end

local function measure(text, size, fkey)
    text = tostring(text or "")
    if text == "" then return 0 end
    local f = FONTS[fkey] or FONTS.ui
    local ok, v = pcall(function()
        return TextService:GetTextSize(text, size, f.e, Vector2.new(10000, 100))
    end)
    if ok and v then return v.X end
    return #text * size * 0.62
end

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

local function fitEllipsis(text, maxW, size, fkey)
    text = tostring(text or "")
    if measure(text, size, fkey) <= maxW then return text end
    local chars = splitChars(text)
    while #chars > 0 do
        table.remove(chars)
        local cand = table.concat(chars) .. "..."
        if measure(cand, size, fkey) <= maxW then return cand end
    end
    return "..."
end

-- greedy two-line wrap for the 64px item names (second line ellipsized)
local function wrap2(text, maxW, size, fkey)
    text = tostring(text or "")
    if measure(text, size, fkey) <= maxW then return { text } end
    local words = {}
    for word in text:gmatch("%S+") do words[#words + 1] = word end
    local line1, idx = "", 0
    for i = 1, #words do
        local cand = line1 == "" and words[i] or (line1 .. " " .. words[i])
        if measure(cand, size, fkey) <= maxW then
            line1 = cand
            idx = i
        else
            break
        end
    end
    if line1 == "" then return { fitEllipsis(text, maxW, size, fkey) } end
    if idx >= #words then return { line1 } end
    local rest = {}
    for i = idx + 1, #words do rest[#rest + 1] = words[i] end
    return { line1, fitEllipsis(table.concat(rest, " "), maxW, size, fkey) }
end

-- ============================================================================
-- Core geometry, state, node builders
-- ============================================================================

local W, H = 416, 300
local X0, X1 = 14, 402
local px, py = 0, 0
local visible = true
local destroyed = false
local conns = {}
local state = { target = nil, variant = "full", placeholder = "code" }
local bridge = { enabled = true }
local U = {}
local builtSig = nil

local api = {}

local function mkFrame(parent, x, y, w, h, color, z, name)
    local f = Instance.new("Frame")
    f.BorderSizePixel = 0
    f.BackgroundColor3 = color or P.panel
    f.BackgroundTransparency = color and 0 or 1
    f.Position = UDim2.fromOffset(x, y)
    f.Size = UDim2.fromOffset(w, h)
    f.ZIndex = z or 1
    if name then f.Name = name end
    f.Parent = parent
    return f
end

local function mkText(parent, x, top, w, h, text, size, fkey, color, xalign, z)
    local t = Instance.new("TextLabel")
    t.BackgroundTransparency = 1
    t.BorderSizePixel = 0
    t.Position = UDim2.fromOffset(x, top)
    t.Size = UDim2.fromOffset(w, h)
    t.Text = text or ""
    t.TextSize = size
    t.TextColor3 = color or P.text
    t.TextXAlignment = xalign or T_X.Left
    t.TextYAlignment = T_Y.Center
    t.TextWrapped = false
    t.RichText = false
    t.TextTruncate = Enum.TextTruncate.None
    t.ZIndex = z or 2
    applyFont(t, fkey or "ui")
    t.Parent = parent
    return t
end

local function mkBorder(parent, x, y, w, h, color, t, z)
    t = t or 1
    return {
        top = mkFrame(parent, x, y, w, t, color, z),
        bottom = mkFrame(parent, x, y + h - t, w, t, color, z),
        left = mkFrame(parent, x, y, t, h, color, z),
        right = mkFrame(parent, x + w - t, y, t, h, color, z),
    }
end

local function recolor(b, color)
    b.top.BackgroundColor3 = color
    b.bottom.BackgroundColor3 = color
    b.left.BackgroundColor3 = color
    b.right.BackgroundColor3 = color
end

local function copyItems(arr)
    local out = {}
    for i = 1, #arr do out[i] = { id = arr[i].id, name = arr[i].name, abbr = arr[i].abbr } end
    return out
end

local function copyTarget(t)
    if type(t) ~= "table" then return nil end
    local w = t.weapon or {}
    return {
        name = t.name, distance = t.distance, ads = t.ads, reloading = t.reloading,
        weapon = { id = w.id, name = w.name, abbr = w.abbr, skin = w.skin, laser = w.laser, state = w.state },
        holster = copyItems(t.holster or {}), armor = copyItems(t.armor or {}),
        clothing = copyItems(t.clothing or {}), pack = copyItems(t.pack or {}),
    }
end

-- ============================================================================
-- ScreenGui, panel chrome (background, border, highlight, topline), drag
-- ============================================================================

local function guiParent()
    local ok, h = pcall(function() return gethui and gethui() end)
    if ok and h then return h end
    if CoreGui then return CoreGui end
    return LocalPlayer:FindFirstChildOfClass("PlayerGui") or LocalPlayer:WaitForChild("PlayerGui")
end

local screen = Instance.new("ScreenGui")
screen.Name = "VaultRackHUD"
screen.ResetOnSpawn = false
screen.IgnoreGuiInset = true
screen.DisplayOrder = 900
pcall(function() screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling end)
do
    local ok = pcall(function() screen.Parent = guiParent() end)
    if not ok then
        pcall(function()
            screen.Parent = LocalPlayer:FindFirstChildOfClass("PlayerGui") or LocalPlayer:WaitForChild("PlayerGui")
        end)
    end
end

local root = mkFrame(screen, 0, 0, W, H, P.panelEdge, 1, "Panel")
local innerBg = mkFrame(root, 1, 1, W - 2, H - 2, P.panelTop, 1, "Bg")
pcall(function()
    local g = Instance.new("UIGradient")
    g.Rotation = 90
    g.Color = ColorSequence.new(P.panelTop, P.panelBot)
    g.Parent = innerBg
end)
local topHi = mkFrame(innerBg, 0, 0, W - 2, 1, mix(P.panelTop, P.white, 0.05), 2, "TopHi")
local dyn = mkFrame(root, 0, 0, W, H, nil, 2, "Dyn")

-- static topline: vault mark (3 squares) + GEAR MANIFEST left, distance + STUDS right
local mark1 = mkFrame(root, X0, 19, 4, 4, P.text, 4)
local mark2 = mkFrame(root, X0 + 6, 19, 4, 4, mix(P.panel, P.text, 0.55), 4)
local mark3 = mkFrame(root, X0 + 12, 19, 4, 4, mix(P.panel, P.text, 0.25), 4)
local brandLbl = mkText(root, X0 + 20, 14, 140, 14, "GEAR MANIFEST", 9, "mono", P.muted, T_X.Left, 4)

local STUDS_W = ceil(measure("STUDS", 9, "mono")) + 3
local distLbl = mkText(root, X1 - STUDS_W, 17, STUDS_W, 13, "STUDS", 9, "mono", P.dim, T_X.Right, 4)
local distNum = mkText(root, X1 - STUDS_W - 5 - 90, 11, 90, 21, EM, 16, "monob", P.bright, T_X.Right, 4)

local function applyHeight()
    root.Size = UDim2.fromOffset(W, H)
    innerBg.Size = UDim2.fromOffset(W - 2, H - 2)
    topHi.Size = UDim2.fromOffset(W - 2, 1)
    dyn.Size = UDim2.fromOffset(W, H)
end

local function applyPosition()
    root.Position = UDim2.fromOffset(px, py)
    root.Visible = visible
end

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
        px = floor(max(0, (vw - W) * 0.5))
    else
        px = max(0, vw - W - 24)
    end
    py = clamp(offY, 0, max(0, vh - H - 24))
end

-- drag: whole panel, mouse or touch. InputObject.Position is GUI space (inset
-- subtracted); IgnoreGuiInset = true puts the panel in absolute screen coords,
-- so the live inset goes back in before the hit test.
local guiInset = { X = 0, Y = 0 }
local function refreshInputInset()
    local ok, inset = pcall(function() return GuiService:GetGuiInset() end)
    if ok and inset and type(inset.X) == "number" and type(inset.Y) == "number" then
        guiInset.X, guiInset.Y = inset.X, inset.Y
    end
end
refreshInputInset()

local dragging = false
local dragStartX, dragStartY, startPX, startPY = 0, 0, 0, 0

local function pointOf(input)
    return input.Position.X + guiInset.X, input.Position.Y + guiInset.Y
end

local function overPanel(x, y)
    if not visible then return false end
    local lx, ly = x - px, y - py
    return lx >= 0 and lx <= W and ly >= 0 and ly <= H
end

conns[#conns + 1] = UserInputService.InputBegan:Connect(function(input)
    if destroyed or not visible or dragging then return end
    local t = input.UserInputType
    if t ~= Enum.UserInputType.MouseButton1 and t ~= Enum.UserInputType.Touch then return end
    refreshInputInset()
    local x, y = pointOf(input)
    if not overPanel(x, y) then return end
    dragging = true
    dragStartX, dragStartY = x, y
    startPX, startPY = px, py
end)

conns[#conns + 1] = UserInputService.InputChanged:Connect(function(input)
    if destroyed or not dragging then return end
    local t = input.UserInputType
    if t ~= Enum.UserInputType.MouseMovement and t ~= Enum.UserInputType.Touch then return end
    local x, y = pointOf(input)
    local vw, vh = viewportSize()
    px = clamp(startPX + (x - dragStartX), 0, max(0, vw - W))
    py = clamp(startPY + (y - dragStartY), 0, max(0, vh - H))
    applyPosition()
end)

conns[#conns + 1] = UserInputService.InputEnded:Connect(function(input)
    if not dragging then return end
    local t = input.UserInputType
    if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
        dragging = false
    end
end)

-- ============================================================================
-- Native Fust GUI suppression (VaultInvViewer)
-- ============================================================================

local hiddenNative = nil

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

-- ============================================================================
-- Public API shell
-- ============================================================================

local function shutdown()
    if destroyed then return end
    destroyed = true
    restoreNative()
    for i = 1, #conns do
        pcall(function() conns[i]:Disconnect() end)
    end
    table.clear(conns)
    pcall(function() screen:Destroy() end)
    if ENV[GLOBAL_NAME] == api then
        ENV[GLOBAL_NAME] = nil
    end
end

function api:setVisible(on)
    visible = on ~= false
    if not visible then dragging = false end
    applyPosition()
    return api
end

function api:setPosition(x, y)
    px = tonumber(x) or px
    py = tonumber(y) or py
    applyPosition()
    return api
end

function api:getFrame()
    return { x = px, y = py, w = W, h = H, visible = visible }
end
api.frame = api.getFrame

function api:destroy()
    shutdown()
end

-- ============================================================================
-- Item DB, abbreviations, Fust ItemIcons viewport slots
-- ============================================================================

-- Executor thread identity: calling game code (require of a game ModuleScript,
-- or Fust's ItemIcons functions) from the executor's high identity drops the
-- thread's capability, so the NEXT Instance.new / .Parent throws "lacking
-- capability Plugin". gameCall drops to identity 2 for the call and restores the
-- original identity after, so GUI creation that follows still has its capability.
local getIdentity = (getthreadidentity or getidentity or (syn and syn.get_thread_identity))
local setIdentity = (setthreadidentity or setidentity or (syn and syn.set_thread_identity))
local function gameCall(fn, ...)
    local id = (getIdentity and getIdentity()) or 8
    if setIdentity then pcall(setIdentity, 2) end
    local res = { pcall(fn, ...) }
    if setIdentity then pcall(setIdentity, id) end
    return table.unpack(res)
end

local defsCache = nil
local reverseModels = nil

local function itemDefs()
    if defsCache then return defsCache end
    local ok, mod = gameCall(function()
        local rs = game:GetService("ReplicatedStorage")
        local fust = rs:FindFirstChild("Fust")
        local items = fust and fust:FindFirstChild("Items")
        return items and require(items)
    end)
    if ok and type(mod) == "table" and type(mod.Defs) == "table" then
        defsCache = mod.Defs
        return defsCache
    end
    return nil
end

local function defOf(id)
    if type(id) ~= "string" then return nil end
    local defs = itemDefs()
    local d = defs and defs[id]
    return type(d) == "table" and d or nil
end

local function formatId(id)
    if type(id) ~= "string" or id == "" then return nil end
    return (id:gsub("_", " "):gsub("(%a)([%w]*)", function(a, b) return a:upper() .. b end))
end

local function displayName(id)
    if type(id) ~= "string" or id == "" then return nil end
    local d = defOf(id)
    if d and type(d.name) == "string" and d.name ~= "" then return d.name end
    return formatId(id) or id
end

-- Fust ItemIcons.Abbr math: first letters of the alpha words in the def name
local function abbrFromName(src)
    local out = ""
    for word in tostring(src or ""):gmatch("%a+") do
        out = out .. string.upper(string.sub(word, 1, 1))
    end
    return string.sub(out, 1, 3)
end

local function abbrOf(id, name)
    local d = defOf(id)
    local src = (d and type(d.name) == "string" and d.name ~= "") and d.name or (name or formatId(id) or id or "")
    local a = abbrFromName(src)
    if a == "" then a = string.upper(tostring(id or "")):sub(1, 3) end
    return a
end

-- Robust id resolver. Fust's icon system only renders a string that is a real
-- Items.Defs key; otherwise it shows a letter. Slot sources don't always hand us
-- that key: a held rock's Tool is named "Rock" (def id "rock"), a backpack child
-- is "BackpackLarge" (def id "large_backpack"). resolveId maps any raw string
-- (attr value, Tool name, model name) back to the def id: exact id, then model
-- name, then lowercased, then de-camel/de-spaced display name.
local idLookup = nil
local function buildLookup()
    if idLookup then return idLookup end
    local defs = itemDefs()
    if not defs then return nil end
    local L = { id = {}, lowId = {}, model = {}, lowName = {} }
    for id, d in pairs(defs) do
        local sid = tostring(id)
        L.id[sid] = sid
        L.lowId[sid:lower()] = L.lowId[sid:lower()] or sid
        if type(d) == "table" then
            if type(d.model) == "string" and d.model ~= "" then
                L.model[d.model] = L.model[d.model] or sid
                L.model[d.model:lower()] = L.model[d.model:lower()] or sid
            end
            if type(d.name) == "string" and d.name ~= "" then
                L.lowName[d.name:lower()] = L.lowName[d.name:lower()] or sid
            end
        end
    end
    idLookup = L
    return L
end

-- Known model-name -> def id. Pack slots are identified by model name only
-- (FustPack children have no ItemId attr), and at runtime Items.Defs reads nil so
-- the reverse map below can't build -- this covers the model-named slots directly.
local KNOWN_MODEL_ID = {
    BackpackLarge = "large_backpack",
    BackpackSmall = "small_backpack",
}

local function resolveId(raw)
    if type(raw) ~= "string" or raw == "" then return raw end
    if KNOWN_MODEL_ID[raw] then return KNOWN_MODEL_ID[raw] end
    local L = buildLookup()
    if not L then return raw end
    if L.id[raw] then return raw end
    local low = raw:lower()
    -- "BackpackLarge" -> "backpack large" ; "metalHatchet" -> "metal hatchet"
    local spaced = (raw:gsub("(%l)(%u)", "%1 %2")):lower()
    return L.lowId[low] or L.model[raw] or L.model[low]
        or L.lowName[low] or L.lowName[spaced] or raw
end

-- kept for compatibility; pack children are model names -> resolve to the def id
local function packIdOf(modelName)
    return resolveId(modelName)
end

local Icons = nil
local function itemIcons()
    if Icons then return Icons end
    local ok, mod = gameCall(function()
        local rs = game:GetService("ReplicatedStorage")
        local fust = rs:FindFirstChild("Fust")
        local m = fust and fust:FindFirstChild("ItemIcons")
        return m and require(m)
    end)
    if ok and type(mod) == "table" and type(mod.NewView) == "function"
        and (type(mod.Get) == "function" or type(mod.Apply) == "function") then
        Icons = mod
    end
    return Icons
end

-- ============================================================================
-- Dynamic layer + ViewportFrame pool
-- ============================================================================

-- Rendering an icon clones a 3D model into a ViewportFrame -- the one real cost
-- in this panel. Pool finished viewports by item id in a hidden holder, so
-- sweeping the crosshair between players that share gear (everyone has burlap /
-- wood) reuses renders instead of re-cloning every rebuild. Park them before the
-- dynamic layer is torn down so the teardown never destroys a live render.
local iconPool = {}        -- id -> rendered ViewportFrame
local poolOrder = {}       -- recency, for the LRU cap
local POOL_CAP = 48
local poolHolder = mkFrame(screen, 0, 0, 8, 8, nil, 1, "IconPool")
poolHolder.Visible = false

local function touchIcon(id)
    for i = #poolOrder, 1, -1 do
        if poolOrder[i] == id then table.remove(poolOrder, i); break end
    end
    poolOrder[#poolOrder + 1] = id
end

local function evictIcons()
    local guard = 0
    while #poolOrder > POOL_CAP and guard <= #poolOrder do
        guard += 1
        local old = poolOrder[1]
        local ov = iconPool[old]
        if not ov then
            table.remove(poolOrder, 1)
        elseif ov.Parent == poolHolder then       -- parked -> safe to drop
            table.remove(poolOrder, 1)
            pcall(function() ov:Destroy() end)
            iconPool[old] = nil
        else                                       -- on screen -> keep, try next
            table.remove(poolOrder, 1)
            poolOrder[#poolOrder + 1] = old
        end
    end
end

-- Icon source resolution. Two paths, because Fust's own Get only returns items it
-- has already CACHED (ones your client rendered in its crafting/inventory UI) -- for
-- anything uncached it falls through to Items_m.Defs[id], which reads nil at runtime
-- and THROWS. So we try Get first (gives Fust's exact camera for cached items), and
-- for everything else clone the model straight out of Fust.Models with our own camera
-- -- the same thing Fust's internal imported() does, minus the broken Defs lookup.
local rawResolved = {}   -- raw -> { key, model, camCF } (camCF nil => fit a camera) or false

local function idCandidates(raw)
    raw = tostring(raw or "")
    local out, seen = {}, {}
    local function add(s)
        if type(s) == "string" and s ~= "" and not seen[s] then seen[s] = true; out[#out + 1] = s end
    end
    add(raw)
    add(KNOWN_MODEL_ID[raw])
    add(raw:lower())
    add((raw:gsub("(%l)(%u)", "%1_%2"):gsub("%s+", "_")):lower())   -- CamelCase / spaces -> snake_case
    add(resolveId(raw))
    return out
end

-- normalized-name -> Model/BasePart template under Fust.Models (built once)
local modelsMap = nil
local function buildModelsMap()
    if modelsMap then return modelsMap end
    local m = {}
    local ok = pcall(function()
        local fust = game:GetService("ReplicatedStorage"):FindFirstChild("Fust")
        local Models = fust and fust:FindFirstChild("Models")
        if not Models then return end
        for _, c in ipairs(Models:GetChildren()) do
            if c:IsA("Model") or c:IsA("BasePart") then
                m[c.Name] = m[c.Name] or c
                local k = c.Name:lower():gsub("[^%w]", "")
                m[k] = m[k] or c
            end
        end
    end)
    if ok then modelsMap = m end
    return modelsMap
end

-- id/name -> the template model in Fust.Models (handles snake_case, CamelCase, spaces)
local function findModel(raw)
    local m = buildModelsMap()
    if not m then return nil end
    raw = tostring(raw or "")
    local camel = raw:gsub("_(%w)", function(a) return a:upper() end):gsub("^%l", string.upper)
    for _, cand in ipairs({ raw, KNOWN_MODEL_ID[raw], camel }) do
        if type(cand) == "string" then
            if m[cand] then return m[cand] end
            local k = cand:lower():gsub("[^%w]", "")
            if m[k] then return m[k] end
        end
    end
    return m[raw:lower():gsub("[^%w]", "")]
end

-- returns key, model, camCF  (camCF nil => compute a fit camera); or nil
local function resolveSource(icons, raw)
    local c = rawResolved[raw]
    if c ~= nil then
        if c == false then return nil end
        return c.key, c.model, c.camCF
    end
    -- 1) Get: Fust's cache path (its exact framing), guarded since it throws on uncached ids
    for _, cand in ipairs(idCandidates(raw)) do
        local okG, got = gameCall(icons.Get, cand)
        if okG and type(got) == "table" and got.model and got.camCF then
            local r = { key = "get:" .. cand, model = got.model, camCF = got.camCF }
            rawResolved[raw] = r
            return r.key, r.model, r.camCF
        end
    end
    -- 2) fallback: clone straight from Fust.Models + compute our own camera (works uncached)
    local tmpl = findModel(raw)
    if tmpl then
        local r = { key = "mdl:" .. tmpl.Name, model = tmpl, camCF = nil }
        rawResolved[raw] = r
        return r.key, r.model, r.camCF
    end
    rawResolved[raw] = false
    return nil
end

-- frame a cloned model in a viewport: use Fust's camCF if we have it, else fit one
-- from the model's bounding box (3/4 view, FOV 30).
local function mountModel(view, model, camCF)
    return pcall(function()
        view:ClearAllChildren()
        view.CurrentCamera = nil
        local clone = model:Clone()
        local holder = clone
        if not clone:IsA("Model") then
            holder = Instance.new("Model")
            clone.Parent = holder
        end
        local cam = Instance.new("Camera")
        cam.FieldOfView = 30
        if camCF then
            cam.CFrame = camCF
        else
            local ok, cf, size = pcall(function() return holder:GetBoundingBox() end)
            local center = (ok and cf) and cf.Position or Vector3.zero
            local extent = (ok and size) and math.max(size.X, size.Y, size.Z, 1) or 4
            local dist = (extent * 0.5) / math.tan(math.rad(30) * 0.5) * 1.55
            cam.CFrame = CFrame.lookAt(center + Vector3.new(1, 0.5, 1).Unit * dist, center)
        end
        cam.Parent = view
        view.CurrentCamera = cam
        holder.Parent = view
    end) == true
end

local function renderNewIcon(icons, model, camCF, size)
    -- viewport DETACHED (no Parent) so the clone / camera setup runs cleanly;
    -- caller parents it afterwards at the restored executor identity.
    local okV, view = gameCall(icons.NewView, {
        Position = UDim2.fromOffset(0, 0),
        Size = UDim2.fromOffset(size, size),
        ZIndex = 2,
    })
    if not okV or typeof(view) ~= "Instance" then return nil, false end
    local applied = mountModel(view, model, camCF)
    return view, applied
end

-- Rendered viewport for a raw id string (pooled or freshly built), sized + parented.
local function acquireIcon(raw, size, parent)
    local icons = itemIcons()
    if not icons then return false end
    local key, model, camCF = resolveSource(icons, raw)
    if not key then return false end
    -- pool keyed by the resolved key, so variants of the same item share one render
    local view = iconPool[key]
    if view then
        local ok = pcall(function()
            view.Size = UDim2.fromOffset(size, size)
            view.Position = UDim2.fromOffset(0, 0)
            view.ZIndex = 2
            view.Parent = parent
            view.Visible = true
        end)
        if ok and view.Parent == parent then
            touchIcon(key)
            return true
        end
        iconPool[key] = nil   -- stale/destroyed -> re-render below
    end
    local v, applied = renderNewIcon(icons, model, camCF, size)
    if v and applied then
        pcall(function()
            v.Position = UDim2.fromOffset(0, 0)
            v.ZIndex = 2
            v.Visible = true
            v.Parent = parent
        end)
        iconPool[key] = v
        touchIcon(key)
        evictIcons()
        return true
    elseif v then
        pcall(function() v:Destroy() end)   -- render failed: don't pool
    end
    return false
end

local function clearDyn()
    U = {}
    -- park pooled viewports so the teardown below doesn't destroy them
    for _, v in pairs(iconPool) do
        pcall(function() v.Visible = false; v.Parent = poolHolder end)
    end
    local kids = dyn:GetChildren()
    for i = 1, #kids do
        pcall(function() kids[i]:Destroy() end)
    end
end

-- One gear slot: dark square -> ViewportFrame (real item model) -> abbr code ->
-- 2px category border on top. `item` = { id, name, abbr }. Returns the square.
local function mkSlot(parent, x, y, size, cat, item, phSize, phTrans, zRoot)
    local sq = mkFrame(parent, x, y, size, size, SLOT_FILL, zRoot or 3, "Slot")
    local applied = false
    local id = item and item.id
    if type(id) == "string" and id ~= "" then
        applied = acquireIcon(id, size, sq)
    end
    local abbr = item and item.abbr or ""
    if abbr == "" then
        abbr = abbrOf(item and item.id, item and item.name)
    end
    local ph = mkText(sq, 0, 0, size, size, abbr, phSize, "monob", cat, T_X.Center, 3)
    ph.TextTransparency = phTrans or 0.5
    ph.Visible = (not applied) and abbr ~= "" and state.placeholder ~= "empty"
    mkBorder(sq, 0, 0, size, size, cat, 2, 4)
    return sq
end

-- ============================================================================
-- ADS / RELOADING stamps, weapon slab, footer, empty state
-- ============================================================================

local function buildStamps(t, cy)
    local leftmost = nil
    local function stamp(word, color, xr)
        local tw = measure(word, 8, "monob")
        local w = floor(tw + 12 + 2 + 0.5)
        local bx = xr - w
        local top = cy - 9
        local fill = mkFrame(dyn, bx, top, w, 18, mix(P.panel, color, 0.10), 1)
        local border = mkBorder(dyn, bx, top, w, 18, color, 1, 2)
        local lbl = mkText(dyn, bx, top, w, 18, word, 8, "monob", color, T_X.Center, 3)
        return { x = bx, w = w, fill = fill, border = border, label = lbl }
    end
    if t.reloading then
        local s = stamp("RELOADING", P.bad, X1)
        U.relStamp = s
        leftmost = s.x
    end
    if t.ads then
        local s = stamp("ADS", P.amber, leftmost and (leftmost - 5) or X1)
        leftmost = s.x
    end
    return leftmost
end

local function mkLaserBadge(x, cy)
    local tw = measure("LASER", 8, "monob")
    local bw = floor(tw + 12 + 0.5)
    local top = floor(cy - 7)
    mkFrame(dyn, x, top, bw, 14, mix(P.panel, P.amber, 0.03), 1)
    mkBorder(dyn, x, top, bw, 14, mix(P.panel, P.amber, 0.5), 1, 2)
    mkText(dyn, x, top, bw, 14, "LASER", 8, "monob", P.amber, T_X.Center, 3)
    return bw
end

-- Weapon slab: amber left rule, 8-step warm gradient fill, 56x56 slot, brackets
local function buildWeapon(t, y0)
    local WW, WH = 388, 78
    local tintA = mix(P.panel, P.amber, 0.06)
    local tintB = mix(P.panel, P.white, 0.012)
    for i = 0, 7 do
        local f = i / 8
        local c
        if f <= 0.55 then
            c = mix(tintA, tintB, f / 0.55)
        else
            c = mix(tintB, P.panel, (f - 0.55) / 0.45)
        end
        local sx = X0 + floor(i * WW / 8)
        local ex = X0 + floor((i + 1) * WW / 8)
        mkFrame(dyn, sx, y0, ex - sx, WH, c, 1)
    end
    mkBorder(dyn, X0, y0, WW, WH, P.line, 1, 2)
    mkFrame(dyn, X0, y0, 2, WH, P.amber, 2)

    local bx, by, bs = X0 + 13, y0 + 11, 56
    local w = t.weapon or {}
    mkSlot(dyn, bx, by, bs, P.amber, w, 15, 0.38, 3)

    local brCol = rgb(228, 232, 238)
    local bl, bt = bx - 4, by - 4
    mkFrame(dyn, bl, bt, 7, 2, brCol, 4)
    mkFrame(dyn, bl, bt, 2, 7, brCol, 4)
    local tr, tb = bx + bs + 4, by + bs + 4
    mkFrame(dyn, tr - 7, tb - 2, 7, 2, brCol, 4)
    mkFrame(dyn, tr - 2, tb - 7, 2, 7, brCol, 4)

    local ix = bx + bs + 12
    local maxW = X1 - 12 - ix
    -- header reflects state: EQUIPPED (holding it) vs LAST USED (not holding, just
    -- their most recent weapon). LAST USED is dimmed so it never reads as equipped.
    local lastUsed = w.state == "lastused"
    local hdr = lastUsed and "LAST USED" or "EQUIPPED"
    local hdrCol = lastUsed and P.dim or P.muted
    local nameCol = lastUsed and P.muted or rgb(244, 246, 249)
    mkText(dyn, ix, y0 + 8, 120, 14, hdr, 9, "mono", hdrCol, T_X.Left, 3)
    local wn = mkText(dyn, ix, y0 + 21, maxW, 19, w.name or "Unarmed", 15, "uimed", nameCol, T_X.Left, 3)
    wn.TextTruncate = Enum.TextTruncate.AtEnd

    local skin = w.skin
    local laser = w.laser == true
    local tagCy = laser and (y0 + 50.5) or (y0 + 49)
    local tagTop = floor(tagCy - 6)
    if skin then
        local laserW = laser and 7 or 0
        local sr = mkText(dyn, ix, tagTop, maxW - laserW, 13, "skin " .. MIDDOT .. " " .. skin, 9, "mono", P.muted, T_X.Left, 3)
        sr.TextTruncate = Enum.TextTruncate.AtEnd
        if laser then
            mkLaserBadge(ix + math.min(measure(sr.Text, 9, "mono"), maxW - laserW) + 7, tagCy)
        end
    elseif laser then
        mkLaserBadge(ix, tagCy)
    else
        local nr = mkText(dyn, ix, tagTop, maxW, 13, "no skin " .. MIDDOT .. " no attachments", 9, "mono", P.dim, T_X.Left, 3)
        nr.TextTruncate = Enum.TextTruncate.AtEnd
    end
end

local function buildFoot(y, total)
    local lineY = y + 11
    mkFrame(dyn, X0, lineY, 388, 1, P.line, 1)
    mkText(dyn, X0, lineY + 7, 220, 14, total .. " ITEMS TRACKED", 8, "mono", P.dim, T_X.Left, 2)
    mkText(dyn, X1 - 220, lineY + 7, 220, 14, "RANGE " .. MIDDOT .. " 2000 STUDS", 8, "mono", P.dim, T_X.Right, 2)
    return lineY + 28
end

local function buildEmpty()
    mkText(dyn, X0, 38, 300, 26, "No target", 19, "uibold", P.dim, T_X.Left, 3)

    -- 58x58 dashed box + crosshair reticle
    local bx, by, bs = 179, 88, 58
    local dc = rgb(58, 66, 80)
    local pos = 0
    while pos < bs do
        local sz = min(6, bs - pos)
        mkFrame(dyn, bx + pos, by, sz, 2, dc, 1)
        mkFrame(dyn, bx + pos, by + bs - 2, sz, 2, dc, 1)
        mkFrame(dyn, bx, by + pos, 2, sz, dc, 1)
        mkFrame(dyn, bx + bs - 2, by + pos, 2, sz, dc, 1)
        pos += 10
    end
    local rx, ry = bx + 15, by + 15
    local ring = mkFrame(dyn, rx + 7, ry + 7, 14, 14, nil, 2)
    pcall(function()
        local c = Instance.new("UICorner")
        c.CornerRadius = UDim.new(0.5, 0)
        c.Parent = ring
        local s = Instance.new("UIStroke")
        s.Thickness = 1.5
        s.Color = P.dim
        s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
        s.Parent = ring
    end)
    mkFrame(dyn, rx, ry + 13, 5, 2, P.dim, 2)
    mkFrame(dyn, rx + 23, ry + 13, 5, 2, P.dim, 2)
    mkFrame(dyn, rx + 13, ry, 2, 5, P.dim, 2)
    mkFrame(dyn, rx + 13, ry + 23, 2, 5, P.dim, 2)

    mkText(dyn, 0, 153, W, 16, "NO TARGET", 12, "monob", rgb(195, 204, 216), T_X.Center, 3)
    mkText(dyn, 0, 172, W, 16, "Center a player within 2000 studs", 10, "mono", P.dim, T_X.Center, 3)
    return 215
end

-- ============================================================================
-- Section rows (full / simple), state normalisation, signature, build
-- ============================================================================

local CATS = {
    { key = "holster", label = "HOLSTERED", color = P.violet },
    { key = "armor", label = "ARMOR", color = P.steel },
    { key = "clothing", label = "CLOTHING", color = P.mint },
    { key = "pack", label = "PACK", color = P.rose },
}

-- full variant: 44px slots, two-line centered names, dotted leader + count
local function buildRowsFull(t, y0)
    local colX = X0 + 11
    local innerR = X1 - 9
    local y = y0
    local any = false
    for c = 1, #CATS do
        local cat = CATS[c]
        local items = t[cat.key]
        if type(items) == "table" and #items > 0 then
            any = true
            local cells, vis, nVis = {}, {}, 0
            for k = 1, #items do
                local it = items[k]
                local lines = wrap2(it.name, 64, 9, "ui")
                local col = (k - 1) % 5
                local li = floor((k - 1) / 5) + 1
                if li > nVis then nVis = li end
                vis[li] = vis[li] or { names = 1 }
                if #lines > vis[li].names then vis[li].names = #lines end
                cells[k] = { lines = lines, col = col, li = li }
            end
            local cur, areaH = y + 24, 0
            for li = 1, nVis do
                local v = vis[li]
                v.top = cur
                v.blockH = 44 + 4 + 11 * v.names
                areaH += v.blockH + (li > 1 and 8 or 0)
                cur += v.blockH + 8
            end
            local rowH = 24 + areaH + 9
            mkFrame(dyn, X0, y, 388, rowH, ROW_FILL, 1, "Row")
            mkBorder(dyn, X0, y, 388, rowH, ROW_LINE, 1, 2)
            mkFrame(dyn, X0, y, 2, rowH, cat.color, 2)

            local hcy = y + 12
            mkFrame(dyn, colX, hcy - 3, 5, 5, cat.color, 2)
            local labW = measure(cat.label, 8, "mono")
            mkText(dyn, colX + 12, hcy - 6, labW + 12, 12, cat.label, 8, "mono", ROW_LABEL, T_X.Left, 3)
            local cntTxt = string.format("%02d", #items)
            local cntW = ceil(measure(cntTxt, 8, "mono")) + 2
            mkText(dyn, innerR - cntW, hcy - 6, cntW, 12, cntTxt, 8, "mono", P.dim, T_X.Right, 3)
            local leadA = colX + 12 + labW + 7
            local leadB = innerR - cntW - 7
            local dotCol = mix(P.panel, P.white, 0.17)
            local dx = leadA
            while dx < leadB - 1 do
                mkFrame(dyn, dx, hcy, 2, 1, dotCol, 2)
                dx += 4
            end

            for k = 1, #items do
                local it, cell = items[k], cells[k]
                local ix = colX + cell.col * 71
                local iy = vis[cell.li].top
                mkSlot(dyn, ix + 10, iy, 44, cat.color, it, 13, 0.5, 3)
                for li = 1, #cell.lines do
                    local nr = mkText(dyn, ix, iy + 48 + (li - 1) * 11, 64, 11, cell.lines[li], 9, "ui", P.iname, T_X.Center, 5)
                    nr.TextTruncate = Enum.TextTruncate.AtEnd
                end
            end
            y += rowH + 7
        end
    end
    if not any then return y0 end
    return y - 7
end

-- simple variant: 38px slots, no names, compact rows wrapping across the width
local function buildRowsSimple(t, y0)
    local x, lineTop = X0, y0
    local any = false
    for c = 1, #CATS do
        local cat = CATS[c]
        local items = t[cat.key]
        if type(items) == "table" and #items > 0 then
            any = true
            local n = #items
            local labW = measure(cat.label, 8, "mono")
            local headW = 5 + 5 + labW
            local itemsW = n * 38 + (n - 1) * 5
            local rowW = ceil(17 + max(headW, itemsW))
            local rowH = 67
            if x + rowW > X1 + 1 then
                x = X0
                lineTop += rowH + 6
            end
            mkFrame(dyn, x, lineTop, rowW, rowH, ROW_FILL, 1, "Row")
            mkBorder(dyn, x, lineTop, rowW, rowH, ROW_LINE, 1, 2)
            mkFrame(dyn, x, lineTop, 2, rowH, cat.color, 2)
            local hcy = lineTop + 11
            mkFrame(dyn, x + 9, hcy - 3, 5, 5, cat.color, 2)
            mkText(dyn, x + 19, hcy - 6, labW + 12, 12, cat.label, 8, "mono", ROW_LABEL, T_X.Left, 3)
            for k = 1, n do
                local bx = x + 9 + (k - 1) * 43
                local by = lineTop + 21
                mkSlot(dyn, bx, by, 38, cat.color, items[k], 11, 0.5, 3)
            end
            x += rowW + 6
        end
    end
    if not any then return y0 end
    return lineTop + 67
end

-- ============================================================================
-- State normalisation, structure signature, build + refresh
-- ============================================================================

local function normItem(it)
    if type(it) ~= "table" then return nil end
    local id = resolveId(it.id ~= nil and tostring(it.id) or "")
    local name = it.name
    if name == nil or tostring(name) == "" then name = displayName(id) or "?" end
    local abbr = it.abbr
    if abbr == nil then abbr = abbrOf(id, tostring(name)) end
    return { id = id, name = tostring(name), abbr = tostring(abbr) }
end

local function normItems(arr)
    local out = {}
    if type(arr) == "table" then
        for i = 1, #arr do
            local v = normItem(arr[i])
            if v then out[#out + 1] = v end
        end
    end
    return out
end

local function normTarget(t)
    if type(t) ~= "table" then return nil end
    local w = type(t.weapon) == "table" and t.weapon or {}
    local wid = resolveId(w.id ~= nil and tostring(w.id) or "")
    local wname = w.name
    if wname == nil or tostring(wname) == "" then
        wname = (wid ~= "" and displayName(wid)) or "Unarmed"
    end
    wname = tostring(wname)
    local wabbr = w.abbr
    if wabbr == nil then
        wabbr = (wid ~= "" or wname ~= "Unarmed") and abbrOf(wid ~= "" and wid or nil, wname) or ""
    end
    local skin = w.skin
    if skin ~= nil and tostring(skin) == "" then skin = nil end
    return {
        name = tostring(t.name or "unknown"),
        distance = tonumber(t.distance),
        ads = t.ads == true,
        reloading = t.reloading == true,
        weapon = {
            id = wid, name = wname, abbr = tostring(wabbr),
            skin = skin ~= nil and tostring(skin) or nil,
            laser = w.laser == true,
            state = (w.state == "equipped" or w.state == "lastused" or w.state == "none") and w.state
                or (wid == "" and wname == "Unarmed" and "none" or "equipped"),
        },
        holster = normItems(t.holster),
        armor = normItems(t.armor),
        clothing = normItems(t.clothing),
        pack = normItems(t.pack),
    }
end

local function structSig(t, variant, placeholder)
    if not t then return variant .. "|" .. tostring(placeholder) .. "|none" end
    local parts = { variant, tostring(placeholder), tostring(t.name), tostring(t.ads), tostring(t.reloading) }
    local w = t.weapon
    if w then
        parts[#parts + 1] = tostring(w.id) .. "/" .. tostring(w.name) .. "/" .. tostring(w.abbr) .. "/" .. tostring(w.skin) .. "/" .. tostring(w.laser) .. "/" .. tostring(w.state)
    else
        parts[#parts + 1] = "-"
    end
    for c = 1, #CATS do
        local arr = t[CATS[c].key]
        parts[#parts + 1] = "|"
        if arr then
            for i = 1, #arr do
                parts[#parts + 1] = tostring(arr[i].id) .. "/" .. tostring(arr[i].name) .. "/" .. tostring(arr[i].abbr)
            end
        end
    end
    return table.concat(parts, "\30")
end

local lastDistance = nil

local function refreshDistance()
    local t = state.target
    if not t then return end
    local d = tonumber(t.distance)
    local txt = d and tostring(floor(d + 0.5)) or EM
    if txt ~= lastDistance then
        lastDistance = txt
        distNum.Text = txt
        distNum.TextColor3 = P.bright
        distLbl.Text = "STUDS"
    end
end

local function build()
    local t = state.target
    local sig = structSig(t, state.variant, state.placeholder)
    if sig == builtSig then return end
    builtSig = sig
    clearDyn()

    local h
    if not t then
        h = buildEmpty()
    else
        local total = 1
        for c = 1, #CATS do
            local arr = t[CATS[c].key]
            if arr then total += #arr end
        end
        local stampLeft = buildStamps(t, 51)
        local nameMax = (stampLeft and (stampLeft - 10) or X1) - X0
        local nm = mkText(dyn, X0, 39, max(60, nameMax), 24, tostring(t.name) .. "'s Gear", 19, "uibold", P.name, T_X.Left, 3)
        nm.TextTruncate = Enum.TextTruncate.AtEnd
        buildWeapon(t, 75)
        local rowsBottom
        if state.variant == "simple" then
            rowsBottom = buildRowsSimple(t, 163)
        else
            rowsBottom = buildRowsFull(t, 163)
        end
        h = buildFoot(rowsBottom, total)
    end

    H = h
    applyHeight()
    lastDistance = nil
    if t then
        refreshDistance()
    else
        distNum.Text = EM
        distNum.TextColor3 = P.dim
        distLbl.Text = ""
    end
    local vw, vh = viewportSize()
    px = clamp(px, 0, max(0, vw - W))
    py = clamp(py, 0, max(0, vh - H))
    applyPosition()
end

-- ============================================================================
-- 02 RACK — Fust bridge: crosshair pick, gear ids for the icon slots
-- ============================================================================

local myPlayer = LocalPlayer

local function attr(inst, name)
    local ok, v = pcall(function() return inst:GetAttribute(name) end)
    if ok then return v end
    return nil
end

local function mkItem(id)
    id = resolveId(id)
    if type(id) ~= "string" or id == "" then return nil end
    local nm = displayName(id) or id
    return { id = id, name = nm, abbr = abbrOf(id, nm) }
end

-- FustPack children: prefer an id attribute if present, else the child name
-- (usually a model name like "BackpackLarge"); resolveId maps either to the def id.
local function packItem(child)
    local raw = attr(child, "ItemId") or attr(child, "PackItem") or attr(child, "HolsterItem")
    if type(raw) ~= "string" or raw == "" then raw = tostring(child.Name) end
    local id = resolveId(raw)
    local nm = displayName(id)
    if not nm or nm == "" then
        nm = tostring(raw):gsub("(%l)(%u)", "%1 %2"):gsub("(%u)", " %1")
        nm = nm:gsub("^%s+", "")
    end
    return { id = id, name = nm, abbr = abbrOf(id, nm) }
end

local function buildTarget(plr, myRoot)
    local pChar = plr.Character
    if not pChar then return nil end
    local pRoot = pChar:FindFirstChild("HumanoidRootPart")
    local dist = pRoot and floor((pRoot.Position - myRoot.Position).Magnitude) or nil
    local dName = plr.DisplayName
    if type(dName) ~= "string" or dName == "" then dName = tostring(plr.Name) end

    local gr = attr(pChar, "GunReload")
    local t = {
        name = dName, distance = dist,
        ads = attr(pChar, "LookAds") == true,
        reloading = gr ~= nil and tostring(gr) ~= "0",
        holster = {}, armor = {}, clothing = {}, pack = {},
    }

    local tool = pChar:FindFirstChildOfClass("Tool")
    if tool then
        local idAttr = attr(tool, "ItemId")
        local skin = attr(tool, "WSkin")
        local laser = attr(tool, "Laser")
        local hasId = type(idAttr) == "string" and idAttr ~= ""
        local id = resolveId(hasId and idAttr or tostring(tool.Name))
        local nm = displayName(id) or tostring(tool.Name)
        local laserOn = laser == true or (type(laser) == "number" and laser ~= 0)
            or (type(laser) == "string" and laser ~= "" and laser:lower() ~= "0" and laser:lower() ~= "none" and laser:lower() ~= "false")
        t.weapon = {
            id = id, name = nm, abbr = abbrOf(id, nm),
            skin = (skin ~= nil and tostring(skin) ~= "") and tostring(skin) or nil,
            laser = laserOn, state = "equipped",
        }
    else
        -- nothing in hand: SwingTool is the LAST USED weapon, shown as such (not equipped)
        local swing = attr(pChar, "SwingTool")
        if type(swing) == "string" and swing ~= "" then
            local sid = resolveId(swing)
            local nm = displayName(sid) or swing
            t.weapon = { id = sid, name = nm, abbr = abbrOf(sid, nm), skin = nil, laser = false, state = "lastused" }
        else
            t.weapon = { id = "", name = "Unarmed", abbr = "", skin = nil, laser = false, state = "none" }
        end
    end

    local holster = pChar:FindFirstChild("FustHolster")
    if holster then
        for _, c in ipairs(holster:GetChildren()) do
            local it = mkItem(attr(c, "HolsterItem"))
            if it then t.holster[#t.holster + 1] = it end
        end
    end

    local wear = pChar:FindFirstChild("FustWear")
    if wear then
        local armorIds, clothIds, armorOrder, clothOrder = {}, {}, {}, {}
        for _, c in ipairs(wear:GetChildren()) do
            local id = attr(c, "ItemId")
            if type(id) == "string" and id ~= "" then
                if tostring(c.Name):lower():find("armor", 1, true) then
                    if not armorIds[id] then armorIds[id] = true; armorOrder[#armorOrder + 1] = id end
                elseif not clothIds[id] then
                    clothIds[id] = true; clothOrder[#clothOrder + 1] = id
                end
            end
        end
        for i = 1, #armorOrder do
            local it = mkItem(armorOrder[i])
            if it then t.armor[#t.armor + 1] = it end
        end
        for i = 1, #clothOrder do
            if not armorIds[clothOrder[i]] then
                local it = mkItem(clothOrder[i])
                if it then t.clothing[#t.clothing + 1] = it end
            end
        end
        table.sort(t.armor, function(a, b) return a.name < b.name end)
        table.sort(t.clothing, function(a, b) return a.name < b.name end)
    end

    local pack = pChar:FindFirstChild("FustPack")
    if pack then
        for _, c in ipairs(pack:GetChildren()) do
            t.pack[#t.pack + 1] = packItem(c)
        end
        table.sort(t.pack, function(a, b) return a.name < b.name end)
    end
    return normTarget(t)
end

local function readTarget()
    local me = myPlayer
    local cam = Workspace.CurrentCamera
    if not me or not cam then return nil end
    local myChar = me.Character
    local myRoot = myChar and (myChar:FindFirstChild("HumanoidRootPart") or myChar:FindFirstChild("Head"))
    if not myRoot then return nil end
    local okCF, camCF = pcall(function() return cam.CFrame end)
    if not okCF or not camCF then return nil end
    local camPos, camLook = camCF.Position, camCF.LookVector
    local okList, list = pcall(function() return Players:GetPlayers() end)
    if not okList or type(list) ~= "table" then return nil end
    local best, bestDot = nil, 0.985
    for i = 1, #list do
        local plr = list[i]
        if plr ~= me then
            local pChar = plr.Character
            if pChar then
                local pRoot = pChar:FindFirstChild("HumanoidRootPart") or pChar:FindFirstChild("Head")
                local hum = pChar:FindFirstChildOfClass("Humanoid")
                if pRoot and hum and hum.Health > 0 then
                    local to = pRoot.Position - camPos
                    local dist = to.Magnitude
                    if dist >= 1 and dist <= 2000 then
                        local dot = camLook:Dot(to / dist)
                        if dot > bestDot then bestDot = dot; best = plr end
                    end
                end
            end
        end
    end
    if not best then return nil end
    return buildTarget(best, myRoot)
end

-- ============================================================================
-- 02 RACK — loop, public API, boot
-- ============================================================================

local blinkStamp, blinkShown = nil, nil
local lastPoll = -1

conns[#conns + 1] = RunService.RenderStepped:Connect(function()
    if destroyed or not visible then return end
    local now = os.clock()

    -- RELOADING stamp: hard 2-step blink, 0.5s per phase (dimmer solid colour)
    if U.relStamp ~= blinkStamp then blinkStamp = U.relStamp; blinkShown = nil end
    if blinkStamp then
        local phase = floor(now * 2) % 2 == 0
        if phase ~= blinkShown then
            blinkShown = phase
            local s = blinkStamp
            local c = phase and P.bad or mix(P.bad, P.panel, 0.62)
            s.label.TextColor3 = c
            recolor(s.border, c)
            s.fill.BackgroundColor3 = phase and mix(P.panel, P.bad, 0.10) or mix(P.panel, P.bad, 0.04)
        end
    end

    if now - lastPoll < 0.2 then return end
    lastPoll = now
    if not bridge.enabled then return end
    suppressNative("VaultInvViewer")
    local t = readTarget()
    if t then
        state.target = t
        build()
        refreshDistance()
    elseif state.target ~= nil then
        state.target = nil
        build()
    end
end)

function api:setState(patch)
    if type(patch) ~= "table" then return api:getState() end
    if patch.target == false or patch.clear == true then
        state.target = nil
    elseif patch.target ~= nil then
        state.target = normTarget(patch.target)
    end
    if patch.variant == "full" or patch.variant == "simple" then
        state.variant = patch.variant
    end
    if patch.placeholder == "code" or patch.placeholder == "empty" then
        state.placeholder = patch.placeholder
    end
    build()
    refreshDistance()
    return api:getState()
end

function api:setVariant(v)
    if v == "full" or v == "simple" then
        state.variant = v
        build()
    end
    return api
end

function api:setPlaceholder(v)
    if v == "code" or v == "empty" then
        state.placeholder = v
        build()
    end
    return api
end

-- GUI custom font: name from the fonts repo (Nokia, Micro, Monocraft, ...) or
-- "Default" for the built-in Gotham/RobotoMono. Host sets getgenv().VaultGuiFont.
function api:setFont(name)
    loadCustomFont(name)
    pcall(function() applyFont(brandLbl, "mono") end)
    pcall(function() applyFont(distLbl, "mono") end)
    pcall(function() applyFont(distNum, "monob") end)
    builtSig = nil
    build()
    return api
end

function api:getState()
    return { target = copyTarget(state.target), variant = state.variant, placeholder = state.placeholder }
end

function api:setBridge(on)
    bridge.enabled = on ~= false
    if bridge.enabled then
        lastPoll = -1
    else
        restoreNative()
    end
    return api
end

-- boot: NO TARGET until a live target is under the crosshair
defaultPosition("left", 150)
loadCustomFont(ENV.VaultGuiFont)
pcall(function() applyFont(brandLbl, "mono") end)
pcall(function() applyFont(distLbl, "mono") end)
pcall(function() applyFont(distNum, "monob") end)
build()
ENV[GLOBAL_NAME] = api
if bridge.enabled then
    suppressNative("VaultInvViewer")
    local t = readTarget()
    if t then
        state.target = t
        build()
        refreshDistance()
    end
end
