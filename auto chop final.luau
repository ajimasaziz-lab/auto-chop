--[[ AUTO CHOP v19 (v18 + floating window lebih pendek, isi menu bisa di-scroll) ]]--

local CONFIG = {
    TREE_KEYWORD      = "tree", -- nama model pohon mengandung kata ini
    CHOP_KEY          = Enum.KeyCode.F,
    CHOP_DISTANCE     = 7,
    REACH_TIMEOUT     = 10,     -- detik: batas waktu menggapai tombol Chop (mendekat + memutari pohon), lewat = pohon dilewati (bisa diubah di menu)
    AFTER_CHOP_DELAY  = 1,      -- detik: jeda setelah menebang selesai sebelum aksi berikutnya / ambil kayu (bisa diubah di menu)
    STOP_TEXT         = "stop chopping", -- teks tombol yang muncul selama menebang (tidak peka huruf besar/kecil)
    START_GRACE       = 3,      -- detik: tunggu tombol "Stop Chopping" muncul setelah F ditekan
    START_RETRIES     = 2,      -- berapa kali F ditekan ulang kalau tombol "Stop Chopping" tidak muncul
    SAFETY_MAX_CHOP   = 120,    -- detik: batas pengaman kalau tombol "Stop Chopping" tidak pernah hilang
    PICKUP_ENABLED    = true,   -- tekan F 1 kali setelah menebang untuk mengambil kayu yang jatuh
    PICKUP_TEXT       = "picked up", -- teks notifikasi yang dihitung (tidak peka huruf besar/kecil)
    DEFAULT_RADIUS    = 80,     -- radius (stud) untuk mode "terdekat koordinat"
    DONE_EXPIRE       = 180,    -- detik: pohon yang dilewati (tidak terjangkau/gagal) tidak dipilih lagi
    FELLED_EXPIRE     = 15,     -- detik: pohon yang berhasil ditebang boleh dipilih lagi (kalau tumbuh/respawn)
    USE_PATHFINDING   = true,

    -- filter batas tak terlihat
    WALL_CHECK        = true,   -- false = matikan filter batas
    WALL_MIN_SIZE     = 15,     -- ukuran minimal (stud) sisi terpanjang part agar dianggap dinding batas
    WALL_TRANSPARENCY = 0.9,    -- part dengan transparansi >= ini dianggap "tak terlihat"
    WALL_NAMES        = {"wall", "barrier", "boundary", "border", "invisible", "limit"}, -- part ber-nama ini juga dianggap dinding (walau terlihat)

    -- deteksi pohon yang sedang/sudah di-Chop player lain (lewat Attribute/Value di pohon)
    OTHER_CHECK        = true, -- false = matikan deteksi pohon yang dipakai player lain
    OTHER_EXPIRE       = 15,    -- detik: pohon yang dipakai player lain dilewati dulu, dicek lagi setelah waktu ini
    OTHER_ATTR_CHECK   = true,  -- baca Attribute / Value di pohon (mis. "BeingChopped", "Busy", "InUse", "ChoppedBy")
    OTHER_ATTR_WORDS   = {"chopping", "beingchopped", "choppedby", "busy", "occupied", "inuse", "in_use", "lockedby", "taken", "user"},
    OTHER_NEAR_DIST    = 6,     -- stud: jarak player lain ke batang pohon agar dianggap sedang menebang
    OTHER_MAX_SPEED    = 3,     -- stud/detik: player lain yang bergerak lebih cepat dari ini dianggap sedang lewat saja
    OTHER_REQUIRE_ANIM = false, -- true = player lain harus memainkan animasi menebang
    OTHER_ANIM_WORDS   = {"chop", "axe", "swing", "cut"},

    -- cek daun: pohon hanya bisa di-Chop kalau masih punya daun
    LEAF_CHECK        = true,   -- false = matikan cek daun
    LEAF_NAMES        = {"leaf", "leave", "daun", "foliage", "canopy", "crown", "bush"}, -- part/model ber-nama ini = daun
    LEAF_MATERIALS    = {[Enum.Material.Grass] = true, [Enum.Material.LeafyGrass] = true}, -- material daun
    LEAF_COLOR_CHECK  = true,   -- part berwarna hijau juga dianggap daun
}

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local VIM = game:GetService("VirtualInputManager")
local Workspace = game:GetService("Workspace")
local PathfindingService = game:GetService("PathfindingService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")

local lp = Players.LocalPlayer
local env = (getgenv and getgenv()) or _G
if env.__AutoChopStop then pcall(env.__AutoChopStop) end

local running = false
local scanning = false
local needRescan = false
local mode = "map"                   -- "map" = seluruh map | "coord" = terdekat koordinat
local radius = CONFIG.DEFAULT_RADIUS
local reachTimeout = CONFIG.REACH_TIMEOUT
local afterChopDelay = CONFIG.AFTER_CHOP_DELAY
local coordPos = nil                 -- koordinat yang dipilih
local coordParts = {}
local choppedCount = 0

local treeId, nextId = {}, 1         -- nomor tiap pohon yang ditandai
local treeH0, treeUp0, doneTrees = {}, {}, {}
local excluded = {}                  -- set nomor pohon yang dikecualikan
local areaTrees, trees = {}, {}      -- pohon terpilih | kandidat tebang
local treeMarks = {}
local camByUs = false
local connections = {}

-- deteksi player lain
local knownTrees, treePos = {}, {}   -- semua pohon di map (hasil scan) + posisinya
local trunkCache = {}                -- perkiraan radius batang
local takenMap, takenAt = {}, 0      -- pohon yang sedang dipakai player lain
local attrIgnore = false             -- otomatis true kalau Attribute ternyata ada di hampir semua pohon
local currentTree = nil              -- pohon yang sedang kita tebang
local otherPosOn = true              -- tombol on/off: deteksi player lain berdasarkan posisi

-- cek daun
local leafOn = true                  -- tombol on/off: cek daun
local leafIgnore = false             -- otomatis true kalau tidak ada satu pun pohon di map yang terdeteksi berdaun
local leafCache = setmetatable({}, {__mode = "k"})

for _, o in ipairs(Workspace:GetChildren()) do
    if o.Name == "AutoChop_GHMarker" or o.Name == "AutoChop_DoorMarker" or o.Name == "AutoChop_CoordMarker" then
        o:Destroy()
    end
end

----------------------------------------------------------------
-- GUI
----------------------------------------------------------------
local parent = (gethui and gethui()) or game:GetService("CoreGui")
local old = parent:FindFirstChild("AutoChopGui")
if old then old:Destroy() end

local gui = Instance.new("ScreenGui")
gui.Name = "AutoChopGui"
gui.ResetOnSpawn = false
gui.Parent = parent

local COLORS = {
    bg     = Color3.fromRGB(24, 26, 33),
    bar    = Color3.fromRGB(35, 38, 48),
    field  = Color3.fromRGB(55, 58, 72),
    text   = Color3.fromRGB(235, 235, 240),
    muted  = Color3.fromRGB(170, 175, 190),
    green  = Color3.fromRGB(46, 160, 80),
    red    = Color3.fromRGB(190, 55, 55),
    blue   = Color3.fromRGB(55, 105, 190),
    purple = Color3.fromRGB(110, 80, 190),
    accent = Color3.fromRGB(70, 200, 120),
}

local WIDTH, BAR_H = 260, 34
local BODY_H    = 240   -- tinggi area menu yang terlihat (sisanya di-scroll)
local CONTENT_H = 464   -- tinggi total isi menu

local frame = Instance.new("Frame")
frame.Name = "Main"
frame.Size = UDim2.new(0, WIDTH, 0, BAR_H + BODY_H)
frame.Position = UDim2.new(0, 20, 0.3, 0)
frame.BackgroundColor3 = COLORS.bg
frame.BorderSizePixel = 0
frame.ClipsDescendants = true
frame.Parent = gui
do
    Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 10)
    local s = Instance.new("UIStroke", frame)
    s.Color = Color3.fromRGB(70, 75, 95)
    s.Thickness = 1
end

-- title bar
local titleBar = Instance.new("Frame", frame)
titleBar.Size = UDim2.new(1, 0, 0, BAR_H)
titleBar.BackgroundColor3 = COLORS.bar
titleBar.BorderSizePixel = 0
titleBar.Active = true

local title = Instance.new("TextLabel", titleBar)
title.Size = UDim2.new(1, -140, 1, 0)
title.Position = UDim2.new(0, 12, 0, 0)
title.BackgroundTransparency = 1
title.Text = "Ditebang: 0"
title.TextColor3 = COLORS.text
title.Font = Enum.Font.GothamBold
title.TextSize = 12
title.TextXAlignment = Enum.TextXAlignment.Left

local function barBtn(text, xOff, color)
    local b = Instance.new("TextButton", titleBar)
    b.Size = UDim2.new(0, 26, 0, 22)
    b.Position = UDim2.new(1, xOff, 0.5, -11)
    b.BackgroundColor3 = color
    b.TextColor3 = Color3.new(1, 1, 1)
    b.Font = Enum.Font.GothamBold
    b.TextSize = 14
    b.Text = text
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
    return b
end
local minBtn   = barBtn("–", -64, Color3.fromRGB(80, 85, 100))
local closeBtn = barBtn("×", -34, COLORS.red)

-- tombol START/STOP mini di title bar (tetap terlihat saat minimize)
local miniBtn = Instance.new("TextButton", titleBar)
miniBtn.Size = UDim2.new(0, 54, 0, 22)
miniBtn.Position = UDim2.new(1, -124, 0.5, -11)
miniBtn.BackgroundColor3 = Color3.fromRGB(46, 160, 80)
miniBtn.TextColor3 = Color3.new(1, 1, 1)
miniBtn.Font = Enum.Font.GothamBold
miniBtn.TextSize = 11
miniBtn.Text = "START"
Instance.new("UICorner", miniBtn).CornerRadius = UDim.new(0, 6)

-- body (bisa di-scroll: roda mouse / geser layar sentuh)
local body = Instance.new("ScrollingFrame", frame)
body.Size = UDim2.new(1, 0, 0, BODY_H)
body.Position = UDim2.new(0, 0, 0, BAR_H)
body.BackgroundTransparency = 1
body.BorderSizePixel = 0
body.CanvasSize = UDim2.new(0, 0, 0, CONTENT_H)
body.ScrollingDirection = Enum.ScrollingDirection.Y
body.ScrollBarThickness = 4
body.ScrollBarImageColor3 = Color3.fromRGB(110, 115, 135)
body.VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar
body.ElasticBehavior = Enum.ElasticBehavior.Never

local function mkBtn(text, y, color)
    local b = Instance.new("TextButton", body)
    b.Size = UDim2.new(1, -20, 0, 30)
    b.Position = UDim2.new(0, 10, 0, y)
    b.BackgroundColor3 = color
    b.TextColor3 = Color3.new(1, 1, 1)
    b.Font = Enum.Font.GothamBold
    b.TextSize = 12
    b.Text = text
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 8)
    return b
end

local function mkLabel(text, y)
    local l = Instance.new("TextLabel", body)
    l.Size = UDim2.new(0, 170, 0, 20)
    l.Position = UDim2.new(0, 12, 0, y)
    l.BackgroundTransparency = 1
    l.Text = text
    l.TextColor3 = COLORS.muted
    l.Font = Enum.Font.Gotham
    l.TextSize = 12
    l.TextXAlignment = Enum.TextXAlignment.Left
    return l
end

local startBtn = mkBtn("START", 8, COLORS.green)
local coordBtn = mkBtn("PILIH KOORDINAT (posisi saya)", 44, COLORS.purple)
local mapBtn   = mkBtn("TANDAI SELURUH MAP", 80, COLORS.field)
local nearBtn  = mkBtn("TANDAI TERDEKAT KOORDINAT", 116, COLORS.field)

-- sinkronkan tampilan tombol START/STOP (body + title bar)
local function setRunUI(on)
    local txt = on and "STOP" or "START"
    local col = on and COLORS.red or COLORS.green
    startBtn.Text = txt
    startBtn.BackgroundColor3 = col
    miniBtn.Text = txt
    miniBtn.BackgroundColor3 = col
end

mkLabel("Radius koordinat (stud):", 156)
local radiusBox = Instance.new("TextBox", body)
radiusBox.Size = UDim2.new(0, 64, 0, 26)
radiusBox.Position = UDim2.new(1, -76, 0, 153)
radiusBox.Text = tostring(radius)
radiusBox.BackgroundColor3 = COLORS.field
radiusBox.TextColor3 = COLORS.text
radiusBox.Font = Enum.Font.Gotham
radiusBox.TextSize = 13
radiusBox.ClearTextOnFocus = false
Instance.new("UICorner", radiusBox).CornerRadius = UDim.new(0, 6)

mkLabel("Batas raih Chop (detik):", 188)
local reachBox = Instance.new("TextBox", body)
reachBox.Size = UDim2.new(0, 64, 0, 26)
reachBox.Position = UDim2.new(1, -76, 0, 185)
reachBox.Text = tostring(reachTimeout)
reachBox.BackgroundColor3 = COLORS.field
reachBox.TextColor3 = COLORS.text
reachBox.Font = Enum.Font.Gotham
reachBox.TextSize = 13
reachBox.ClearTextOnFocus = false
Instance.new("UICorner", reachBox).CornerRadius = UDim.new(0, 6)

mkLabel("Jeda setelah tebang (detik):", 220)
local chopBox = Instance.new("TextBox", body)
chopBox.Size = UDim2.new(0, 64, 0, 26)
chopBox.Position = UDim2.new(1, -76, 0, 217)
chopBox.Text = tostring(afterChopDelay)
chopBox.BackgroundColor3 = COLORS.field
chopBox.TextColor3 = COLORS.text
chopBox.Font = Enum.Font.Gotham
chopBox.TextSize = 13
chopBox.ClearTextOnFocus = false
Instance.new("UICorner", chopBox).CornerRadius = UDim.new(0, 6)

mkLabel("Kecualikan no. pohon:", 252)
local exBox = Instance.new("TextBox", body)
exBox.Size = UDim2.new(1, -20, 0, 28)
exBox.Position = UDim2.new(0, 10, 0, 274)
exBox.Text = ""
exBox.PlaceholderText = "contoh: 3, 7, 10-15"
exBox.PlaceholderColor3 = Color3.fromRGB(120, 125, 140)
exBox.BackgroundColor3 = COLORS.field
exBox.TextColor3 = COLORS.text
exBox.Font = Enum.Font.Gotham
exBox.TextSize = 13
exBox.ClearTextOnFocus = false
Instance.new("UICorner", exBox).CornerRadius = UDim.new(0, 6)

local posBtn = mkBtn("DETEKSI POSISI PLAYER: ON", 310, COLORS.accent)
posBtn.TextColor3 = Color3.fromRGB(10, 30, 15)

local leafBtn = mkBtn("CEK DAUN POHON: ON", 346, COLORS.accent)
leafBtn.TextColor3 = Color3.fromRGB(10, 30, 15)

local statusBox = Instance.new("Frame", body)
statusBox.Size = UDim2.new(1, -20, 0, 70)
statusBox.Position = UDim2.new(0, 10, 0, 384)
statusBox.BackgroundColor3 = COLORS.bar
statusBox.BorderSizePixel = 0
Instance.new("UICorner", statusBox).CornerRadius = UDim.new(0, 8)

local status = Instance.new("TextLabel", statusBox)
status.Size = UDim2.new(1, -16, 1, -8)
status.Position = UDim2.new(0, 8, 0, 4)
status.BackgroundTransparency = 1
status.Text = "Status: pilih mode penandaan pohon (seluruh map / terdekat koordinat)."
status.TextColor3 = COLORS.muted
status.Font = Enum.Font.Gotham
status.TextSize = 12
status.TextWrapped = true
status.TextXAlignment = Enum.TextXAlignment.Left
status.TextYAlignment = Enum.TextYAlignment.Top

local function setStatus(t) status.Text = "Status: " .. t end

-- penghitung pohon yang sudah ditebang (ada di title bar, jadi tetap terlihat saat minimize)
local function updateCounter()
    title.Text = ("Ditebang: %d"):format(choppedCount)
end
updateCounter()

-- hitung otomatis tiap muncul teks "picked up ..." di PlayerGui
do
    local function textMatches(o)
        return o.Text ~= "" and o.Text:lower():find(CONFIG.PICKUP_TEXT, 1, true) ~= nil
    end

    local lastCount = setmetatable({}, {__mode = "k"})
    local function countPickup(o)
        local now = os.clock()
        if lastCount[o] and now - lastCount[o] < 0.3 then return end  -- cegah hitung ganda
        lastCount[o] = now
        choppedCount = choppedCount + 1
        updateCounter()
    end

    local hooked = setmetatable({}, {__mode = "k"})
    local function hook(o, initial)
        if hooked[o] then return end
        if not (o:IsA("TextLabel") or o:IsA("TextButton")) then return end
        hooked[o] = true
        if not initial and textMatches(o) then countPickup(o) end
        o:GetPropertyChangedSignal("Text"):Connect(function()
            if gui.Parent and textMatches(o) then countPickup(o) end
        end)
        o:GetPropertyChangedSignal("Visible"):Connect(function()
            if gui.Parent and o.Visible and textMatches(o) then countPickup(o) end
        end)
    end

    task.spawn(function()
        local pg = lp:WaitForChild("PlayerGui")
        for _, d in ipairs(pg:GetDescendants()) do hook(d, true) end
        table.insert(connections, pg.DescendantAdded:Connect(function(d) hook(d, false) end))
    end)
end

local function refreshModeButtons()
    local on, off = COLORS.accent, COLORS.field
    mapBtn.BackgroundColor3  = (mode == "map") and on or off
    mapBtn.TextColor3        = (mode == "map") and Color3.fromRGB(10, 30, 15) or Color3.new(1, 1, 1)
    nearBtn.BackgroundColor3 = (mode == "coord") and on or off
    nearBtn.TextColor3       = (mode == "coord") and Color3.fromRGB(10, 30, 15) or Color3.new(1, 1, 1)
end
refreshModeButtons()

-- drag lewat title bar (mouse & touch)
do
    local dragging, dragStart, startPos
    table.insert(connections, titleBar.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging, dragStart, startPos = true, i.Position, frame.Position
        end
    end))
    table.insert(connections, UserInputService.InputChanged:Connect(function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
            local d = i.Position - dragStart
            frame.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end))
    table.insert(connections, UserInputService.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end))
end

-- minimize
local minimized = false
minBtn.MouseButton1Click:Connect(function()
    minimized = not minimized
    minBtn.Text = minimized and "+" or "–"
    local h = minimized and BAR_H or (BAR_H + BODY_H)
    TweenService:Create(frame, TweenInfo.new(0.18, Enum.EasingStyle.Quad), {Size = UDim2.new(0, WIDTH, 0, h)}):Play()
end)

----------------------------------------------------------------
-- Util umum
----------------------------------------------------------------
local function flatDist(a, b)
    return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
end

local function root()
    local c = lp.Character
    return c and c:FindFirstChild("HumanoidRootPart")
end

local function camera() return Workspace.CurrentCamera end

local function key(k, down) VIM:SendKeyEvent(down, k, false, game) end
local function tap(k, t) key(k, true) task.wait(t or 0.05) key(k, false) end

local function releaseAll()
    for _, k in ipairs({Enum.KeyCode.W, Enum.KeyCode.A, Enum.KeyCode.S, Enum.KeyCode.D}) do key(k, false) end
end

local function posOf(inst)
    if inst:IsA("BasePart") then return inst.Position end
    if inst:IsA("Model") then return inst:GetPivot().Position end
end

local function boundsOf(inst)
    if inst:IsA("Model") then return inst:GetBoundingBox() end
    return inst.CFrame, inst.Size
end

local function guiShown(g, stop)
    local o = g
    while o and o ~= stop do
        if o:IsA("GuiObject") and not o.Visible then return false end
        if o:IsA("LayerCollector") and not o.Enabled then return false end
        o = o.Parent
    end
    return true
end

local function nameHas(n, words)
    n = n:lower()
    for _, w in ipairs(words) do
        if n:find(w, 1, true) then return true end
    end
    return false
end

----------------------------------------------------------------
-- Penanda koordinat (bola + lingkaran radius)
----------------------------------------------------------------
local function clearCoordMarker()
    for _, p in ipairs(coordParts) do p:Destroy() end
    coordParts = {}
end

local function drawCoordMarker()
    clearCoordMarker()
    if not coordPos then return end
    local green = Color3.fromRGB(0, 255, 120)

    local ball = Instance.new("Part")
    ball.Name = "AutoChop_CoordMarker"
    ball.Shape = Enum.PartType.Ball
    ball.Size = Vector3.new(2, 2, 2)
    ball.Anchored = true
    ball.CanCollide = false
    ball.CanQuery = false
    ball.CanTouch = false
    ball.Material = Enum.Material.Neon
    ball.Color = green
    ball.Transparency = 0.3
    ball.Position = coordPos
    ball.Parent = Workspace

    local bb = Instance.new("BillboardGui", ball)
    bb.Size = UDim2.new(0, 90, 0, 22)
    bb.StudsOffset = Vector3.new(0, 3, 0)
    bb.AlwaysOnTop = true
    local tl = Instance.new("TextLabel", bb)
    tl.Size = UDim2.new(1, 0, 1, 0)
    tl.BackgroundTransparency = 1
    tl.Text = "KOORDINAT"
    tl.TextColor3 = green
    tl.TextStrokeTransparency = 0.3
    tl.Font = Enum.Font.GothamBold
    tl.TextSize = 14

    local ring = Instance.new("Part")
    ring.Name = "AutoChop_CoordMarker"
    ring.Shape = Enum.PartType.Cylinder
    ring.Size = Vector3.new(0.3, radius * 2, radius * 2)
    ring.Anchored = true
    ring.CanCollide = false
    ring.CanQuery = false
    ring.CanTouch = false
    ring.Material = Enum.Material.Neon
    ring.Color = green
    ring.Transparency = 0.88
    ring.CFrame = CFrame.new(coordPos - Vector3.new(0, 2.5, 0)) * CFrame.Angles(0, 0, math.pi / 2)
    ring.Parent = Workspace

    coordParts = {ball, ring}
end

----------------------------------------------------------------
-- Pohon: deteksi, penomoran, marker, pengecualian
----------------------------------------------------------------
local function isTreeName(i)
    return (i:IsA("Model") or i:IsA("BasePart")) and i.Name:lower():find(CONFIG.TREE_KEYWORD, 1, true) ~= nil
end

local function isGroup(m)
    return m:IsA("Model") and not m:FindFirstChildWhichIsA("BasePart")
end

local function hasTreeAncestor(d)
    local p = d.Parent
    while p and p ~= Workspace do
        if isTreeName(p) and not isGroup(p) then return true end
        p = p.Parent
    end
    return false
end

local function treeHeight(t)
    if t:IsA("Model") then return t:GetExtentsSize().Y end
    return t.Size.Y
end

local function treeUp(t)
    local cf = t:IsA("Model") and t:GetPivot() or t.CFrame
    return cf.UpVector
end

local function treeVisible(t)
    if t:IsA("BasePart") and t.Transparency < 0.9 then return true end
    for _, p in ipairs(t:GetDescendants()) do
        if p:IsA("BasePart") and p.Transparency < 0.9 then return true end
    end
    return false
end

-- pohon dianggap tumbang kalau: hilang dari workspace, tak terlihat, jauh lebih pendek, atau miring/roboh
local function isFelled(tree)
    if not tree.Parent or not tree:IsDescendantOf(Workspace) then return true end
    if not treeVisible(tree) then return true end
    local h0 = treeH0[tree]
    if h0 and h0 > 0 and treeHeight(tree) < h0 * 0.5 then return true end
    local u0 = treeUp0[tree]
    if u0 and treeUp(tree):Dot(u0) < 0.7 then return true end   -- miring > ~45 derajat = roboh
    return false
end

local function isExcluded(t)
    local id = treeId[t]
    return id ~= nil and excluded[id] == true
end

----------------------------------------------------------------
-- Cek daun pohon (pohon tanpa daun = tidak bisa di-Chop)
----------------------------------------------------------------
-- apakah part ini daun? (nama part / nama model induknya, material, atau warna hijau)
local function isLeafPart(p, tree)
    if not p:IsA("BasePart") or p.Transparency >= 0.9 then return false end
    if nameHas(p.Name, CONFIG.LEAF_NAMES) then return true end
    local a = p.Parent
    while a and a ~= tree and a ~= Workspace do         -- mis. Model "Leaves" berisi part bernama "Part"
        if nameHas(a.Name, CONFIG.LEAF_NAMES) then return true end
        a = a.Parent
    end
    if CONFIG.LEAF_MATERIALS[p.Material] then return true end
    if CONFIG.LEAF_COLOR_CHECK then
        local c = p.Color
        if c.G > 0.2 and c.G > c.R * 1.2 and c.G > c.B * 1.2 then return true end
    end
    return false
end

local function countLeaves(tree)
    if not tree.Parent then return 0 end
    local n = 0
    if tree:IsA("BasePart") and isLeafPart(tree, tree) then n = 1 end
    for _, d in ipairs(tree:GetDescendants()) do
        if isLeafPart(d, tree) then n = n + 1 end
    end
    return n
end

-- true = pohon masih berdaun (boleh di-Chop). Hasil di-cache 0.5 dtk; fresh = paksa cek ulang
local function hasLeaves(tree, fresh)
    if not CONFIG.LEAF_CHECK or not leafOn or leafIgnore then return true end
    if not tree.Parent then return false end
    local now = os.clock()
    local c = leafCache[tree]
    if not fresh and c and now - c.at < 0.5 then return c.has end
    local has = countLeaves(tree) > 0
    leafCache[tree] = {has = has, at = now}
    return has
end

----------------------------------------------------------------
-- Deteksi pohon yang sedang/sudah di-Chop player lain
----------------------------------------------------------------
-- nilai yang menandakan "dipakai orang lain" (bukan kita)
local function foreignValue(v)
    local tv = typeof(v)
    if tv == "boolean" then return v end
    if tv == "string" then
        return v ~= "" and v ~= lp.Name and v ~= lp.DisplayName and v ~= tostring(lp.UserId)
    end
    if tv == "number" then return v ~= 0 and v ~= lp.UserId end
    if tv == "Instance" then return v ~= lp and v ~= lp.Character end
    return false
end

-- Attribute / ValueObject di pohon (kalau game menyimpan status "sedang ditebang")
local function attrTaken(tree)
    if not CONFIG.OTHER_ATTR_CHECK or attrIgnore then return false end
    for k, v in pairs(tree:GetAttributes()) do
        if nameHas(k, CONFIG.OTHER_ATTR_WORDS) and foreignValue(v) then return true end
    end
    for _, c in ipairs(tree:GetChildren()) do
        if c:IsA("ValueBase") and nameHas(c.Name, CONFIG.OTHER_ATTR_WORDS) then
            local ok, v = pcall(function() return c.Value end)
            if ok and foreignValue(v) then return true end
        end
    end
    return false
end

-- Player lain yang berdiri diam dekat pohon (dan/atau memainkan animasi menebang)
local function otherLooksChopping(char, hrp)
    if hrp.AssemblyLinearVelocity.Magnitude > CONFIG.OTHER_MAX_SPEED then return false end
    local hum = char:FindFirstChildOfClass("Humanoid")
    if hum and hum.Health <= 0 then return false end
    local animator = hum and hum:FindFirstChildOfClass("Animator")
    if animator then
        local ok, tracks = pcall(function() return animator:GetPlayingAnimationTracks() end)
        if ok then
            for _, tr in ipairs(tracks) do
                if nameHas(tr.Name, CONFIG.OTHER_ANIM_WORDS) then return true end
            end
        end
    end
    return not CONFIG.OTHER_REQUIRE_ANIM
end

local function trunkRadius(t)
    local r = trunkCache[t]
    if r then return r end
    local ok, _, size = pcall(boundsOf, t)
    r = 2
    if ok and size then r = math.min(math.max(size.X, size.Z) / 2, 4) end
    trunkCache[t] = r
    return r
end

-- tiap player lain "dimiliki" oleh pohon terdekatnya, supaya pohon bersebelahan tidak ikut terblokir
local function refreshTaken(force)
    local now = os.clock()
    if not force and now - takenAt < 0.5 then return end
    takenAt = now
    local map = {}
    if CONFIG.OTHER_CHECK and otherPosOn then          -- otherPosOn = tombol DETEKSI POSISI PLAYER
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= lp then
                local ch = plr.Character
                local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
                if hrp and otherLooksChopping(ch, hrp) then
                    local hp = hrp.Position
                    local best, bd
                    for _, t in ipairs(knownTrees) do
                        local p = treePos[t]
                        if p and t.Parent then
                            local d = flatDist(p, hp)
                            if not bd or d < bd then best, bd = t, d end
                        end
                    end
                    if best and bd <= CONFIG.OTHER_NEAR_DIST + trunkRadius(best) then
                        map[best] = true
                    end
                end
            end
        end
    end
    takenMap = map
end

local function isTaken(tree)
    if not CONFIG.OTHER_CHECK then return false end
    if tree == currentTree then return false end    -- pohon yang sedang kita tebang sendiri
    refreshTaken(false)
    return takenMap[tree] == true or attrTaken(tree)
end

----------------------------------------------------------------
-- Marker
----------------------------------------------------------------
-- marker: kotak merah + label nomor (oranye "X" bila dikecualikan, biru "P" bila dipakai player lain)
local function ensureMark(t)
    local m = treeMarks[t]
    if not m then
        local box = Instance.new("SelectionBox")
        box.Adornee = t
        box.Color3 = Color3.fromRGB(255, 0, 0)
        box.SurfaceColor3 = Color3.fromRGB(255, 0, 0)
        box.SurfaceTransparency = 0.7
        box.LineThickness = 0.06
        box.Parent = gui

        local bb, label
        local part = t:IsA("BasePart") and t or t.PrimaryPart or t:FindFirstChildWhichIsA("BasePart", true)
        if part then
            local cf, size = boundsOf(t)
            bb = Instance.new("BillboardGui")
            bb.Adornee = part
            bb.Size = UDim2.new(0, 60, 0, 22)
            bb.AlwaysOnTop = true
            bb.StudsOffsetWorldSpace = Vector3.new(0, (cf.Position.Y + size.Y / 2) - part.Position.Y + 2, 0)
            bb.Parent = gui

            label = Instance.new("TextLabel", bb)
            label.Size = UDim2.new(1, 0, 1, 0)
            label.BackgroundColor3 = Color3.fromRGB(20, 20, 25)
            label.BackgroundTransparency = 0.25
            label.Font = Enum.Font.GothamBold
            label.TextSize = 14
            Instance.new("UICorner", label).CornerRadius = UDim.new(0, 6)
        end
        m = {box = box, bb = bb, label = label}
        treeMarks[t] = m
    end

    local ex = isExcluded(t)
    local tk = (not ex) and isTaken(t)
    m.box.Visible = not ex
    m.box.Color3 = tk and Color3.fromRGB(80, 160, 255) or Color3.fromRGB(255, 0, 0)
    m.box.SurfaceColor3 = m.box.Color3
    if m.label then
        if ex then
            m.label.Text = ("#%d X"):format(treeId[t])
            m.label.TextColor3 = Color3.fromRGB(255, 170, 60)
        elseif tk then
            m.label.Text = ("#%d P"):format(treeId[t])
            m.label.TextColor3 = Color3.fromRGB(120, 180, 255)
        else
            m.label.Text = ("#%d"):format(treeId[t])
            m.label.TextColor3 = Color3.new(1, 1, 1)
        end
    end
end

local function removeMark(t)
    local m = treeMarks[t]
    if m then
        m.box:Destroy()
        if m.bb then m.bb:Destroy() end
        treeMarks[t] = nil
    end
end

local function clearTreeMarks()
    for t in pairs(treeMarks) do removeMark(t) end
end

local function pruneMarks()
    for t in pairs(treeMarks) do
        if not t.Parent or not t:IsDescendantOf(Workspace) then removeMark(t) end
    end
end

local function updateMarks()
    local want = {}
    for _, t in ipairs(areaTrees) do
        if t.Parent and not doneTrees[t] then
            want[t] = true
            ensureMark(t)
        end
    end
    for t in pairs(treeMarks) do
        if not want[t] then removeMark(t) end
    end
end

-- perbarui warna/label marker (pohon dipakai player lain) secara berkala
local lastMarkRefresh = 0
local function refreshMarkStates()
    local now = os.clock()
    if now - lastMarkRefresh < 1 then return end
    lastMarkRefresh = now
    for t in pairs(treeMarks) do
        if t.Parent then ensureMark(t) end
    end
end

-- kandidat tebang = pohon terpilih, belum selesai, tidak dikecualikan
local function rebuildCandidates()
    local keep = {}
    for _, t in ipairs(areaTrees) do
        if t.Parent and not doneTrees[t] and not isExcluded(t) then table.insert(keep, t) end
    end
    local r = root()
    if r then
        table.sort(keep, function(a, b)
            return flatDist(posOf(a), r.Position) < flatDist(posOf(b), r.Position)
        end)
    end
    trees = keep
end

local function countExcludedInArea()
    local n = 0
    for _, t in ipairs(areaTrees) do
        if t.Parent and not doneTrees[t] and isExcluded(t) then n = n + 1 end
    end
    return n
end

local function countTakenInArea()
    local n = 0
    for _, t in ipairs(areaTrees) do
        if t.Parent and not doneTrees[t] and not isExcluded(t) and isTaken(t) then n = n + 1 end
    end
    return n
end

-- "3, 7, 10-15" -> {[3]=true,[7]=true,[10]=true,...}
local function parseExclusions(text)
    local set = {}
    for tok in text:gmatch("[^,;%s]+") do
        local a, b = tok:match("^(%d+)%-(%d+)$")
        if a and b then
            a, b = tonumber(a), tonumber(b)
            if a > b then a, b = b, a end
            if b - a <= 5000 then
                for n = a, b do set[n] = true end
            end
        elseif tok:match("^%d+$") then
            set[tonumber(tok)] = true
        end
    end
    return set
end

-- ganti mode / koordinat = penomoran baru dari 1 & pengecualian dikosongkan
local function resetNumbering()
    clearTreeMarks()
    treeId, nextId, treeH0, treeUp0, doneTrees = {}, 1, {}, {}, {}
    areaTrees, trees = {}, {}
    excluded = {}
    exBox.Text = ""
end

----------------------------------------------------------------
-- Filter batas tak terlihat
----------------------------------------------------------------
-- apakah part ini kemungkinan dinding batas?
local function isWallPart(d)
    if not d:IsA("BasePart") or not d.CanCollide then return false end
    if lp.Character and d:IsDescendantOf(lp.Character) then return false end
    if isTreeName(d) or hasTreeAncestor(d) then return false end
    local m = d:FindFirstAncestorOfClass("Model")
    if m and m:FindFirstChildOfClass("Humanoid") then return false end   -- karakter / NPC
    local s = d.Size
    if math.max(s.X, s.Y, s.Z) < CONFIG.WALL_MIN_SIZE then return false end
    if d.Transparency >= CONFIG.WALL_TRANSPARENCY then return true end
    local nm = d.Name:lower()
    for _, w in ipairs(CONFIG.WALL_NAMES) do
        if nm:find(w, 1, true) then return true end
    end
    return false
end

-- pohon di luar batas = ada dinding di antara titik acuan (di dalam batas) dan pohon
local function makeBlockedCheck(walls, ref)
    if not CONFIG.WALL_CHECK or #walls == 0 or not ref then
        return function() return false end
    end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Include
    params.FilterDescendantsInstances = walls
    params.IgnoreWater = true
    local origin = ref + Vector3.new(0, 3, 0)
    return function(treePos)
        local target = Vector3.new(treePos.X, origin.Y, treePos.Z)
        return Workspace:Raycast(origin, target - origin, params) ~= nil
    end
end

local function doScan()
    -- 1. kumpulkan semua pohon & dinding batas di map
    local all, walls, n = {}, {}, 0
    for _, d in ipairs(Workspace:GetDescendants()) do
        n = n + 1
        if n % 3000 == 0 then task.wait() end
        if isTreeName(d) and not isGroup(d)
            and not hasTreeAncestor(d)
            and not (lp.Character and d:IsDescendantOf(lp.Character))
            and not (d:IsA("Model") and d:FindFirstChildOfClass("Humanoid")) then
            local p = posOf(d)
            if p then
                table.insert(all, d)
                treePos[d] = p
            end
        elseif CONFIG.WALL_CHECK and isWallPart(d) then
            table.insert(walls, d)
        end
    end

    -- daftar semua pohon dipakai untuk mencocokkan player lain dengan pohon terdekatnya
    knownTrees = all
    for t in pairs(treePos) do
        if not t.Parent then treePos[t] = nil trunkCache[t] = nil end
    end

    -- kalau Attribute "dipakai" ternyata ada di hampir semua pohon, abaikan (bukan penanda sungguhan)
    attrIgnore = false
    if CONFIG.OTHER_CHECK and CONFIG.OTHER_ATTR_CHECK then
        local sample, flagged = 0, 0
        for i = 1, math.min(#all, 200) do
            sample = sample + 1
            if attrTaken(all[i]) then flagged = flagged + 1 end
        end
        if sample >= 5 and flagged / sample > 0.5 then attrIgnore = true end
    end
    refreshTaken(true)

    -- kalau tidak ada satu pun pohon yang terdeteksi berdaun, berarti game ini memakai bentuk daun lain
    -- (mis. texture/mesh di batang) -> cek daun dinonaktifkan otomatis supaya tidak semua pohon terlewati
    leafIgnore = false
    if CONFIG.LEAF_CHECK and leafOn then
        local sample, leafy = 0, 0
        for i = 1, math.min(#all, 300) do
            sample = sample + 1
            if countLeaves(all[i]) > 0 then leafy = leafy + 1 end
            if i % 100 == 0 then task.wait() end
        end
        if sample >= 5 and leafy == 0 then leafIgnore = true end
    end

    -- 2. pilih sesuai mode (selalu berpusat di koordinat yang ditandai pada mode "coord")
    local r = root()
    local playerPos = r and r.Position
    local rayRef = (mode == "coord" and coordPos) or playerPos
    local ref = rayRef or Vector3.zero
    local isBlocked = makeBlockedCheck(walls, rayRef)
    local outside = 0
    local selected = {}
    for _, t in ipairs(all) do
        local ok = (mode == "map") or (coordPos ~= nil and flatDist(posOf(t), coordPos) <= radius)
        if ok and isBlocked(posOf(t)) then
            ok = false
            outside = outside + 1
        end
        if ok then table.insert(selected, t) end
    end

    -- 3. beri nomor pohon yang belum bernomor (terdekat dari titik acuan = nomor kecil)
    local fresh = {}
    for _, t in ipairs(selected) do
        if not treeId[t] then table.insert(fresh, t) end
    end
    table.sort(fresh, function(a, b)
        return flatDist(posOf(a), ref) < flatDist(posOf(b), ref)
    end)
    for _, t in ipairs(fresh) do
        treeId[t] = nextId
        nextId = nextId + 1
        treeH0[t] = treeHeight(t)
        treeUp0[t] = treeUp(t)
    end

    -- 4. pohon aktif (belum selesai, terlihat, belum tumbang, masih berdaun)
    local now = os.clock()
    local active = {}
    local noLeaf = 0
    for i, t in ipairs(selected) do
        if i % 200 == 0 then task.wait() end
        local doneAt = doneTrees[t]
        if doneAt and now >= doneAt then doneTrees[t] = nil doneAt = nil end
        if not doneAt and treeVisible(t) and not isFelled(t) then
            if hasLeaves(t, true) then
                table.insert(active, t)
            else
                noLeaf = noLeaf + 1                  -- tanpa daun: tidak masuk daftar target
            end
        end
    end
    areaTrees = active

    rebuildCandidates()
    updateMarks()
    local leafInfo = leafIgnore and "daun: tak terdeteksi (cek daun nonaktif)"
        or ((CONFIG.LEAF_CHECK and leafOn) and ("tanpa daun: %d"):format(noLeaf) or "cek daun: OFF")
    setStatus(("%s: %d pohon | dikecualikan: %d | dipakai player lain: %d | di luar batas: %d | %s | akan ditebang: %d")
        :format(mode == "map" and "Seluruh map" or "Dekat koordinat",
            #areaTrees, countExcludedInArea(), countTakenInArea(), outside, leafInfo, #trees))
end

local function scanTrees()
    if scanning then return end
    if mode == "coord" and not coordPos then
        setStatus("Pilih koordinat dulu (tombol PILIH KOORDINAT).")
        return
    end
    scanning = true
    local ok, err = pcall(doScan)
    scanning = false
    if not ok then
        warn("scanTrees error:", err)
        setStatus("Scan gagal, coba lagi.")
    end
end

local function finishTree(tree, ttl)
    doneTrees[tree] = os.clock() + (ttl or CONFIG.DONE_EXPIRE)   -- waktu sampai pohon boleh dipilih lagi
    removeMark(tree)
    for i = #trees, 1, -1 do
        if trees[i] == tree then table.remove(trees, i) end
    end
end

-- pohon terdekat yang belum selesai, tidak dikecualikan, masih berdaun, dan tidak sedang dipakai player lain
local function nextTree()
    local r = root()
    if not r then return end
    local best, bd
    local bare = {}
    for _, t in ipairs(trees) do
        if t.Parent and not doneTrees[t] and not isExcluded(t) then
            if not hasLeaves(t) then
                table.insert(bare, t)                -- daunnya sudah habis: keluarkan dari daftar
            else
                local d = flatDist(posOf(t), r.Position)
                if (not bd or d < bd) and not isTaken(t) then best, bd = t, d end
            end
        end
    end
    for _, t in ipairs(bare) do finishTree(t, CONFIG.FELLED_EXPIRE) end  -- dicek lagi nanti kalau daun tumbuh
    return best
end

----------------------------------------------------------------
-- Pergerakan WASD (kamera menghadap target, tahan W, lompat/geser saat nyangkut)
----------------------------------------------------------------
local function setCam(on)
    local cam = camera()
    if on then
        if cam.CameraType == Enum.CameraType.Custom then
            cam.CameraType = Enum.CameraType.Scriptable
            camByUs = true
        end
    else
        if camByUs then
            cam.CameraType = Enum.CameraType.Custom
            camByUs = false
        end
    end
end

local function walkDirect(target, stopDist, timeout, abortFn)
    local t0 = os.clock()
    local r0 = root()
    local lastPos, lastCheck = r0 and r0.Position, os.clock()
    local stuck = 0
    while running and os.clock() - t0 < timeout do
        local r = root()
        if not r then break end
        local flat = Vector3.new(target.X - r.Position.X, 0, target.Z - r.Position.Z)
        if flat.Magnitude <= stopDist then break end
        if abortFn and abortFn() then break end

        local dir = flat.Unit
        camera().CFrame = CFrame.lookAt(r.Position - dir * 10 + Vector3.new(0, 6, 0), r.Position + dir * 10)
        key(Enum.KeyCode.W, true)

        if os.clock() - lastCheck > 0.7 then
            if lastPos and (r.Position - lastPos).Magnitude < 1 then
                stuck = stuck + 1
                tap(Enum.KeyCode.Space, 0.1)                       -- lompat
                local side = (stuck % 2 == 0) and Enum.KeyCode.A or Enum.KeyCode.D
                key(side, true) task.wait(0.35) key(side, false)   -- geser
            end
            lastPos, lastCheck = r.Position, os.clock()
        end
        RunService.RenderStepped:Wait()
    end
    key(Enum.KeyCode.W, false)
end

local function walkTo(target, stopDist, timeout, abortFn)
    stopDist = stopDist or 4
    timeout = timeout or 25
    setCam(true)
    local ok, err = pcall(function()
        local r = root()
        if CONFIG.USE_PATHFINDING and r and flatDist(r.Position, target) > 15 then
            local path = PathfindingService:CreatePath({AgentRadius = 2, AgentHeight = 5, AgentCanJump = true})
            local okp = pcall(function() path:ComputeAsync(r.Position, target) end)
            if okp and path.Status == Enum.PathStatus.Success then
                local t0 = os.clock()
                for i, wp in ipairs(path:GetWaypoints()) do
                    if not running or os.clock() - t0 > timeout then break end
                    if abortFn and abortFn() then return end
                    if i > 1 then
                        if wp.Action == Enum.PathWaypointAction.Jump then tap(Enum.KeyCode.Space, 0.1) end
                        walkDirect(wp.Position, 3, 6, abortFn)
                    end
                end
            end
        end
        walkDirect(target, stopDist, timeout, abortFn)
    end)
    if not ok then warn("walkTo error:", err) end
    releaseAll()
    setCam(false)
end

----------------------------------------------------------------
-- Deteksi tombol "Chop" & "Stop Chopping"
----------------------------------------------------------------
local function scanGuiText(match)
    local pg = lp:FindFirstChildOfClass("PlayerGui")
    if not pg then return false end
    for _, d in ipairs(pg:GetDescendants()) do
        if (d:IsA("TextButton") or d:IsA("TextLabel")) and d.Text ~= "" then
            if match(d.Text:lower()) and guiShown(d, pg) then return true end
        end
    end
    return false
end

local function isStopText(s) return s:find(CONFIG.STOP_TEXT, 1, true) ~= nil end
local function isChopText(s) return s:find("chop", 1, true) ~= nil and s:find("stop", 1, true) == nil end

local chopCache, chopCacheAt = false, 0
local function chopButtonVisible()                 -- tombol "Chop" (bukan "Stop Chopping")
    local now = os.clock()
    if now - chopCacheAt < 0.15 then return chopCache end
    chopCacheAt = now
    chopCache = scanGuiText(isChopText)
    return chopCache
end

local stopCache, stopCacheAt = false, 0
local function stopButtonVisible()                 -- tombol "Stop Chopping" (muncul selama menebang)
    local now = os.clock()
    if now - stopCacheAt < 0.1 then return stopCache end
    stopCacheAt = now
    stopCache = scanGuiText(isStopText)
    return stopCache
end

local function waitButton(t)
    local t0 = os.clock()
    repeat
        chopCacheAt = 0
        if chopButtonVisible() then return true end
        task.wait(0.1)
    until os.clock() - t0 >= t or not running
    return false
end

----------------------------------------------------------------
-- Chop (F ditekan 1 kali, selesai otomatis saat "Stop Chopping" hilang)
----------------------------------------------------------------
-- Dekati pohon sampai tombol "Chop" muncul, dibatasi reachTimeout detik.
-- Urutan: mendekat bertahap (7 -> 5 -> 3.5 -> 2.5 -> 1.5 stud), lalu memutari pohon.
-- Berhenti lebih awal kalau pohon tumbang / dikecualikan / sudah dipakai player lain.
local function approachTree(tree, id)
    local deadline = os.clock() + reachTimeout
    local function left() return deadline - os.clock() end

    -- pohon tidak valid lagi (tumbang / dikecualikan / dipakai player lain); di-cache 0.25 dtk agar ringan
    local invCache, invAt = false, 0
    local function invalid()
        local now = os.clock()
        if now - invAt < 0.25 then return invCache end
        invAt = now
        invCache = isFelled(tree) or isExcluded(tree) or not hasLeaves(tree) or isTaken(tree)
        return invCache
    end
    local function abort()
        return invalid() or chopButtonVisible()
    end

    local p = posOf(tree)
    if not p then return false end
    invAt = 0
    if invalid() then return false end
    if waitButton(0.3) then return true end

    -- 1. mendekat bertahap
    for _, d in ipairs({CONFIG.CHOP_DISTANCE, 5, 3.5, 2.5, 1.5}) do
        if not running or left() <= 0 then break end
        setStatus(("Mendekati pohon #%d (sisa %ds)..."):format(id, math.max(0, math.floor(left()))))
        walkTo(p, d, math.min(left(), 12), abort)
        invAt = 0
        if invalid() then return false end
        if waitButton(0.5) then return true end
    end

    -- 2. putari pohon (posisi chop susah dijangkau dari satu sisi)
    local r = root()
    local startAng = r and math.atan2(r.Position.Z - p.Z, r.Position.X - p.X) or 0
    local steps = 8
    for k = 1, steps do
        if not running or left() <= 0 then break end
        local ang = startAng + k * (2 * math.pi / steps)
        local pt = Vector3.new(p.X + math.cos(ang) * 4, p.Y, p.Z + math.sin(ang) * 4)
        setStatus(("Pohon #%d: memutar mencari posisi chop (%d/%d, sisa %ds)"):format(id, k, steps, math.max(0, math.floor(left()))))
        walkTo(pt, 2, math.min(left(), 6), abort)
        invAt = 0
        if invalid() then return false end
        if waitButton(0.4) then return true end
        walkTo(p, 2, math.min(left(), 4), abort)
        invAt = 0
        if invalid() then return false end
        if waitButton(0.4) then return true end
    end
    return waitButton(0.2)
end

local function chopTreeInner(tree)
    local id = treeId[tree] or 0
    setStatus(("Menuju pohon #%d..."):format(id))

    local reached = approachTree(tree, id)
    if not running then return end
    if isExcluded(tree) then return end            -- baru dikecualikan: batalkan, jangan ditandai selesai
    if not reached then
        if isFelled(tree) then
            finishTree(tree, CONFIG.FELLED_EXPIRE)  -- sudah tumbang (mungkin oleh player lain)
        elseif not hasLeaves(tree, true) then
            setStatus(("Pohon #%d tidak punya daun, dilewati"):format(id))
            finishTree(tree, CONFIG.FELLED_EXPIRE)  -- dicek lagi nanti kalau daun tumbuh
        elseif isTaken(tree) then
            setStatus(("Pohon #%d sedang ditebang player lain, dilewati"):format(id))
            task.wait(0.5)
            finishTree(tree, CONFIG.OTHER_EXPIRE)   -- dicek lagi nanti kalau player lain sudah pergi
        else
            setStatus(("Pohon #%d tidak terjangkau (batas %d dtk), dilewati"):format(id, reachTimeout))
            task.wait(0.8)
            finishTree(tree, CONFIG.DONE_EXPIRE)
        end
        return
    end

    currentTree = tree                              -- mulai dari sini pohon ini milik kita
    tap(CONFIG.CHOP_KEY, 0.05)                      -- F cukup 1 kali
    setStatus(("Chop #%d (F x1), menunggu tombol Stop Chopping..."):format(id))

    local start = os.clock()
    local lastTap = start
    local retries = 0
    local sawStop = false                           -- tombol "Stop Chopping" sudah pernah terlihat
    local goneSince = nil                           -- sejak kapan tombol itu hilang
    local finished = false

    while running do
        if isExcluded(tree) then return end
        if isFelled(tree) or not hasLeaves(tree) then   -- daun hilang selama menebang = pohon sudah tumbang
            finished = true
            break
        end

        local now = os.clock()
        if now - start > CONFIG.SAFETY_MAX_CHOP then
            setStatus(("Pohon #%d: melewati batas pengaman %d dtk"):format(id, CONFIG.SAFETY_MAX_CHOP))
            break
        end

        if stopButtonVisible() then
            sawStop = true
            goneSince = nil
            setStatus(("Menebang #%d... (menunggu Stop Chopping hilang)"):format(id))
        elseif sawStop then
            -- "Stop Chopping" sudah hilang -> selesai (jeda 0.3 dtk supaya tidak salah baca saat berkedip)
            goneSince = goneSince or now
            if now - goneSince >= 0.3 then
                finished = true
                break
            end
        elseif now - lastTap > CONFIG.START_GRACE then
            -- tombol Stop Chopping tidak muncul setelah F: coba tekan F lagi, kalau tetap tidak, lewati
            if retries < CONFIG.START_RETRIES and chopButtonVisible() then
                retries = retries + 1
                tap(CONFIG.CHOP_KEY, 0.05)
                lastTap = os.clock()
            else
                setStatus(("Pohon #%d: Stop Chopping tidak muncul, dilewati"):format(id))
                break
            end
        end
        task.wait(0.1)
    end

    -- selesai menebang: tunggu jeda (pengaturan "Jeda setelah tebang"), lalu aksi berikutnya
    if finished and running and not isExcluded(tree) then
        setStatus(("Pohon #%d selesai, jeda %.1f dtk..."):format(id, afterChopDelay))
        task.wait(afterChopDelay)
        if CONFIG.PICKUP_ENABLED and running and not isExcluded(tree) then
            setStatus(("Pohon #%d: ambil kayu (F x1)..."):format(id))
            tap(CONFIG.CHOP_KEY, 0.05)
            task.wait(0.6)
        end
    end

    finishTree(tree, finished and CONFIG.FELLED_EXPIRE or CONFIG.DONE_EXPIRE)   -- hapus marker & pindah ke pohon lain
end

local function chopTree(tree)
    chopTreeInner(tree)
    currentTree = nil
end

----------------------------------------------------------------
-- Loop utama
----------------------------------------------------------------
local function mainLoop()
    if mode == "coord" and not coordPos then
        setStatus("Pilih koordinat dulu (tombol PILIH KOORDINAT).")
        running = false
        setRunUI(false)
        return
    end
    scanTrees()

    while running do
        if not root() then
            task.wait(1)
        else
            pruneMarks()
            refreshMarkStates()
            if needRescan then needRescan = false scanTrees() end

            local target = nextTree()
            if target then
                if isFelled(target) or not hasLeaves(target, true) then
                    -- sudah tumbang / tanpa daun (mis. ditebang player lain): jangan ditargetkan
                    finishTree(target, CONFIG.FELLED_EXPIRE)
                else
                    chopTree(target)
                end
            elseif running then
                -- masih ada pohon di daftar tapi semuanya sedang dipakai player lain -> tunggu sebentar
                local waiting = 0
                for _, t in ipairs(trees) do
                    if t.Parent and not doneTrees[t] and not isExcluded(t) then waiting = waiting + 1 end
                end
                if waiting > 0 then
                    setStatus(("%d pohon sedang ditebang player lain, menunggu..."):format(waiting))
                    task.wait(1)
                else
                    setStatus("Pohon yang ditandai habis, scan ulang di area yang ditandai...")
                    task.wait(0.5)
                    scanTrees()
                    if #trees == 0 and running then
                        -- Area kosong: kembali ke titik koordinat yang ditandai (supaya pohon di sekitarnya
                        -- ter-load oleh game / StreamingEnabled), lalu scan ulang tetap berpusat di koordinat itu
                        local r = root()
                        if mode == "coord" and coordPos and r and flatDist(r.Position, coordPos) > 8 then
                            setStatus("Area kosong, kembali ke titik koordinat yang ditandai...")
                            walkTo(coordPos, 4, 40)
                            if running then
                                task.wait(1)
                                scanTrees()
                            end
                        end
                    end
                    if #trees == 0 and running then
                        setStatus("Tidak ada pohon tersedia di area yang ditandai, menunggu pohon muncul lagi...")
                        task.wait(3)
                    end
                end
            end
        end
        task.wait()
    end
    currentTree = nil
    releaseAll()
    setCam(false)
end

----------------------------------------------------------------
-- Tombol & input
----------------------------------------------------------------
local function toggleRun()
    if not running then
        running = true
        setRunUI(true)
        task.spawn(mainLoop)
    else
        running = false
        releaseAll()
        setCam(false)
        setRunUI(false)
        setStatus("Dihentikan")
    end
end
startBtn.MouseButton1Click:Connect(toggleRun)
miniBtn.MouseButton1Click:Connect(toggleRun)

coordBtn.MouseButton1Click:Connect(function()
    if running then setStatus("Hentikan (STOP) dulu sebelum ganti koordinat") return end
    local r = root()
    if not r then return end
    coordPos = r.Position
    drawCoordMarker()
    coordBtn.Text = "KOORDINAT [OK] (klik utk ganti)"
    if mode == "coord" then
        resetNumbering()
        setStatus("Koordinat baru disimpan, scanning...")
        task.spawn(scanTrees)
    else
        setStatus(("Koordinat disimpan (X %.0f, Z %.0f). Klik TANDAI TERDEKAT KOORDINAT."):format(coordPos.X, coordPos.Z))
    end
end)

mapBtn.MouseButton1Click:Connect(function()
    if running then setStatus("Hentikan (STOP) dulu sebelum ganti mode") return end
    if scanning then return end
    mode = "map"
    refreshModeButtons()
    resetNumbering()
    setStatus("Menandai seluruh pohon di map...")
    task.spawn(scanTrees)
end)

nearBtn.MouseButton1Click:Connect(function()
    if running then setStatus("Hentikan (STOP) dulu sebelum ganti mode") return end
    if scanning then return end
    if not coordPos then setStatus("Pilih koordinat dulu (tombol PILIH KOORDINAT).") return end
    mode = "coord"
    refreshModeButtons()
    resetNumbering()
    setStatus("Menandai pohon terdekat koordinat...")
    task.spawn(scanTrees)
end)

local function refreshPosBtn()
    posBtn.Text = "DETEKSI POSISI PLAYER: " .. (otherPosOn and "ON" or "OFF")
    posBtn.BackgroundColor3 = otherPosOn and COLORS.accent or COLORS.field
    posBtn.TextColor3 = otherPosOn and Color3.fromRGB(10, 30, 15) or Color3.new(1, 1, 1)
end
refreshPosBtn()

posBtn.MouseButton1Click:Connect(function()
    otherPosOn = not otherPosOn
    refreshPosBtn()
    refreshTaken(true)
    lastMarkRefresh = 0
    refreshMarkStates()
    setStatus(otherPosOn
        and "Deteksi player lain berdasarkan posisi: ON"
        or  "Deteksi player lain berdasarkan posisi: OFF (pohon tetap ditebang walau ada player lain di dekatnya)")
end)

local function refreshLeafBtn()
    leafBtn.Text = "CEK DAUN POHON: " .. (leafOn and "ON" or "OFF")
    leafBtn.BackgroundColor3 = leafOn and COLORS.accent or COLORS.field
    leafBtn.TextColor3 = leafOn and Color3.fromRGB(10, 30, 15) or Color3.new(1, 1, 1)
end
refreshLeafBtn()

leafBtn.MouseButton1Click:Connect(function()
    leafOn = not leafOn
    refreshLeafBtn()
    leafCache = setmetatable({}, {__mode = "k"})
    if running then
        needRescan = true
    elseif #areaTrees > 0 or next(treeId) then
        task.spawn(scanTrees)
    end
    setStatus(leafOn
        and "Cek daun: ON (pohon tanpa daun dilewati)"
        or  "Cek daun: OFF (semua pohon ditebang walau tanpa daun)")
end)

exBox.FocusLost:Connect(function()
    excluded = parseExclusions(exBox.Text)
    rebuildCandidates()
    updateMarks()
    local cnt = 0
    for _ in pairs(excluded) do cnt = cnt + 1 end
    setStatus(("Pengecualian diperbarui: %d nomor | akan ditebang: %d"):format(cnt, #trees))
end)

radiusBox.FocusLost:Connect(function()
    local n = tonumber(radiusBox.Text)
    if n and n >= 5 and n <= 5000 then
        radius = n
        if coordPos then drawCoordMarker() end
        if mode == "coord" then
            if running then needRescan = true else task.spawn(scanTrees) end
        end
    else
        radiusBox.Text = tostring(radius)
    end
end)

chopBox.FocusLost:Connect(function()
    local n = tonumber(chopBox.Text)
    if n and n >= 0 and n <= 60 then
        afterChopDelay = n
    else
        chopBox.Text = tostring(afterChopDelay)
    end
end)

reachBox.FocusLost:Connect(function()
    local n = tonumber(reachBox.Text)
    if n and n >= 5 and n <= 180 then
        reachTimeout = n
    else
        reachBox.Text = tostring(reachTimeout)
    end
end)

local function stopAll()
    running = false
    currentTree = nil
    releaseAll()
    setCam(false)
    clearTreeMarks()
    clearCoordMarker()
    for _, c in ipairs(connections) do pcall(function() c:Disconnect() end) end
    connections = {}
    pcall(function() gui:Destroy() end)
end

closeBtn.MouseButton1Click:Connect(stopAll)
env.__AutoChopStop = stopAll
