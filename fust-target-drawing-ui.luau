--[[
  Vault target panel for Fust Survival - full Drawing UI (built for Lynx, Luau).

  Execute this file after the Fust script: while CoreGui.VaultTargetInfo exists
  it mirrors that ScreenGui live and hides its old panel, replacing it with the
  1:1 Drawing version of the Vault target panel from vault-ui.html (same
  geometry, title bar, frames, accent line, avatar tile, stat grid and gradient
  bars). No edits to the Fust script are needed; the old ScreenGui keeps
  updating in the background and is restored when this UI unloads.

  What the bridge reads from Fust's VaultTargetInfo:
    NameLabel.Text  -> name / handle in the header; the looked-at Player is
                       also matched by name so its UserId comes straight from
                       Players, giving the real headshot even when Fust's own
                       PFP.Image is blank, stale or still loading
    PFP.Image       -> fallback avatar source (rbxthumb:// or https) if the
                       player cannot be matched
    HpText + HpFill -> health number and health bar
    InfoLabel.Text  -> weapon + distance ("Wooden Spear  *  1064 studs")
    VisLabel.Text   -> STATUS cell: EXPOSED / COVERED (Visible true/false)

  PLAYER STATE is a separate cell using the same character attributes Fust's
  inventory viewer reads off the target Player's Character:
    LookAds == true               -> "ADS"       (orange #FF6B35)
    GunReload ~= nil and ~= "0"   -> "RELOADING" (red #FF4444)
    neither                       -> "IDLE"      (muted)
    both active                   -> "RELOADING" (one state at a time)
  STATUS always stays EXPOSED / COVERED; ADS and RELOADING never replace it.

  Stat layouts:
    "fust"  (default) -> Visible, Status / Player State / Weapon
    "vault"           -> Visible, Cheater, Manipulated, Money (exact HTML stats)
    local ui = getgenv().VaultUI
    ui.SetStatsMode("vault") / ui.SetStatsMode("fust")

  Manual API (call SetBridge(false) first if Fust's Target Info is running):
    local ui = getgenv().VaultUI
    ui.SetBridge(false)
    ui.Update({
      name = "F53erq", handle = "@F53erq", distance = 1064,
      weapon = "Wooden Spear", visible = true,   -- STATUS: EXPOSED / COVERED
      ads = false, reloading = false,            -- PLAYER STATE (character attrs)
      health = 100, maxHealth = 100,
      armor = 0, maxArmor = 100,                 -- second bar (HTML field)
      cheater = false, manipulated = true, money = 0,
      avatar = "https://...png",                 -- URL, rbxthumb://, raw PNG bytes, or false
    })
    ui.Target.health = 40; ui.Render()
    ui.Hide() / ui.Show() / ui.Toggle()
    ui.Center()
    ui.SetScale(1.0) / ui.SetScale(nil)          -- custom / compact auto
    ui.SetStatsMode("fust") / ui.SetStatsMode("vault")
    ui.SetBridge(true) / ui.SetBridge(false)
    ui.Unload()                                  -- restores old HUD, removes objects

  Drag only from the title bar (the top strip with the grip dots), with mouse
  or touch. Position is remembered in vault_target_ui_pos.txt (normalized,
  survives resolution changes). Re-executing unloads the previous copy first.

  Auto scale is compact (~0.82x at 1440p height; shrinks on smaller screens).
  While a real headshot is loading the tile stays dark - the embedded HTML
  placeholder is never flashed, and is only used when no avatar is requested
  (manual API default / avatar = false).
]]

local ENV = getgenv and getgenv() or _G
do
  local prev = rawget(ENV, "VaultUI")
  if type(prev) == "table" and type(prev.Unload) == "function" then
    pcall(prev.Unload)
  end
end

if type(Drawing) ~= "table" or type(Drawing.new) ~= "function" then
  error("[VaultUI] Drawing library not found. Execute this in Lynx.", 0)
end

local UIS = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local coreGui = nil
pcall(function() coreGui = game:GetService("CoreGui") end)

local V2 = Vector2.new
local RGB = Color3.fromRGB
local floor = math.floor

local PANEL_W, PANEL_H = 478, 227
local TITLE_HIT_H = 34
local FONT = (Drawing.Fonts and Drawing.Fonts.Montserrat) or 4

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

local CONFIG = {
  statsMode = "fust",                    -- "fust" or "vault"
  bridge = true,                         -- mirror CoreGui.VaultTargetInfo
  hideNativeHud = true,                  -- hide Fust's ScreenGui panel while bridged
  positionFile = "vault_target_ui_pos.txt", -- set false to disable saved position
}

local AVATAR_CACHE = rawget(ENV, "__VaultTargetAvatarCacheV3")
if type(AVATAR_CACHE) ~= "table" then
  AVATAR_CACHE = {}
  rawset(ENV, "__VaultTargetAvatarCacheV3", AVATAR_CACHE)
end
local AVATAR_PENDING = "pending://"

local C = {
  panel = RGB(24, 24, 24),
  frameOuter = RGB(73, 73, 73),
  frameInner = RGB(63, 63, 63),
  card = RGB(28, 28, 28),
  cardEdge = RGB(75, 75, 75),
  redBorder = RGB(224, 32, 32),
  redAccent = RGB(242, 34, 34),
  textStrong = RGB(222, 222, 222),
  green = RGB(61, 220, 61),
  red = RGB(255, 61, 56),
  barEdge = RGB(77, 77, 77),
  barTrack = RGB(17, 17, 17),
  barText = RGB(212, 212, 212),
  titleText = RGB(201, 201, 201),
  nameText = RGB(198, 198, 198),
  distText = RGB(192, 192, 192),
  barDarkHealth = RGB(6, 25, 6),
  barDarkArmor = RGB(7, 19, 31),
  gripDot = RGB(214, 214, 214),
}

local HEALTH_BANDS = {
  { offset = 0,  h = 5, color = RGB(39, 193, 39) },  -- #27c127
  { offset = 5,  h = 6, color = RGB(24, 172, 24) },  -- #18ac18
  { offset = 11, h = 4, color = RGB(16, 143, 16) },  -- #108f10
  { offset = 0,  h = 1, color = RGB(87, 207, 87) },  -- 22% white inset highlight
}
local ARMOR_BANDS = {
  { offset = 0,  h = 5, color = RGB(50, 137, 204) }, -- #3289cc
  { offset = 5,  h = 6, color = RGB(31, 110, 178) }, -- #1f6eb2
  { offset = 11, h = 4, color = RGB(20, 83, 140) },  -- #14538c
  { offset = 0,  h = 1, color = RGB(95, 163, 215) }, -- 22% white inset highlight
}

local TITLEBAR_MODES = {
  [0] = { top = RGB(30, 30, 30), bottom = RGB(25, 25, 25), grip = 0.32 },
  [1] = { top = RGB(34, 34, 34), bottom = RGB(27, 27, 27), grip = 0.72 },
  [2] = { top = RGB(36, 36, 36), bottom = RGB(28, 28, 28), grip = 0.95 },
}

local DEFAULTS = {
  title = "0:0",
  name = "pradawave",
  handle = "@AdrianBonnieBlue",
  distance = 76,
  visible = true,
  status = "EXPOSED",
  weapon = "None",
  ads = false,
  reloading = false,
  cheater = false,
  manipulated = true,
  money = 0,
  health = 100,
  maxHealth = 100,
  armor = 0,
  maxArmor = 100,
  avatar = nil,
}
local TARGET_KEYS = {
  "title", "name", "handle", "distance", "visible", "status", "weapon",
  "ads", "reloading", "cheater", "manipulated", "money", "health",
  "maxHealth", "armor", "maxArmor", "avatar",
}

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function round(v)
  return floor(v + 0.5)
end

local function toFinite(v)
  local n = tonumber(v)
  if n == nil or n ~= n or n == math.huge or n == -math.huge then return nil end
  return n
end

local function numberOr(v, fallback)
  local n = toFinite(v)
  if n == nil then return fallback end
  return n
end

local function trim(s)
  return (tostring(s):match("^%s*(.-)%s*$"))
end

local function mixColor(a, b, t)
  t = clamp(t, 0, 1)
  local ar, ag, ab = floor(a.R * 255 + 0.5), floor(a.G * 255 + 0.5), floor(a.B * 255 + 0.5)
  local br, bg, bb = floor(b.R * 255 + 0.5), floor(b.G * 255 + 0.5), floor(b.B * 255 + 0.5)
  return RGB(floor(ar + (br - ar) * t + 0.5), floor(ag + (bg - ag) * t + 0.5), floor(ab + (bb - ab) * t + 0.5))
end

-- Default avatar tile: the same inline SVG artwork as vault-ui.html, rasterized
-- once to a 200x184 PNG and embedded so the UI has no external file dependency.
local AVATAR_B64 = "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"
local avatarFallbackCache = nil

local function decodeBase64(s)
  local dec = {}
  local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  for i = 1, 64 do dec[alphabet:byte(i)] = i - 1 end
  local out = {}
  local n = #s
  local i = 1
  while i <= n do
    local a, b, c, d = s:byte(i, i + 3)
    local v1, v2 = dec[a], dec[b]
    if not v1 or not v2 then break end
    local v3 = c and dec[c] or 0
    local v4 = d and dec[d] or 0
    local x = v1 * 262144 + v2 * 4096 + v3 * 64 + v4
    out[#out + 1] = string.char(floor(x / 65536), floor(x / 256) % 256, x % 256)
    i = i + 4
  end
  local pad = 0
  if s:sub(-1) == "=" then pad = pad + 1 end
  if s:sub(-2, -2) == "=" then pad = pad + 1 end
  local bytes = table.concat(out)
  if pad > 0 then bytes = bytes:sub(1, #bytes - pad) end
  return bytes
end

local function avatarBytes()
  if not avatarFallbackCache then avatarFallbackCache = decodeBase64(AVATAR_B64) end
  return avatarFallbackCache
end

-- Shared state -----------------------------------------------------------------

local state = { visible = true, scale = 1, hover = false, dragging = false }
local panel = { x = 0, y = 0 }
local customScale = nil
local titleMode = -1
local unloaded = false

local bridge = {
  enabled = CONFIG.bridge ~= false,
  sawGui = false,
  ownsVisibility = false,
  active = false,
  gui = nil,
  panel = nil,
  hiddenPanel = nil,
  hiddenVisible = true,
}

local function panelVisible()
  if not state.visible then return false end
  if bridge.ownsVisibility then return bridge.active end
  return true
end

local renderTarget -- forward declaration (assigned after the drawing objects exist)

-- Drawing registry -------------------------------------------------------------

local objects, placements, textRecs = {}, {}, {}
local zCounter = 0

local function nextZ()
  zCounter = zCounter + 1
  return zCounter
end

local function reg(obj, rec)
  rec.obj = obj
  if rec.active == nil then rec.active = true end
  objects[#objects + 1] = obj
  placements[#placements + 1] = rec
  if rec.kind == "text" then textRecs[#textRecs + 1] = rec end
  return rec
end

local function rect(lx, ly, w, h, color, alpha)
  local obj = Drawing.new("Square")
  obj.Filled = true
  obj.Color = color
  obj.Transparency = alpha or 1
  obj.ZIndex = nextZ()
  obj.Visible = false
  return reg(obj, { kind = "rect", lx = lx, ly = ly, w = w, h = h })
end

local function circle(cx, cy, r, color)
  local obj = Drawing.new("Circle")
  obj.Filled = true
  obj.Color = color
  obj.Radius = r
  obj.Transparency = 1
  obj.ZIndex = nextZ()
  obj.Visible = false
  return reg(obj, { kind = "circle", cx = cx, cy = cy, r = r })
end

local function text(str, lx, ly, size, color, align)
  local obj = Drawing.new("Text")
  obj.Text = str
  obj.Size = size * state.scale
  obj.Color = color
  obj.Font = FONT
  obj.Center = false
  obj.Outline = false
  obj.Transparency = 1
  obj.ZIndex = nextZ()
  obj.Visible = false
  return reg(obj, { kind = "text", lx = lx, ly = ly, size = size, align = align or "left" })
end

local function image(lx, ly, w, h)
  local okNew, obj = pcall(Drawing.new, "Image")
  if not okNew or not obj then return nil end
  local okSet = pcall(function()
    obj.Data = avatarBytes()
    obj.Position = V2(0, 0)
    obj.Size = V2(w, h)
    obj.Rounding = 0
    obj.Transparency = 1
    obj.ZIndex = nextZ()
    obj.Visible = false
  end)
  if not okSet then
    pcall(function() obj:Remove() end)
    return nil
  end
  return reg(obj, { kind = "image", lx = lx, ly = ly, w = w, h = h })
end

-- Placement --------------------------------------------------------------------

local function place(rec)
  local obj = rec.obj
  local px, py, s = panel.x, panel.y, state.scale
  local k = rec.kind

  if k == "rect" then
    obj.Position = V2(px + rec.lx * s, py + rec.ly * s)
    obj.Size = V2(rec.w * s, rec.h * s)
  elseif k == "circle" then
    obj.Position = V2(px + rec.cx * s, py + rec.cy * s)
    obj.Radius = math.max(0.75, rec.r * s)
  elseif k == "text" then
    local w = obj.TextBounds.X
    local x = px + rec.lx * s
    if rec.align == "center" then
      x = x - w * 0.5
    elseif rec.align == "right" then
      x = x - w
    end
    obj.Position = V2(x, py + rec.ly * s)
  elseif k == "image" then
    obj.Position = V2(px + rec.lx * s, py + rec.ly * s)
    obj.Size = V2(rec.w * s, rec.h * s)
  end
end

local function layoutAll()
  for i = 1, #placements do
    local rec = placements[i]
    if rec.active then place(rec) end
  end
end

local function syncVisibility()
  local vis = panelVisible()
  for i = 1, #placements do
    local rec = placements[i]
    rec.obj.Visible = vis and rec.active == true
  end
end

-- Target state -----------------------------------------------------------------

local target = {}
for i = 1, #TARGET_KEYS do target[TARGET_KEYS[i]] = DEFAULTS[TARGET_KEYS[i]] end

local function sanitize(src, base)
  src = type(src) == "table" and src or {}
  base = base or DEFAULTS
  local out = {}

  if type(src.title) == "string" then
    out.title = src.title:sub(1, 8)
  elseif type(src.title) == "number" then
    out.title = tostring(src.title):sub(1, 8)
  else
    out.title = base.title
  end

  out.name = type(src.name) == "string" and src.name:sub(1, 20) or base.name
  out.handle = type(src.handle) == "string" and src.handle:sub(1, 21) or base.handle
  out.distance = round(clamp(numberOr(src.distance, base.distance), 0, 100000))

  if type(src.visible) == "boolean" then
    out.visible = src.visible
  else
    out.visible = base.visible
  end
  if type(src.status) == "string" and trim(src.status) ~= "" then
    out.status = trim(src.status):upper():sub(1, 12)
  else
    out.status = out.visible and "EXPOSED" or "COVERED"
  end
  if type(src.weapon) == "string" and trim(src.weapon) ~= "" then
    out.weapon = trim(src.weapon):sub(1, 40)
  else
    local w = base.weapon
    out.weapon = (type(w) == "string" and trim(w) ~= "") and trim(w) or "None"
  end

  if type(src.ads) == "boolean" then out.ads = src.ads else out.ads = base.ads == true end
  if type(src.reloading) == "boolean" then out.reloading = src.reloading else out.reloading = base.reloading == true end

  for _, key in ipairs({ "cheater", "manipulated" }) do
    if type(src[key]) == "boolean" then
      out[key] = src[key]
    else
      out[key] = base[key]
    end
  end

  out.money = round(clamp(numberOr(src.money, base.money), 0, 999999))
  out.maxHealth = round(clamp(numberOr(src.maxHealth, base.maxHealth), 1, 9999))
  out.health = round(clamp(numberOr(src.health, base.health), 0, out.maxHealth))
  out.maxArmor = round(clamp(numberOr(src.maxArmor, base.maxArmor), 1, 9999))
  out.armor = round(clamp(numberOr(src.armor, base.armor), 0, out.maxArmor))

  if type(src.avatar) == "string" and src.avatar ~= "" then
    out.avatar = src.avatar
  else
    out.avatar = nil
  end
  return out
end

local function applySanitized(src, base)
  local clean = sanitize(src, base)
  for i = 1, #TARGET_KEYS do
    local key = TARGET_KEYS[i]
    target[key] = clean[key]
  end
end

local function targetHeading()
  local name = trim(target.name)
  local handle = trim(target.handle):gsub("^@+", "")
  if name ~= "" and handle ~= "" then
    return name .. " (@" .. handle .. ")"
  elseif name ~= "" then
    return name
  elseif handle ~= "" then
    return "@" .. handle
  end
  return "unnamed"
end

local function pluralStuds(n)
  return tostring(n) .. (math.abs(n) == 1 and " stud" or " studs")
end

-- Panel construction -----------------------------------------------------------
-- Every coordinate below is in design pixels (the 478x227 layout measured from
-- vault-ui.html). place() applies panel.x/panel.y and state.scale.

-- Clean panel body. No fake drop shadow: Drawing has no blur, so stacked
-- translucent squares read as a ghost outline behind the panel.
rect(0, 0, PANEL_W, PANEL_H, C.panel)

local titleStrips = {}
local STRIP_Y = { 2, 6, 10, 14, 18, 22, 26, 30 }
local STRIP_H = { 4, 4, 4, 4, 4, 4, 4, 3 }
for i = 1, 8 do
  titleStrips[i] = rect(2, STRIP_Y[i], 474, STRIP_H[i], TITLEBAR_MODES[0].top)
end
rect(2, 33, 474, 1, RGB(13, 13, 13))

-- Body, nested frames and card.
rect(2, 34, 474, 191, RGB(27, 27, 27))
rect(9, 37, 460, 180, RGB(6, 6, 6))
rect(10, 38, 458, 178, C.frameOuter)
rect(11, 39, 456, 176, RGB(17, 17, 17))
rect(15, 43, 448, 168, C.frameInner)
rect(16, 44, 446, 166, RGB(10, 10, 10))
rect(17, 45, 444, 164, RGB(21, 21, 21))
rect(26, 54, 426, 146, C.cardEdge)
rect(27, 55, 424, 144, RGB(17, 17, 17))
rect(28, 56, 422, 142, C.card)
rect(29, 58, 420, 2, C.redAccent)

-- 2px red outer border.
rect(0, 0, PANEL_W, 2, C.redBorder)
rect(0, PANEL_H - 2, PANEL_W, 2, C.redBorder)
rect(0, 2, 2, PANEL_H - 4, C.redBorder)
rect(PANEL_W - 2, 2, 2, PANEL_H - 4, C.redBorder)

-- Title-bar grip dots (3 x 2).
local gripDots = {}
for row = 0, 1 do
  for col = 0, 2 do
    gripDots[#gripDots + 1] = circle(455.5 + col * 5, 16.5 + row * 4, 1.15, C.gripDot)
  end
end

-- Avatar tile: a 2px frame. A 1px frame loses its right/bottom edge when the
-- compact scale turns it into a sub-pixel strip, so the thicker frame keeps
-- all four sides visibly outlined at every scale.
rect(37, 93, 100, 92, RGB(78, 78, 83))
rect(39, 95, 96, 88, RGB(5, 5, 6))
local avatarRec = image(39, 95, 96, 88)

if not avatarRec then
  -- Minimal vector stand-in, used only if Drawing Image cannot be created.
  rect(39, 95, 96, 88, RGB(18, 18, 19))
  rect(70, 160, 34, 23, RGB(46, 147, 234))
  rect(42, 158, 27, 25, RGB(30, 31, 35))
  rect(105, 158, 28, 25, RGB(24, 24, 28))
  rect(66, 126, 42, 22, RGB(230, 231, 234))
  circle(70, 126, 21, RGB(230, 231, 234))
  circle(104, 126, 21, RGB(230, 231, 234))
  circle(70, 116, 15, RGB(160, 90, 28))
  circle(87, 111, 18, RGB(189, 109, 38))
  circle(104, 118, 14, RGB(160, 90, 28))
  rect(70, 111, 35, 17, RGB(189, 109, 38))
  circle(79, 132, 2.7, RGB(19, 19, 22))
  circle(95, 132, 2.7, RGB(19, 19, 22))
end

-- Status bars (track, gradient bands, centered label).
local function buildBar(innerX, innerY, bandDefs)
  rect(innerX - 1, innerY - 1, 293, 17, C.barEdge)
  rect(innerX, innerY, 291, 15, C.barTrack)

  local bands = {}
  for i = 1, #bandDefs do
    local def = bandDefs[i]
    local rec = rect(innerX, innerY + def.offset, 1, def.h, def.color)
    rec.isFill = true
    rec.active = false
    bands[i] = rec
  end

  local label = text("", innerX + 145.5, innerY + 1.25, 12.5, C.barText, "center")

  -- Glyph-sized copies used only while the fill edge cuts through the label,
  -- so each character takes the color of whatever is behind it.
  local chars = {}
  for i = 1, 10 do
    local rec = text("0", innerX, innerY + 1.25, 12.5, C.barText, "left")
    rec.active = false
    chars[i] = rec
  end

  return { innerX = innerX, innerY = innerY, bands = bands, label = label, chars = chars }
end

local barHealth = buildBar(149, 149, HEALTH_BANDS)
local barArmor = buildBar(149, 173, ARMOR_BANDS)

-- Text layer (created after the shapes so it always draws above them).
local titleRec = text("Vault | 0:0", 10, 12.3, 12.5, C.titleText, "left")
local nameRec = text("", 37, 68, 13, C.nameText, "left")
local distRec = text("", 441, 69, 12.5, C.distText, "right")

-- Stat slots: a small muted uppercase caption followed by a larger tone-colored
-- value. Both use a plain ESP-style text outline; nothing is boxed or highlighted.
-- Fust mode uses three rows: VISIBLE | STATUS on the first row (columns 152..250
-- and 258..442), PLAYER STATE on the second and WEAPON on the third. Vault mode
-- keeps the HTML prototype 2x2 grid with its original column at 303.5.
local STAT_FUST_X = { 152, 258, 152, 152 }
local STAT_FUST_Y = { 90, 90, 110, 130 }
local STAT_FUST_END_X = { 250, 442, 442, 442 }
local STAT_VAULT_X = { 152, 303.5, 152, 303.5 }
local STAT_VAULT_Y = { 96, 96, 122, 122 }
local STAT_VAULT_END_X = { 290, 442, 290, 442 }
local STAT_LABEL_SIZE = 11
local STAT_VALUE_SIZE = 13.5
local STAT_LABEL_MIN = 9
local STAT_LABEL_GAP = 7
local STAT_BASELINE = 0.8 -- baseline offset as a fraction of text size

local function setTextOutline(obj, color, opacity)
  pcall(function() obj.Outline = true end)
  pcall(function() obj.Outlined = true end)
  pcall(function() obj.OutlineColor = color end)
  pcall(function() obj.OutlineOpacity = opacity end)
end

local STAT_TONES = {
  good = { text = RGB(122, 241, 126) },
  bad = { text = RGB(255, 116, 110) },
  neutral = { text = RGB(238, 238, 242) },
  muted = { text = RGB(186, 191, 200) },
  ads = { text = RGB(255, 107, 53) },       -- #FF6B35, inventory viewer ADS
  reloading = { text = RGB(255, 68, 68) },  -- #FF4444, inventory viewer RELOADING
}
local STAT_LABEL_COLOR = RGB(150, 156, 166)
local STAT_OUTLINE = RGB(0, 0, 0)

local STAT_LABELS, STAT_VALUES = {}, {}
for i = 1, 4 do
  local rowY = STAT_FUST_Y[i]
  local lab = text("", STAT_FUST_X[i], rowY + (STAT_VALUE_SIZE - STAT_LABEL_SIZE) * STAT_BASELINE, STAT_LABEL_SIZE, STAT_LABEL_COLOR, "left")
  setTextOutline(lab.obj, STAT_OUTLINE, 1)
  lab.active = false
  STAT_LABELS[i] = lab
  local val = text("", STAT_FUST_X[i], rowY, STAT_VALUE_SIZE, C.textStrong, "left")
  setTextOutline(val.obj, STAT_OUTLINE, 1)
  val.active = false
  STAT_VALUES[i] = val
end

local function applyScale()
  for i = 1, #textRecs do
    local rec = textRecs[i]
    rec.obj.Size = rec.size * state.scale
  end
end

-- Rendering --------------------------------------------------------------------

local ELLIPSIS = utf8.char(0x2026)

local function fitText(obj, value, maxWidth)
  if maxWidth <= 0 then
    obj.Text = ""
    return ""
  end
  obj.Text = value
  if obj.TextBounds.X <= maxWidth then return value end

  local count = utf8.len(value) or #value
  while count > 0 do
    count = count - 1
    local cut = utf8.offset(value, count + 1) or (count + 1)
    local candidate = value:sub(1, cut - 1) .. ELLIPSIS
    obj.Text = candidate
    if obj.TextBounds.X <= maxWidth then return candidate end
  end
  obj.Text = ELLIPSIS
  return ELLIPSIS
end

local function renderBar(bar, value, maxValue, labelDark)
  local cap = maxValue > 0 and maxValue or 1
  local cur = clamp(value, 0, cap)
  local frac = cur / cap
  local fillW = 291 * frac
  local on = fillW > 0.01
  local vis = panelVisible()

  for i = 1, #bar.bands do
    local rec = bar.bands[i]
    rec.active = on
    if on then
      rec.w = fillW
      place(rec)
    end
    rec.obj.Visible = vis and on
  end

  local label = bar.label
  local labelText = round(cur) .. "/" .. round(cap)
  local s = state.scale
  label.obj.Text = labelText

  -- When the fill edge sits inside the label, Drawing cannot clip text, so each
  -- glyph is drawn on its own and colored by which side of the edge it is on.
  local labelW = label.obj.TextBounds.X / s
  local labelLeft = 145.5 - labelW * 0.5
  local labelRight = 145.5 + labelW * 0.5
  local split = fillW > labelLeft and fillW < labelRight

  if split then
    label.active = false
    label.obj.Visible = false

    local widths, total = {}, 0
    for i = 1, #bar.chars do
      local rec = bar.chars[i]
      local ch = labelText:sub(i, i)
      if ch ~= "" then
        rec.obj.Text = ch
        local w = rec.obj.TextBounds.X / s
        widths[i] = w
        total = total + w
      end
    end

    local cursor = bar.innerX + (291 - total) * 0.5
    local edge = bar.innerX + fillW
    for i = 1, #bar.chars do
      local rec = bar.chars[i]
      local w = widths[i]
      if w then
        rec.lx = cursor
        rec.active = true
        rec.obj.Color = (cursor + w * 0.5 <= edge) and labelDark or C.barText
        place(rec)
        rec.obj.Visible = vis
        cursor = cursor + w
      else
        rec.active = false
        rec.obj.Visible = false
      end
    end
  else
    label.active = true
    label.obj.Color = fillW >= 145.5 and labelDark or C.barText
    place(label)
    label.obj.Visible = vis
    for i = 1, #bar.chars do
      local rec = bar.chars[i]
      rec.active = false
      rec.obj.Visible = false
    end
  end
end

local function boolTone(v)
  return v and "good" or "bad"
end

local function boolText(v)
  return v and "TRUE" or "FALSE"
end

local function weaponTone(weapon)
  return trim(weapon):lower() == "none" and "muted" or "neutral"
end

local function setStatCell(i, label, value, tone, x, maxX, rowY)
  local lab, val = STAT_LABELS[i], STAT_VALUES[i]
  local style = STAT_TONES[tone] or STAT_TONES.neutral
  local s = state.scale
  local cellW = math.max(24, maxX - x)

  -- Measure both strings at their nominal sizes first.
  lab.obj.Text = label
  lab.obj.Size = STAT_LABEL_SIZE * s
  val.obj.Text = value
  val.obj.Size = STAT_VALUE_SIZE * s
  local labelW = lab.obj.TextBounds.X / s
  local valueW = val.obj.TextBounds.X / s

  -- If the pair cannot fit the cell (e.g. MANIPULATED FALSE in the narrow
  -- vault-mode column), shrink the caption a little before truncating anything.
  local maxLabelW = cellW - STAT_LABEL_GAP - valueW
  local labelSize = STAT_LABEL_SIZE
  if labelW > maxLabelW and labelW > 0 then
    labelSize = math.max(STAT_LABEL_MIN, STAT_LABEL_SIZE * maxLabelW / labelW)
    lab.obj.Size = labelSize * s
    labelW = lab.obj.TextBounds.X / s
  end

  lab.active = true
  lab.lx = x
  lab.ly = rowY + (STAT_VALUE_SIZE - labelSize) * STAT_BASELINE
  lab.obj.Color = STAT_LABEL_COLOR
  place(lab)

  val.active = true
  val.lx = x + labelW + STAT_LABEL_GAP
  val.ly = rowY
  local maxValueW = maxX - val.lx
  fitText(val.obj, value, maxValueW * s + 0.001)
  val.obj.Color = style.text
  place(val)

  local vis = panelVisible()
  lab.obj.Visible = vis
  val.obj.Visible = vis
end

-- PLAYER STATE shows a single combat state (never a combined "ADS / RELOADING"
-- string). RELOADING takes precedence if both attributes happen to be active.
local function playerState()
  if target.reloading then
    return "RELOADING", "reloading"
  elseif target.ads then
    return "ADS", "ads"
  end
  return "IDLE", "muted"
end

local function renderStats()
  if CONFIG.statsMode == "vault" then
    -- HTML prototype 2x2 fields.
    setStatCell(1, "VISIBLE", boolText(target.visible), boolTone(target.visible), STAT_VAULT_X[1], STAT_VAULT_END_X[1], STAT_VAULT_Y[1])
    setStatCell(2, "CHEATER", boolText(target.cheater), boolTone(target.cheater), STAT_VAULT_X[2], STAT_VAULT_END_X[2], STAT_VAULT_Y[2])
    setStatCell(3, "MANIPULATED", boolText(target.manipulated), boolTone(target.manipulated), STAT_VAULT_X[3], STAT_VAULT_END_X[3], STAT_VAULT_Y[3])
    setStatCell(4, "MONEY", "$" .. tostring(target.money), "bad", STAT_VAULT_X[4], STAT_VAULT_END_X[4], STAT_VAULT_Y[4])
  else
    -- Fust target fields: VISIBLE and STATUS (always EXPOSED / COVERED) share
    -- the first row; PLAYER STATE (ADS, RELOADING or IDLE) and WEAPON each get
    -- a full-width row below. Combat hooks never replace STATUS.
    local stateValue, stateTone = playerState()
    setStatCell(1, "VISIBLE", boolText(target.visible), boolTone(target.visible), STAT_FUST_X[1], STAT_FUST_END_X[1], STAT_FUST_Y[1])
    setStatCell(2, "STATUS", target.status, boolTone(target.visible), STAT_FUST_X[2], STAT_FUST_END_X[2], STAT_FUST_Y[2])
    setStatCell(3, "PLAYER STATE", stateValue, stateTone, STAT_FUST_X[3], STAT_FUST_END_X[3], STAT_FUST_Y[3])
    setStatCell(4, "WEAPON", target.weapon, weaponTone(target.weapon), STAT_FUST_X[4], STAT_FUST_END_X[4], STAT_FUST_Y[4])
  end
end

-- Avatar loading (real Fust headshot / rbxthumb / URL / raw PNG / fallback) ----

local avatarState = { key = nil, mode = nil, pending = {}, failures = {} }

local function setAvatarGeometry(real)
  if not avatarRec then return end
  if real then
    avatarRec.lx, avatarRec.ly, avatarRec.w, avatarRec.h = 43, 95, 88, 88
  else
    avatarRec.lx, avatarRec.ly, avatarRec.w, avatarRec.h = 39, 95, 96, 88
  end
  place(avatarRec)
end

local function isImageBytes(value)
  if type(value) ~= "string" or #value <= 24 then return false end
  return value:sub(1, 4) == "\137PNG" or value:sub(1, 3) == "\255\216\255"
end

-- Hides the tile without drawing any placeholder. active = false also keeps
-- syncVisibility() (which force-syncs every registered placement) from bringing
-- the image back while a real headshot is still resolving.
local function hideAvatar()
  if not avatarRec then return end
  avatarState.key = nil
  avatarState.mode = nil
  avatarRec.active = false
  avatarRec.obj.Visible = false
end

local function applyAvatarBytes(key, bytes, real)
  if not avatarRec or not isImageBytes(bytes) then return false end
  if avatarState.key == key and avatarState.mode == "data" and avatarRec.active then
    avatarRec.obj.Visible = panelVisible()
    return true
  end
  local ok = pcall(function() avatarRec.obj.Data = bytes end)
  if not ok then return false end
  avatarState.key = key
  avatarState.mode = "data"
  avatarRec.active = true
  setAvatarGeometry(real)
  avatarRec.obj.Visible = panelVisible()
  return true
end

local function applyAvatarUri(key, url)
  if not avatarRec or type(url) ~= "string" or url == "" then return false end
  if avatarState.key == key and avatarState.mode == "uri" and avatarRec.active then
    avatarRec.obj.Visible = panelVisible()
    return true
  end
  local ok = pcall(function() avatarRec.obj.Uri = url end)
  if not ok then return false end
  avatarState.key = key
  avatarState.mode = "uri"
  avatarRec.active = true
  setAvatarGeometry(true)
  avatarRec.obj.Visible = panelVisible()
  return true
end

local function showDefaultAvatar()
  if not avatarRec then return end
  if avatarState.key == "default" and avatarState.mode == "data" and avatarRec.active then
    avatarRec.obj.Visible = panelVisible()
    return
  end
  local ok = pcall(function() avatarRec.obj.Data = avatarBytes() end)
  if not ok then
    hideAvatar()
    return
  end
  avatarState.key = "default"
  avatarState.mode = "data"
  avatarRec.active = true
  setAvatarGeometry(false)
  avatarRec.obj.Visible = panelVisible()
end

local function httpGetBody(url, nocache)
  local ok, body = pcall(function() return game:HttpGet(url, nocache) end)
  if ok and type(body) == "string" and body ~= "" then return body end
  if nocache then
    ok, body = pcall(function() return game:HttpGet(url) end)
    if ok and type(body) == "string" and body ~= "" then return body end
  end
  if type(httpget) == "function" then
    ok, body = pcall(function() return httpget(url, nocache) end)
    if ok and type(body) == "string" and body ~= "" then return body end
    if nocache then
      ok, body = pcall(function() return httpget(url) end)
      if ok and type(body) == "string" and body ~= "" then return body end
    end
  end
  return nil
end

-- Fust gets the original HUD icon from Players:GetUserThumbnailAsync, which
-- returns an rbxthumb://type=AvatarHeadShot&id=<UserId>... content URL.
-- Drawing cannot load rbxthumb directly, so look up the public CDN PNG URL for
-- that UserId through Roblox's thumbnail endpoint. Pending headshots (new or
-- uncached avatars) are polled for a couple of seconds before giving up.
local THUMB_RETRY_WAITS = { 0.25, 0.5, 0.75, 1, 1.25 }

local function decodeImageUrl(body)
  local imageUrl = body:match('"imageUrl"%s*:%s*"([^"]+)"')
  if imageUrl and imageUrl ~= "" and imageUrl ~= "null" then
    return (imageUrl:gsub("\\/", "/"))
  end
  return nil
end

local function resolveThumbUrl(thumbUrl)
  local userId = thumbUrl:match("[?&]id=(%d+)")
  if not userId then return nil end
  local api = "https://thumbnails.roblox.com/v1/users/avatar-headshot?userIds="
    .. userId .. "&size=100x100&format=Png&isCircular=false"
  for attempt = 1, #THUMB_RETRY_WAITS + 1 do
    local body = httpGetBody(api, true)
    if body then
      local imageUrl = decodeImageUrl(body)
      if imageUrl then return imageUrl end
      -- Only a Pending thumbnail is worth polling; any other body without an
      -- imageUrl is a hard answer (blocked/unknown user), so stop early.
      if not body:find('"state"%s*:%s*"Pending"') then break end
    end
    local waitFor = THUMB_RETRY_WAITS[attempt]
    if not waitFor then break end
    task.wait(waitFor)
  end
  return nil
end

local function resolveAvatarUrl(value)
  if type(value) ~= "string" then return nil end
  if value:match("^https?://") then return value end
  if value:sub(1, 11) == "rbxthumb://" then return resolveThumbUrl(value) end
  return nil
end

local function fetchRemoteAvatarBytes(url)
  local ok, body = pcall(function() return game:HttpGet(url) end)
  if ok and isImageBytes(body) then return body end
  if type(httpget) == "function" then
    ok, body = pcall(function() return httpget(url) end)
    if ok and isImageBytes(body) then return body end
  end
  return nil
end

local function loadAvatarEntry(value)
  local url = resolveAvatarUrl(value)
  if not url then return nil end
  local bytes = fetchRemoteAvatarBytes(url)
  return { url = url, bytes = bytes or false }
end

local function cacheAvatar(value, entry)
  local count = 0
  for _ in pairs(AVATAR_CACHE) do count = count + 1 end
  if count >= 48 then
    for k in pairs(AVATAR_CACHE) do AVATAR_CACHE[k] = nil end
  end
  AVATAR_CACHE[value] = entry
end

local function showCachedAvatar(value, entry)
  if type(entry) ~= "table" then return false end
  if type(entry.bytes) == "string" and isImageBytes(entry.bytes) then
    if applyAvatarBytes(value, entry.bytes, true) then return true end
  end
  if type(entry.url) == "string" and entry.url ~= "" then
    if applyAvatarUri(value, entry.url) then return true end
  end
  return false
end

-- Failures are not cached forever: the tile stays dark and retries with
-- exponential backoff (0.4s, 0.8s, 1.6s ... capped at 15s) while the target
-- stays on screen, so a throttled request or slow thumbnail still recovers.
local function noteAvatarFailure(value)
  local count = 0
  for _ in pairs(avatarState.failures) do count = count + 1 end
  if count >= 64 then
    for k in pairs(avatarState.failures) do avatarState.failures[k] = nil end
  end
  local prev = avatarState.failures[value]
  local attempts = (prev and prev.attempts or 0) + 1
  local delay = math.min(0.4 * (2 ^ math.min(attempts - 1, 6)), 15)
  avatarState.failures[value] = { attempts = attempts, nextAt = os.clock() + delay }
end

local function isRealAvatarSource(value)
  return type(value) == "string"
    and (value:match("^https?://") ~= nil or value:sub(1, 11) == "rbxthumb://")
end

local function requestAvatar(value)
  if not avatarRec then return end
  if value == AVATAR_PENDING then
    hideAvatar()
    return
  end
  if type(value) ~= "string" or value == "" or value == "default" then
    showDefaultAvatar()
    return
  end
  if isImageBytes(value) then
    if not applyAvatarBytes(value, value, true) then hideAvatar() end
    return
  end
  if not isRealAvatarSource(value) then
    showDefaultAvatar()
    return
  end

  if avatarState.key == value and avatarRec.active then
    avatarRec.obj.Visible = panelVisible()
    return
  end

  local cached = AVATAR_CACHE[value]
  if cached ~= nil then
    if cached ~= false and showCachedAvatar(value, cached) then
      avatarState.failures[value] = nil
      return
    end
    AVATAR_CACHE[value] = nil
  end

  local failure = avatarState.failures[value]
  if failure and os.clock() < failure.nextAt then
    hideAvatar()
    return
  end

  -- While a real headshot resolves, keep the dark tile empty: never flash the
  -- embedded placeholder and never leave the previous target's face behind.
  hideAvatar()
  if avatarState.pending[value] then return end
  avatarState.pending[value] = true
  task.spawn(function()
    local entry = loadAvatarEntry(value)
    avatarState.pending[value] = nil
    if unloaded then return end

    local usable = type(entry) == "table"
      and ((type(entry.bytes) == "string" and isImageBytes(entry.bytes))
        or (type(entry.url) == "string" and entry.url ~= ""))
    if usable then
      cacheAvatar(value, entry)
      if target.avatar ~= value then return end
      avatarState.failures[value] = nil
      if not showCachedAvatar(value, entry) then
        AVATAR_CACHE[value] = nil
        hideAvatar()
        noteAvatarFailure(value)
      end
      return
    end

    noteAvatarFailure(value)
    if target.avatar == value then hideAvatar() end
  end)
end

-- Called from the poll loop: if the current target's real headshot failed or
-- could not be fetched yet, try again after the backoff instead of staying
-- blank or falling back to the placeholder.
local function retryAvatar()
  if unloaded or not avatarRec then return end
  local value = target.avatar
  if not isRealAvatarSource(value) then return end
  if avatarState.key == value and avatarRec.active then return end
  if avatarState.pending[value] then return end
  local failure = avatarState.failures[value]
  if failure and os.clock() < failure.nextAt then return end
  requestAvatar(value)
end

renderTarget = function()
  titleRec.obj.Text = "Vault | " .. tostring(target.title)
  place(titleRec)

  distRec.obj.Text = pluralStuds(target.distance)
  place(distRec)
  local maxNameW = (404 - 12) * state.scale - distRec.obj.TextBounds.X
  fitText(nameRec.obj, targetHeading(), maxNameW)
  place(nameRec)

  renderStats()
  renderBar(barHealth, target.health, target.maxHealth, C.barDarkHealth)
  renderBar(barArmor, target.armor, target.maxArmor, C.barDarkArmor)
  requestAvatar(target.avatar)
end

-- Title-bar hover / drag styling -----------------------------------------------

local function applyTitleMode(mode)
  if titleMode == mode then return end
  titleMode = mode
  local m = TITLEBAR_MODES[mode] or TITLEBAR_MODES[0]

  for i = 1, #titleStrips do
    local t = #titleStrips > 1 and (i - 1) / (#titleStrips - 1) or 0.5
    titleStrips[i].obj.Color = mixColor(m.top, m.bottom, t)
  end

  local bg = mixColor(m.top, m.bottom, 0.5)
  local dotColor = mixColor(bg, C.gripDot, m.grip)
  for i = 1, #gripDots do
    gripDots[i].obj.Color = dotColor
  end
end

local function syncTitleMode()
  applyTitleMode(state.dragging and 2 or (state.hover and 1 or 0))
end

-- Viewport, scale and position -------------------------------------------------

local function viewportSize()
  local cam = workspace.CurrentCamera
  local vp = cam and cam.ViewportSize
  if vp and vp.X > 0 and vp.Y > 0 then return vp.X, vp.Y end
  return 800, 600
end

local function fitLimit(vw, vh)
  local w = (vw - 24) / PANEL_W
  local h = (vh - 24) / PANEL_H
  return math.max(0.35, math.min(w, h))
end

-- Auto: compact. ~0.82x at 1440p height, 0.76x at 1080p and below, capped
-- at 1.1x on very tall displays; always shrinks to fit the viewport.
local function desiredScale()
  local vw, vh = viewportSize()
  local fit = fitLimit(vw, vh)
  local s
  if customScale then
    s = math.min(customScale, fit)
  else
    s = math.min(clamp(vh / 1728, 0.76, 1.1), fit)
  end
  s = clamp(s, 0.35, 4)
  return floor(s * 1000 + 0.5) / 1000
end

local function maxPosition()
  local vw, vh = viewportSize()
  return math.max(0, vw - PANEL_W * state.scale), math.max(0, vh - PANEL_H * state.scale)
end

local function clampPanel(doRound)
  local mx, my = maxPosition()
  panel.x = clamp(panel.x, 0, mx)
  panel.y = clamp(panel.y, 0, my)
  if doRound then
    panel.x = clamp(round(panel.x), 0, mx)
    panel.y = clamp(round(panel.y), 0, my)
  end
end

local function positionFile()
  local f = CONFIG.positionFile
  if type(f) == "string" and f ~= "" then return f end
  return nil
end

local function savePosition()
  local file = positionFile()
  if not file or type(writefile) ~= "function" then return end
  local mx, my = maxPosition()
  local u = mx > 0 and clamp(panel.x / mx, 0, 1) or 0.5
  local v = my > 0 and clamp(panel.y / my, 0, 1) or 0.5
  pcall(writefile, file, string.format("%.6f %.6f", u, v))
end

local function loadPosition()
  local file = positionFile()
  if not file or type(isfile) ~= "function" or type(readfile) ~= "function" then return false end
  local ok, data = pcall(function()
    if not isfile(file) then return nil end
    return readfile(file)
  end)
  if not ok or type(data) ~= "string" then return false end
  local su, sv = data:match("([%-%d%.]+)%s+([%-%d%.]+)")
  local u, v = tonumber(su), tonumber(sv)
  if not u or not v then return false end
  local mx, my = maxPosition()
  panel.x = clamp(u, 0, 1) * mx
  panel.y = clamp(v, 0, 1) * my
  return true
end

local function centerPanel(doSave)
  local mx, my = maxPosition()
  panel.x = round(mx * 0.5)
  panel.y = round(my * 0.5)
  clampPanel(true)
  layoutAll()
  if doSave then savePosition() end
end

local function setScaleInternal(newScale)
  local mx, my = maxPosition()
  local u = mx > 0 and clamp(panel.x / mx, 0, 1) or 0.5
  local v = my > 0 and clamp(panel.y / my, 0, 1) or 0.5

  state.scale = newScale
  applyScale()

  mx, my = maxPosition()
  panel.x = clamp(u * mx, 0, mx)
  panel.y = clamp(v * my, 0, my)
  clampPanel(true)
  layoutAll()
  renderTarget()
end

-- Input: drag from the title bar only (the top strip with the grip dots) -----

local MOUSE1 = Enum.UserInputType.MouseButton1
local MOUSEMOVE = Enum.UserInputType.MouseMovement
local TOUCH = Enum.UserInputType.Touch
local drag = nil

-- Drawing coordinates start at the true top-left of the screen, while the
-- Position on mouse/touch InputObjects is in GUI space with the top-bar inset
-- already subtracted. Adding the live GUI inset converts an input position to
-- the same coordinate space the panel is drawn in, so the hit box sits exactly
-- on the drawn title bar instead of being shifted down into the panel body.
local guiInset = V2(0, 0)

local function refreshInputInset()
  local ok, inset = pcall(function() return GuiService:GetGuiInset() end)
  if ok and inset and type(inset.X) == "number" and type(inset.Y) == "number" then
    guiInset = V2(inset.X, inset.Y)
  end
end
refreshInputInset()

local function inputPos(input)
  return V2(input.Position.X + guiInset.X, input.Position.Y + guiInset.Y)
end

-- Strictly the top TITLE_HIT_H design pixels of the panel. Clicks anywhere in
-- the body, avatars, stats or bars never start a drag.
local function titlebarHit(pos)
  if not panelVisible() then return false end
  local s = state.scale
  local lx = (pos.X - panel.x) / s
  local ly = (pos.Y - panel.y) / s
  return lx >= 0 and lx <= PANEL_W and ly >= 0 and ly <= TITLE_HIT_H
end

local function moveDragTo(pos)
  if not drag then return end
  local mx, my = maxPosition()
  local nx = round(clamp(drag.startX + (pos.X - drag.startMouse.X), 0, mx))
  local ny = round(clamp(drag.startY + (pos.Y - drag.startMouse.Y), 0, my))
  nx = clamp(nx, 0, mx)
  ny = clamp(ny, 0, my)
  if nx ~= panel.x or ny ~= panel.y then
    panel.x, panel.y = nx, ny
    layoutAll()
  end
end

-- gameProcessed is deliberately ignored: our Drawing overlay sits on top of the
-- game's own GUI, so clicks over it are often flagged as already processed.
local function onInputBegan(input, _gameProcessed)
  if not panelVisible() or drag then return end
  refreshInputInset()

  local pos, touch
  if input.UserInputType == MOUSE1 then
    pos = inputPos(input)
  elseif input.UserInputType == TOUCH then
    pos = inputPos(input)
    touch = input
  else
    return
  end

  if not titlebarHit(pos) then return end

  drag = { touch = touch, startMouse = pos, startX = panel.x, startY = panel.y }
  state.dragging = true
  state.hover = true
  syncTitleMode()
end

-- One coordinate source (input.Position + GUI inset) for start, movement,
-- hover and release, so the dragged panel follows the cursor 1:1 and the hover
-- highlight uses the same title-bar area as the drag hit test.
local function onInputChanged(input, _gameProcessed)
  if drag then
    if drag.touch then
      if input == drag.touch and input.UserInputType == TOUCH then
        moveDragTo(inputPos(input))
      end
    elseif input.UserInputType == MOUSEMOVE then
      moveDragTo(inputPos(input))
    end
    return
  end

  if panelVisible() and input.UserInputType == MOUSEMOVE then
    local hover = titlebarHit(inputPos(input))
    if hover ~= state.hover then
      state.hover = hover
      syncTitleMode()
    end
  end
end

local function onInputEnded(input)
  if not drag then return end
  local wasTouch = drag.touch ~= nil
  if wasTouch then
    if input ~= drag.touch then return end
  elseif input.UserInputType ~= MOUSE1 then
    return
  end

  drag = nil
  state.dragging = false
  local mx, my = maxPosition()
  panel.x = clamp(round(panel.x), 0, mx)
  panel.y = clamp(round(panel.y), 0, my)
  layoutAll()

  state.hover = (not wasTouch) and titlebarHit(inputPos(input)) or false
  syncTitleMode()
  savePosition()
end

-- Camera / resize handling -----------------------------------------------------

local connections = {}
local cameraConn = nil

local function connect(signal, fn)
  local conn = signal:Connect(fn)
  connections[#connections + 1] = conn
  return conn
end

local function onViewportChanged()
  refreshInputInset()
  local ns = desiredScale()
  if math.abs(ns - state.scale) > 0.0005 then
    setScaleInternal(ns)
  else
    clampPanel(true)
    layoutAll()
  end
end

local function bindCamera()
  refreshInputInset()
  if cameraConn then
    pcall(function() cameraConn:Disconnect() end)
    cameraConn = nil
  end
  local cam = workspace.CurrentCamera
  if cam then
    cameraConn = cam:GetPropertyChangedSignal("ViewportSize"):Connect(onViewportChanged)
  end
end

-- Fust bridge: mirror CoreGui.VaultTargetInfo into the Drawing panel ------------

local BULLET = "\226\128\162" -- U+2022: the separator Fust puts in InfoLabel
local MIDDOT = "\194\183"    -- U+00B7: fallback separator

local function stripTrailSeparators(s)
  s = trim(s)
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
  return trim(s)
end

local function parseFustInfo(info)
  info = trim(info or "")
  if info == "" then return "None", 0 end
  local distanceStr = info:match("(%d+)%s*studs?%s*$")
  if not distanceStr then
    local only = stripTrailSeparators(info)
    return only ~= "" and only or "None", 0
  end
  local pos = info:match("()%d+%s*studs?%s*$")
  local head = pos and info:sub(1, pos - 1) or ""
  local weapon = stripTrailSeparators(head)
  if weapon == "" then weapon = "None" end
  return weapon, tonumber(distanceStr) or 0
end

local function parseFustName(raw)
  raw = trim(raw or "")
  if raw == "" then return "No Target", "" end
  local display, user = raw:match("^(.*)%s+%(%s*(@[^%(%)]+)%)$")
  if display then
    display = trim(display)
    if display ~= "" then
      return display:sub(1, 20), trim(user):sub(1, 21)
    end
  end
  return raw:sub(1, 20), ""
end

local function childText(parent, name)
  if not parent then return "" end
  local ok, obj = pcall(function() return parent:FindFirstChild(name) end)
  if not ok or not obj then return "" end
  local ok2, value = pcall(function() return obj.Text end)
  return (ok2 and type(value) == "string") and value or ""
end

local playersSvc = nil
local function getPlayersService()
  if playersSvc == nil then
    local ok, svc = pcall(function() return game:GetService("Players") end)
    if ok and svc then playersSvc = svc end
  end
  return playersSvc
end

-- NameLabel is "Display (@Username)" or just "Username" when the display name
-- matches the username, so the Player can be found directly. Taking the UserId
-- from Players keeps the avatar correct even when Fust's own PFP.Image is still
-- blank, late, or overwritten by a stale thumbnail task from an earlier target.
local function fustFindPlayer(name, handle)
  local ps = getPlayersService()
  if not ps then return nil end
  local username = handle ~= "" and (handle:gsub("^@", "")) or name
  if username == "" then return nil end
  local plr = nil
  local ok, found = pcall(function() return ps:FindFirstChild(username) end)
  if ok and found then plr = found end
  if not plr then
    local okList, list = pcall(function() return ps:GetPlayers() end)
    if okList and type(list) == "table" then
      for i = 1, #list do
        local p = list[i]
        local okName, pname = pcall(function() return p.Name end)
        if okName and pname == username then
          plr = p
          break
        end
      end
    end
  end
  return plr
end

local function playerUserId(plr)
  if not plr then return nil end
  local okId, uid = pcall(function() return plr.UserId end)
  if okId and type(uid) == "number" and uid > 0 then return floor(uid) end
  return nil
end

-- The same two character attributes Fust's inventory viewer reads for its
-- status line: LookAds == true -> ADS; GunReload truthy and not "0" -> RELOADING.
-- These feed the separate PLAYER STATE cell, never STATUS.
local function fustPlayerState(plr)
  if not plr then return false, false end
  local okChar, character = pcall(function() return plr.Character end)
  if not okChar or not character then return false, false end
  local ads, reloading = false, false
  pcall(function() ads = character:GetAttribute("LookAds") == true end)
  pcall(function()
    local r = character:GetAttribute("GunReload")
    if r and tostring(r) ~= "0" then reloading = true end
  end)
  return ads, reloading
end

local function readFustFrame(frame)
  local ok, data = pcall(function()
    local imageUrl = ""
    local pfp = frame:FindFirstChild("PFP")
    if pfp then
      local okImg, value = pcall(function() return pfp.Image end)
      if okImg and type(value) == "string" then imageUrl = value end
    end

    local name, handle = parseFustName(childText(frame, "NameLabel"))
    local weapon, distance = parseFustInfo(childText(frame, "InfoLabel"))
    local plr = fustFindPlayer(name, handle)
    local ads, reloading = fustPlayerState(plr)

    local avatar = nil
    if imageUrl:match("^https?://") then
      avatar = imageUrl
    else
      local uid = playerUserId(plr)
      if uid then
        avatar = "rbxthumb://type=AvatarHeadShot&id=" .. tostring(uid) .. "&w=100&h=100"
      elseif imageUrl ~= "" then
        avatar = imageUrl
      elseif name ~= "" and name ~= "No Target" then
        avatar = AVATAR_PENDING
      end
    end

    local visText = trim(childText(frame, "VisLabel")):upper()
    local status
    if visText ~= "" then
      status = visText:sub(1, 12)
    else
      status = "COVERED"
    end
    local visible = status == "EXPOSED"

    local health, maxHealth = 100, 100
    local hpBg = frame:FindFirstChild("HpBg")
    if hpBg then
      local hpText = childText(hpBg, "HpText")
      local hp, mhp = hpText:match("^%s*(%d+)%s*/%s*(%d+)%s*$")
      if hp then
        health = tonumber(hp) or 100
        maxHealth = math.max(1, tonumber(mhp) or 100)
      else
        local fill = hpBg:FindFirstChild("HpFill")
        local frac = 1
        if fill then
          local okFrac, value = pcall(function() return fill.Size.X.Scale end)
          if okFrac and type(value) == "number" then frac = clamp(value, 0, 1) end
        end
        health = round(frac * 100)
        maxHealth = 100
      end
    end

    return {
      name = name,
      handle = handle,
      distance = distance,
      visible = visible,
      status = status,
      weapon = weapon,
      ads = ads,
      reloading = reloading,
      health = health,
      maxHealth = maxHealth,
      armor = 0,
      maxArmor = 100,
      avatar = avatar,
    }
  end)
  if ok and type(data) == "table" then return data end
  return nil
end

local BRIDGE_KEYS = {
  "name", "handle", "distance", "visible", "status", "weapon",
  "ads", "reloading", "health", "maxHealth", "armor", "maxArmor", "avatar",
}

local function applyBridgeData(data)
  local clean = sanitize(data, target)
  local changed = false
  for i = 1, #BRIDGE_KEYS do
    local key = BRIDGE_KEYS[i]
    local value = clean[key]
    if target[key] ~= value then
      target[key] = value
      changed = true
    end
  end
  return changed
end

local function restoreNativePanel()
  local frame = bridge.hiddenPanel
  bridge.hiddenPanel = nil
  if frame then
    local vis = bridge.hiddenVisible
    pcall(function()
      if frame.Parent then frame.Visible = vis end
    end)
  end
end

local function hideNativePanel(frame)
  if not CONFIG.hideNativeHud or not frame then return end
  if bridge.hiddenPanel == frame then
    local ok, vis = pcall(function() return frame.Visible end)
    if ok and vis then
      pcall(function() frame.Visible = false end)
    end
    return
  end
  restoreNativePanel()
  local ok, vis = pcall(function() return frame.Visible end)
  bridge.hiddenVisible = (not ok) or vis ~= false
  bridge.hiddenPanel = frame
  pcall(function() frame.Visible = false end)
end

local function pollBridge()
  if not bridge.enabled or unloaded or not coreGui then return end
  local ok, sg = pcall(function() return coreGui:FindFirstChild("VaultTargetInfo") end)
  if not ok then return end

  if not sg then
    if bridge.gui then
      restoreNativePanel()
      bridge.gui = nil
      bridge.panel = nil
    end
    if bridge.active then
      bridge.active = false
      syncVisibility()
    end
    return
  end

  local isScreenGui = false
  pcall(function() isScreenGui = sg:IsA("ScreenGui") end)
  if not isScreenGui then return end

  bridge.sawGui = true
  local tookOwnership = not bridge.ownsVisibility
  bridge.ownsVisibility = true

  if sg ~= bridge.gui then
    restoreNativePanel()
    bridge.gui = sg
    bridge.panel = sg:FindFirstChild("Panel")
  end
  local frame = bridge.panel
  if not frame or frame.Parent ~= sg then
    frame = sg:FindFirstChild("Panel")
    bridge.panel = frame
  end
  if frame then hideNativePanel(frame) end

  local enabled = false
  pcall(function() enabled = sg.Enabled == true end)

  if enabled and frame then
    local data = readFustFrame(frame)
    if data then
      local changed = applyBridgeData(data)
      local becameActive = not bridge.active
      bridge.active = true
      if changed then renderTarget() end
      if becameActive or tookOwnership then syncVisibility() end
      return
    end
  end

  local wasActive = bridge.active
  bridge.active = false
  if wasActive or tookOwnership then syncVisibility() end
end

-- Public API -------------------------------------------------------------------

local api = {}
api.Target = target

function api.Update(patch)
  if type(patch) ~= "table" then return target end
  local src = {}
  for i = 1, #TARGET_KEYS do
    local key = TARGET_KEYS[i]
    src[key] = target[key]
  end
  for i = 1, #TARGET_KEYS do
    local key = TARGET_KEYS[i]
    if patch[key] ~= nil then src[key] = patch[key] end
  end

  local hasVisible = type(patch.visible) == "boolean"
  local hasStatus = patch.status ~= nil
  if hasVisible and not hasStatus then
    src.status = src.visible and "EXPOSED" or "COVERED"
  elseif hasStatus and not hasVisible then
    local st = type(src.status) == "string" and trim(src.status):upper() or ""
    if st == "EXPOSED" then
      src.visible = true
    elseif st == "COVERED" then
      src.visible = false
    end
  end

  applySanitized(src, target)
  renderTarget()
  return target
end

function api.Render()
  applySanitized(target, target)
  renderTarget()
  return target
end

function api.GetTarget()
  local copy = {}
  for i = 1, #TARGET_KEYS do
    local key = TARGET_KEYS[i]
    copy[key] = target[key]
  end
  return copy
end

function api.Hide()
  if not state.visible then return end
  state.visible = false
  drag = nil
  state.dragging = false
  state.hover = false
  syncTitleMode()
  syncVisibility()
end

function api.Show()
  if state.visible then return end
  state.visible = true
  syncVisibility()
  layoutAll()
end

function api.Toggle()
  if state.visible then api.Hide() else api.Show() end
end

function api.IsVisible()
  return panelVisible()
end

function api.Center()
  centerPanel(true)
end

function api.SetScale(n)
  if n == nil then
    customScale = nil
  else
    local v = toFinite(n)
    if v == nil then return state.scale end
    customScale = clamp(v, 0.35, 4)
  end
  setScaleInternal(desiredScale())
  savePosition()
  return state.scale
end

function api.GetScale()
  return state.scale
end

function api.GetLayout()
  return {
    x = panel.x,
    y = panel.y,
    width = PANEL_W * state.scale,
    height = PANEL_H * state.scale,
    scale = state.scale,
    visible = panelVisible(),
  }
end

function api.SetStatsMode(mode)
  if mode == nil then return CONFIG.statsMode end
  mode = tostring(mode):lower()
  if mode ~= "fust" and mode ~= "vault" then return CONFIG.statsMode end
  if CONFIG.statsMode ~= mode then
    CONFIG.statsMode = mode
    renderStats()
  end
  return CONFIG.statsMode
end

function api.GetStatsMode()
  return CONFIG.statsMode
end

function api.SetBridge(enabled)
  enabled = enabled ~= false
  if bridge.enabled == enabled then return bridge.enabled end
  bridge.enabled = enabled
  if not enabled then
    restoreNativePanel()
    bridge.ownsVisibility = false
    bridge.active = false
    bridge.gui = nil
    bridge.panel = nil
    syncVisibility()
  else
    pollBridge()
    syncVisibility()
  end
  return bridge.enabled
end

function api.Unload()
  if unloaded then return end
  unloaded = true
  restoreNativePanel()
  bridge.active = false
  drag = nil
  state.dragging = false
  state.hover = false

  for i = 1, #connections do
    pcall(function() connections[i]:Disconnect() end)
  end
  connections = {}
  if cameraConn then
    pcall(function() cameraConn:Disconnect() end)
    cameraConn = nil
  end

  for i = 1, #objects do
    pcall(function() objects[i]:Remove() end)
  end
  objects, placements, textRecs = {}, {}, {}

  if rawget(ENV, "VaultUI") == api then
    ENV.VaultUI = nil
  end
end

-- Init -------------------------------------------------------------------------

local function init()
  state.scale = desiredScale()
  applyScale()

  if not loadPosition() then
    local mx, my = maxPosition()
    panel.x = round(mx * 0.5)
    panel.y = round(my * 0.5)
  end
  clampPanel(true)
  layoutAll()
  renderTarget()
  syncVisibility()
  applyTitleMode(0)

  connect(UIS.InputBegan, onInputBegan)
  connect(UIS.InputChanged, onInputChanged)
  connect(UIS.InputEnded, onInputEnded)
  connect(workspace:GetPropertyChangedSignal("CurrentCamera"), bindCamera)
  bindCamera()

  pollBridge()
  syncVisibility()

  task.spawn(function()
    while not unloaded do
      task.wait(0.05)
      if not unloaded then
        pcall(pollBridge)
        pcall(retryAvatar)
      end
    end
  end)
end

init()
ENV.VaultUI = api

print(string.format("[VaultUI] target panel loaded: %dx%d at %.3gx. Drag the title bar.", round(PANEL_W * state.scale), round(PANEL_H * state.scale), state.scale))
