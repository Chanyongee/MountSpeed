-- Mount Speed
-- 용 조련술로 비행 중일 때만 화면 정가운데에 속도를 가로 막대 + 작은 숫자로 표시합니다.
--
-- 성능 원칙
--   1. OnUpdate 를 쓰지 않는다. OnUpdate 는 화면 주사율만큼 호출되므로(144fps면 초당 144회)
--      즉시 return 하더라도 Lua 호출 비용이 매 프레임 발생한다. 대신 C_Timer 티커로
--      호출 횟수 자체를 고정한다.
--   2. 숨어 있을 때는 상태 판정 티커(0.3초) 하나만 돈다.
--   3. 표시 중에도 값이 실제로 바뀐 요소만 건드린다.
--   4. 색/색상코드 문자열은 로드 시점에 전부 미리 계산해 둔다.
--
-- 주의: GetUnitSpeed 는 12.0 의 secret value 보호 대상이라 쓰지 않는다. 아래 CurrentSpeed 참고.

local ADDON, ns = ...

-- 자주 쓰는 전역은 지역 변수로 캐시 (전역 테이블 조회 비용 제거)
local C_Timer, floor, max, format = C_Timer, math.floor, math.max, string.format

local BASE_SPEED = BASE_MOVEMENT_SPEED or 7   -- 100% = 초당 7야드
local STATE_INTERVAL = 0.3                    -- 표시 여부 판정 주기
local COLOR_STEPS = 32                        -- 활공 그라데이션 양자화 단계
local BAR_STEPS = 256                         -- 막대 길이 양자화 단계 (1픽셀 이하 변화 무시)
local DB_VERSION = 3
local TEXT_GAP = 7                            -- 막대와 숫자 사이 간격

local defaults = {
    point      = "CENTER",
    relPoint   = "CENTER",
    x          = 0,
    y          = 0,
    locked     = true,
    alwaysShow = false,   -- 조건과 무관하게 항상 표시 (위치 잡을 때용)
    showPeak   = true,    -- 막대 위에 최고 속도 표식
    scale      = 1,
    fontSize   = 14,      -- 오른쪽 숫자 크기
    barWidth   = 190,
    barHeight  = 14,
    drawRate   = 0.05,    -- 표시 중 갱신 주기 (초)
    minSpeed   = 0,       -- 이 속도(야드/초) 미만이면 숨김. 0 = 사용 안 함
    groundMax  = 400,     -- 지상/일반 비행: 막대가 가득 차는 기준 (%)
    glideMin   = 10,      -- 활공: 막대 시작 기준 (야드/초)
    glideMax   = 100,     -- 활공: 막대가 가득 차는 기준 (야드/초)
}

-- 표시 방식이 바뀌면서 의미가 달라진 값들 (구버전 저장값을 버림)
local resetOnUpgrade = {
    "fontSize", "barWidth", "barHeight", "groundMax",
    "point", "relPoint", "x", "y",   -- 막대가 화면 정중앙에 오도록 위치도 초기화
}

local db
local peakT = 0
local isSky = false      -- 상태 판정 결과 캐시 (그리기 루프가 재사용)

----------------------------------------------------------------------
-- 속도 / 상태 읽기
----------------------------------------------------------------------
-- 속도의 유일한 출처.
--
-- 12.0 부터 GetUnitSpeed("player") 는 secret number 를 돌려준다. 애드온이 그 값으로
-- 산술 연산을 하면 "attempt to perform numeric conversion on a secret number value"
-- 오류가 난다. 그래서 이 애드온은 GetUnitSpeed 를 아예 쓰지 않는다.
-- C_PlayerInfo.GetGlidingInfo() 의 forwardSpeed 는 평범한 숫자라 그대로 쓸 수 있다.
local GetGlidingInfo = C_PlayerInfo and C_PlayerInfo.GetGlidingInfo

-- 현재 속도(야드/초)와 활공 여부.
-- 활공 중이 아니면 읽을 수 있는 속도가 없으므로 0 을 돌려준다.
local function CurrentSpeed()
    if GetGlidingInfo then
        local isGliding, _, forwardSpeed = GetGlidingInfo()
        if isGliding then
            return forwardSpeed or 0, true
        end
    end
    return 0, false
end

-- 표시 조건: 실제로 활공 중일 때.
-- 속도를 읽을 수 있는 유일한 상태이기도 하고, 도보/땅 탈것/일반 비행은 자연히 제외된다.
local function IsSkyriding()
    local _, gliding = CurrentSpeed()
    return gliding
end

----------------------------------------------------------------------
-- 색상 (전부 로드 시점에 계산)
----------------------------------------------------------------------
local function Hex(r, g, b)
    return format("%02x%02x%02x", floor(r * 255 + 0.5), floor(g * 255 + 0.5), floor(b * 255 + 0.5))
end

local function Clamp01(v)
    if v < 0 then return 0 elseif v > 1 then return 1 end
    return v
end

-- 지상 / 일반 비행: 단계별 색. 5번째 칸은 로드 시 채우는 색상 코드 문자열.
local GROUND_TIERS = {
    {       100, 1.00, 1.00, 1.00 },   -- 흰색: 도보
    {       200, 0.30, 1.00, 0.30 },   -- 초록: 일반 탈것
    {       310, 0.30, 0.70, 1.00 },   -- 파랑: 비행/질주
    {       500, 0.85, 0.45, 1.00 },   -- 보라
    { math.huge, 1.00, 0.60, 0.10 },   -- 주황
}
for i = 1, #GROUND_TIERS do
    local tier = GROUND_TIERS[i]
    tier[5] = Hex(tier[2], tier[3], tier[4])
end

local function GroundTier(pct)
    for i = 1, #GROUND_TIERS do
        local tier = GROUND_TIERS[i]
        if pct <= tier[1] then return i, tier end
    end
end

-- 활공: glideMin ~ glideMax 구간을 속도계처럼 펼친 그라데이션
local GLIDE_STOPS = {
    { 0.00, 0.55, 0.65, 0.85 },   -- 청회색: 실속 직전
    { 0.25, 0.30, 0.85, 1.00 },   -- 하늘색
    { 0.50, 0.35, 1.00, 0.45 },   -- 초록
    { 0.75, 1.00, 0.92, 0.30 },   -- 노랑
    { 0.90, 1.00, 0.60, 0.15 },   -- 주황
    { 1.00, 1.00, 0.30, 0.25 },   -- 빨강: 최고 속도
}

local function Interpolate(t)
    for i = 1, #GLIDE_STOPS - 1 do
        local a, b = GLIDE_STOPS[i], GLIDE_STOPS[i + 1]
        if t <= b[1] then
            local span = b[1] - a[1]
            local f = (span > 0) and ((t - a[1]) / span) or 0
            return a[2] + (b[2] - a[2]) * f,
                   a[3] + (b[3] - a[3]) * f,
                   a[4] + (b[4] - a[4]) * f
        end
    end
    local last = GLIDE_STOPS[#GLIDE_STOPS]
    return last[2], last[3], last[4]
end

-- 실행 중에는 보간도, 색상 문자열 생성도 하지 않고 이 표에서 꺼내 쓴다.
local GLIDE_R, GLIDE_G, GLIDE_B, GLIDE_HEX = {}, {}, {}, {}
for q = 0, COLOR_STEPS do
    local r, g, b = Interpolate(q / COLOR_STEPS)
    local i = q + 1
    GLIDE_R[i], GLIDE_G[i], GLIDE_B[i], GLIDE_HEX[i] = r, g, b, Hex(r, g, b)
end

----------------------------------------------------------------------
-- 프레임
----------------------------------------------------------------------
local frame = CreateFrame("Frame", "MountSpeedFrame", UIParent)
frame:SetFrameStrata("HIGH")
frame:SetClampedToScreen(true)
frame:SetMovable(true)
frame:Hide()

-- 이동 모드에서만 보이는 배경
local dragBG = frame:CreateTexture(nil, "BACKGROUND", nil, -2)
dragBG:SetAllPoints()
dragBG:SetColorTexture(0.2, 0.6, 1, 0.25)
dragBG:Hide()

-- 막대 테두리 겸 배경
local barBG = frame:CreateTexture(nil, "BACKGROUND")
barBG:SetColorTexture(0, 0, 0, 0.75)

local bar = CreateFrame("StatusBar", nil, frame)
bar:SetPoint("CENTER", frame, "CENTER", 0, 0)
bar:SetMinMaxValues(0, 1)
bar:SetValue(0)

local barTex = bar:CreateTexture(nil, "ARTWORK")
barTex:SetColorTexture(1, 1, 1, 1)
bar:SetStatusBarTexture(barTex)

barBG:SetPoint("TOPLEFT", bar, "TOPLEFT", -1, 1)
barBG:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 1, -1)

-- 막대 안쪽 눈금 (25% 간격)
local ticks = {}
for i = 1, 3 do
    local t = bar:CreateTexture(nil, "OVERLAY", nil, 1)
    t:SetColorTexture(0, 0, 0, 0.35)
    ticks[i] = t
end

-- 최고 속도 표식
local peakMark = bar:CreateTexture(nil, "OVERLAY", nil, 2)
peakMark:SetColorTexture(1, 1, 1, 0.9)
peakMark:Hide()

-- 숫자는 막대 오른쪽에 붙되 프레임 크기에는 포함하지 않는다.
-- 그래야 막대 자체가 화면 정중앙에 온다.
local valueText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
valueText:SetPoint("LEFT", bar, "RIGHT", TEXT_GAP, 0)
valueText:SetJustifyH("LEFT")

----------------------------------------------------------------------
-- 레이아웃
----------------------------------------------------------------------
local function ApplyLayout()
    local path = valueText:GetFont() or "Fonts\\FRIZQT__.TTF"
    valueText:SetFont(path, db.fontSize, "OUTLINE")

    bar:SetSize(db.barWidth, db.barHeight)
    for i = 1, #ticks do
        ticks[i]:ClearAllPoints()
        ticks[i]:SetSize(1, db.barHeight)
        ticks[i]:SetPoint("LEFT", bar, "LEFT", db.barWidth * (i * 0.25), 0)
    end
    peakMark:SetSize(2, db.barHeight)

    frame:SetSize(db.barWidth, max(db.barHeight + 4, db.fontSize + 6))
end

local function ApplyPosition()
    frame:ClearAllPoints()
    frame:SetPoint(db.point, UIParent, db.relPoint, db.x, db.y)
    frame:SetScale(db.scale)
end

local function ApplyLock()
    frame:EnableMouse(not db.locked)
    if db.locked then
        frame:RegisterForDrag()
        dragBG:Hide()
    else
        frame:RegisterForDrag("LeftButton")
        dragBG:Show()
    end
end

frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()

    -- 드래그 후 앵커가 어디로 잡히든, 항상 화면 중앙 기준 오프셋으로 환산해 저장한다.
    -- 그래야 설정 창의 X/Y 값과 의미가 일치한다.
    local fs, us = self:GetEffectiveScale(), UIParent:GetEffectiveScale()
    local cx, cy = self:GetCenter()
    local px, py = UIParent:GetCenter()
    db.point, db.relPoint = "CENTER", "CENTER"
    db.x = cx - px * us / fs
    db.y = cy - py * us / fs

    self:ClearAllPoints()
    self:SetPoint("CENTER", UIParent, "CENTER", db.x, db.y)

    if ns.RefreshOptions then ns.RefreshOptions() end
end)

----------------------------------------------------------------------
-- 그리기 (표시 중일 때만 도는 티커)
----------------------------------------------------------------------
local drawTicker
local lastQuant, lastPct, lastColor, lastPeak
local curHex

local function Draw()
    local speed = CurrentSpeed()
    local pct = speed / BASE_SPEED * 100

    -- 막대 채움 비율과 색.
    -- lastColor 는 색이 실제로 바뀔 때만 갱신한다.
    -- 활공은 양수(1~33), 지상은 음수(-1~-5) 인덱스라 서로 구분된다.
    local t
    if isSky then
        -- 용 조련술 중에는 정지 비행이든 활공이든 같은 눈금을 써야 값이 튀지 않는다.
        local lo, hi = db.glideMin, db.glideMax
        t = (hi > lo) and Clamp01((speed - lo) / (hi - lo)) or 0

        local q = floor(t * COLOR_STEPS) + 1
        if q ~= lastColor then
            lastColor = q
            curHex = GLIDE_HEX[q]
            bar:SetStatusBarColor(GLIDE_R[q], GLIDE_G[q], GLIDE_B[q])
            lastPct = nil   -- 숫자 색도 따라가야 하므로 다시 그리게 한다
        end
    else
        t = Clamp01(pct / db.groundMax)
        local i, tier = GroundTier(pct)
        if -i ~= lastColor then
            lastColor = -i
            curHex = tier[5]
            bar:SetStatusBarColor(tier[2], tier[3], tier[4])
            lastPct = nil
        end
    end

    -- 막대는 1픽셀보다 작은 변화를 반영할 필요가 없다
    local quant = floor(t * BAR_STEPS)
    if quant ~= lastQuant then
        lastQuant = quant
        bar:SetValue(t)
    end

    -- 최고 속도 표식: 기록이 갱신될 때만 위치를 옮긴다
    if db.showPeak then
        if t > peakT then
            peakT = t
        end
        if peakT > 0 and peakT ~= lastPeak then
            lastPeak = peakT
            peakMark:ClearAllPoints()
            peakMark:SetPoint("LEFT", bar, "LEFT", db.barWidth * peakT - 1, 0)
            peakMark:Show()
        end
    elseif lastPeak then
        lastPeak = nil
        peakMark:Hide()
    end

    -- 오른쪽 숫자: 정수 퍼센트가 바뀔 때만 문자열을 만든다
    local ipct = floor(pct + 0.5)
    if ipct ~= lastPct then
        lastPct = ipct
        valueText:SetFormattedText("|cff%s%d%%|r", curHex, ipct)
    end
end

local function StopDraw()
    if drawTicker then
        drawTicker:Cancel()
        drawTicker = nil
    end
end

local function StartDraw()
    if drawTicker then return end
    lastQuant, lastPct, lastColor, lastPeak, curHex = nil, nil, nil, nil, nil
    Draw()
    drawTicker = C_Timer.NewTicker(db.drawRate, Draw)
end

local function RestartDraw()
    if drawTicker then
        StopDraw()
        StartDraw()
    end
end

----------------------------------------------------------------------
-- 표시 여부 판정 (0.3초 티커 + 관련 이벤트)
----------------------------------------------------------------------
local shown = false

local function ShouldShow()
    if db.alwaysShow or not db.locked then return true end
    if not IsSkyriding() then return false end
    if db.minSpeed > 0 and CurrentSpeed() < db.minSpeed then return false end
    return true
end

local function UpdateVisibility()
    if not db then return end

    isSky = IsSkyriding()
    local want = ShouldShow()
    if want == shown then return end

    shown = want
    peakT = 0
    peakMark:Hide()

    if want then
        frame:Show()
        StartDraw()
    else
        StopDraw()
        frame:Hide()
    end
end

local watcher = CreateFrame("Frame")
watcher:RegisterEvent("PLAYER_MOUNT_DISPLAY_CHANGED")
watcher:RegisterEvent("UNIT_ENTERED_VEHICLE")
watcher:RegisterEvent("UNIT_EXITED_VEHICLE")
watcher:RegisterEvent("UPDATE_SHAPESHIFT_FORM")
watcher:RegisterEvent("PLAYER_ENTERING_WORLD")
watcher:SetScript("OnEvent", UpdateVisibility)

----------------------------------------------------------------------
-- 로딩
----------------------------------------------------------------------
local loader = CreateFrame("Frame")
loader:RegisterEvent("ADDON_LOADED")
loader:SetScript("OnEvent", function(self, event, name)
    if name ~= ADDON then return end
    self:UnregisterEvent("ADDON_LOADED")

    MountSpeedDB = MountSpeedDB or {}
    db = MountSpeedDB
    ns.db = db

    if db.dbVersion ~= DB_VERSION then
        for _, k in ipairs(resetOnUpgrade) do
            db[k] = nil
        end
        db.dbVersion = DB_VERSION
    end

    for k, v in pairs(defaults) do
        if db[k] == nil then db[k] = v end
    end

    ApplyLayout()
    ApplyPosition()
    ApplyLock()
    UpdateVisibility()

    -- 숨어 있는 동안 도는 유일한 코드
    C_Timer.NewTicker(STATE_INTERVAL, UpdateVisibility)

    -- 설정 패널 (MountSpeed_Options.lua)
    if ns.BuildOptions then ns.BuildOptions() end
end)

----------------------------------------------------------------------
-- 설정 패널에서 쓰는 연결부
----------------------------------------------------------------------
local function ResetAll()
    for k, v in pairs(defaults) do db[k] = v end
    ApplyLayout(); ApplyPosition(); ApplyLock(); RestartDraw(); UpdateVisibility()
    if ns.RefreshOptions then ns.RefreshOptions() end
end

ns.frame            = frame
ns.defaults         = defaults
ns.ApplyLayout      = ApplyLayout
ns.ApplyPosition    = ApplyPosition
ns.ApplyLock        = ApplyLock
ns.RestartDraw      = RestartDraw
ns.UpdateVisibility = UpdateVisibility
ns.ResetAll         = ResetAll

----------------------------------------------------------------------
-- 슬래시 명령어
----------------------------------------------------------------------
local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99Mount Speed|r: " .. msg)
end

-- 숫자 옵션 공통 처리
local function SetNumber(key, arg, lo, hi, label, after)
    local v = tonumber(arg)
    if v and v >= lo and v <= hi then
        db[key] = v
        if after then after() end
        if ns.RefreshOptions then ns.RefreshOptions() end
        Print(label .. ": " .. v)
    else
        Print(format("%s: 현재 %s (입력 범위 %s ~ %s)",
            label, tostring(db[key]), tostring(lo), tostring(hi)))
    end
end

SLASH_MOUNTSPEED1 = "/mountspeed"
SLASH_MOUNTSPEED2 = "/mspeed"
SLASH_MOUNTSPEED3 = "/ms"
SlashCmdList["MOUNTSPEED"] = function(msg)
    local cmd, arg = msg:lower():match("^(%S*)%s*(.-)$")

    if cmd == "unlock" then
        db.locked = false
        ApplyLock(); UpdateVisibility()
        Print("잠금 해제. 드래그해서 위치를 옮기세요.")
    elseif cmd == "lock" then
        db.locked = true
        ApplyLock(); UpdateVisibility()
        Print("위치를 잠갔습니다.")
    elseif cmd == "always" then
        db.alwaysShow = not db.alwaysShow
        UpdateVisibility()
        Print("항상 표시: " .. (db.alwaysShow and "켜짐" or "꺼짐"))
    elseif cmd == "center" then
        db.point, db.relPoint, db.x, db.y = "CENTER", "CENTER", 0, 0
        ApplyPosition()
        Print("화면 정중앙으로 옮겼습니다.")
    elseif cmd == "peak" then
        db.showPeak = not db.showPeak
        Print("최고 속도 표식: " .. (db.showPeak and "켜짐" or "꺼짐"))
    elseif cmd == "rate" then
        SetNumber("drawRate", arg, 0.02, 0.5, "갱신 주기(초)", RestartDraw)
    elseif cmd == "minspeed" then
        SetNumber("minSpeed", arg, 0, 200, "최소 표시 속도(yd/s, 0=끔)")
    elseif cmd == "width" then
        SetNumber("barWidth", arg, 60, 600, "막대 길이", ApplyLayout)
    elseif cmd == "height" then
        SetNumber("barHeight", arg, 4, 60, "막대 높이", ApplyLayout)
    elseif cmd == "size" then
        SetNumber("fontSize", arg, 8, 40, "숫자 크기", ApplyLayout)
    elseif cmd == "scale" then
        SetNumber("scale", arg, 0.3, 5, "전체 크기", ApplyPosition)
    elseif cmd == "groundmax" then
        SetNumber("groundMax", arg, 100, 2000, "지상 막대 최대치(%)")
    elseif cmd == "glidemin" then
        SetNumber("glideMin", arg, 1, 400, "활공 막대 하한(yd/s)")
    elseif cmd == "glidemax" then
        SetNumber("glideMax", arg, 1, 400, "활공 막대 상한(yd/s)")
    elseif cmd == "reset" then
        ResetAll()
        Print("기본값으로 되돌렸습니다.")
    elseif cmd == "" or cmd == "config" or cmd == "options" then
        if ns.OpenOptions then
            ns.OpenOptions()
        else
            Print("설정 창을 열 수 없습니다. /ms help 로 명령어를 확인하세요.")
        end
    else
        Print("명령어 목록")
        Print("  /ms                   - 설정 창 열기")
        Print("  /ms unlock | lock     - 위치 이동 잠금/해제")
        Print("  /ms always            - 조건 무시하고 항상 표시")
        Print("  /ms center            - 화면 정중앙으로 복귀")
        Print("  /ms peak              - 최고 속도 표식")
        Print("  /ms rate <0.02~0.5>   - 표시 중 갱신 주기 (초)")
        Print("  /ms minspeed <0~200>  - 이 속도 미만이면 숨김 (0=끔)")
        Print("  /ms width <60~600>    - 막대 길이")
        Print("  /ms height <4~60>     - 막대 높이")
        Print("  /ms size <8~40>       - 숫자 크기")
        Print("  /ms scale <0.3~5>     - 전체 크기")
        Print("  /ms groundmax <n>     - 지상 막대 최대치 (%)")
        Print("  /ms glidemin <n>      - 활공 막대 하한 (yd/s)")
        Print("  /ms glidemax <n>      - 활공 막대 상한 (yd/s)")
        Print("  /ms reset             - 기본값 복구")
    end
end
