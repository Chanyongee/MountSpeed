-- Mount Speed - 설정 패널
-- 게임 내 [설정] -> [애드온] -> Mount Speed 에서 위치와 표시 옵션을 바꿉니다.
-- 슬래시 명령(/ms ...) 과 같은 값을 공유하며, 어느 쪽으로 바꾸든 서로 반영됩니다.

local ADDON, ns = ...

local panel
local category
local refreshers = {}   -- 각 위젯을 db 값으로 되돌려 그리는 함수들
local updating = false  -- Refresh 중 OnTextChanged 등이 되먹임되는 것 방지

local function Refresh()
    if not panel then return end
    updating = true
    for i = 1, #refreshers do
        refreshers[i]()
    end
    updating = false
end

ns.RefreshOptions = Refresh

----------------------------------------------------------------------
-- 패널 만들기
----------------------------------------------------------------------
function ns.BuildOptions()
    if panel then return end

    local db = ns.db
    if not db then return end

    panel = CreateFrame("Frame")
    panel.name = "Mount Speed"

    local LEFT = 16
    local y = -16

    -- 공통: 한 줄짜리 컨테이너
    local function NewRow(height, indent)
        local row = CreateFrame("Frame", nil, panel)
        row:SetHeight(height)
        row:SetPoint("TOPLEFT", panel, "TOPLEFT", LEFT + (indent or 0), y)
        row:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -LEFT, y)
        y = y - height
        return row
    end

    local function AddHeader(text, first)
        local row = NewRow(first and 26 or 34)
        local fs = row:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
        fs:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 4)
        fs:SetText(text)
        return fs
    end

    local function AddText(text)
        local row = NewRow(22)
        local fs = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        fs:SetPoint("LEFT", row, "LEFT", 0, 0)
        fs:SetJustifyH("LEFT")
        fs:SetText(text)
        return fs
    end

    -- 체크박스: get/set 으로 db 와 연결
    local function AddCheck(text, get, set)
        local row = NewRow(28)

        local cb = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
        cb:SetSize(26, 26)
        cb:SetPoint("LEFT", row, "LEFT", -4, 0)

        local label = row:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        label:SetPoint("LEFT", cb, "RIGHT", 2, 0)
        label:SetText(text)

        cb:SetScript("OnClick", function(self)
            if updating then return end
            set(self:GetChecked() and true or false)
            Refresh()
        end)

        refreshers[#refreshers + 1] = function()
            cb:SetChecked(get() and true or false)
        end
        return cb
    end

    -- 숫자 입력 + 증감 버튼
    local function AddNumber(text, key, minV, maxV, step, apply)
        local row = NewRow(28)

        local label = row:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        label:SetPoint("LEFT", row, "LEFT", 0, 0)
        label:SetWidth(170)
        label:SetJustifyH("LEFT")
        label:SetText(text)

        local box = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
        box:SetSize(64, 20)
        box:SetPoint("LEFT", label, "RIGHT", 8, 0)
        box:SetAutoFocus(false)
        box:SetMaxLetters(8)

        local function Commit(value)
            local v = tonumber(value)
            if v then
                if v < minV then v = minV elseif v > maxV then v = maxV end
                db[key] = v
                if apply then apply() end
                ns.UpdateVisibility()
            end
            Refresh()
        end

        box:SetScript("OnEnterPressed", function(self)
            self:ClearFocus()
            Commit(self:GetText())
        end)
        box:SetScript("OnEscapePressed", function(self)
            self:ClearFocus()
            Refresh()
        end)
        box:SetScript("OnEditFocusLost", function(self)
            if updating then return end
            Commit(self:GetText())
        end)

        local minus = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        minus:SetSize(26, 22)
        minus:SetPoint("LEFT", box, "RIGHT", 6, 0)
        minus:SetText("-")
        minus:SetScript("OnClick", function() Commit(db[key] - step) end)

        local plus = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        plus:SetSize(26, 22)
        plus:SetPoint("LEFT", minus, "RIGHT", 2, 0)
        plus:SetText("+")
        plus:SetScript("OnClick", function() Commit(db[key] + step) end)

        refreshers[#refreshers + 1] = function()
            box:SetText(string.format("%g", db[key] or 0))
            box:SetCursorPosition(0)
        end
        return box
    end

    local function AddButton(text, width, onClick)
        local row = NewRow(32)
        local btn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        btn:SetSize(width, 24)
        btn:SetPoint("LEFT", row, "LEFT", 0, 0)
        btn:SetText(text)
        btn:SetScript("OnClick", onClick)
        return btn
    end

    ------------------------------------------------------------------
    -- 내용
    ------------------------------------------------------------------
    AddHeader("Mount Speed", true)
    AddText("용 조련술로 비행 중일 때 화면에 속도 막대를 표시합니다.")

    AddHeader("위치")
    AddText("값은 화면 정중앙 기준 오프셋입니다. X: + 오른쪽 / Y: + 위쪽")

    AddCheck("이동 모드 (마우스로 끌어서 옮기기)",
        function() return not db.locked end,
        function(checked)
            db.locked = not checked
            ns.ApplyLock()
            ns.UpdateVisibility()
        end)

    AddNumber("가로 위치 X", "x", -3000, 3000, 1, ns.ApplyPosition)
    AddNumber("세로 위치 Y", "y", -3000, 3000, 1, ns.ApplyPosition)

    AddButton("화면 정중앙으로", 140, function()
        db.point, db.relPoint, db.x, db.y = "CENTER", "CENTER", 0, 0
        ns.ApplyPosition()
        Refresh()
    end)

    AddHeader("표시")
    AddCheck("용 조련술이 아닐 때도 항상 표시",
        function() return db.alwaysShow end,
        function(checked)
            db.alwaysShow = checked
            ns.UpdateVisibility()
        end)

    AddCheck("최고 속도 표식 보이기",
        function() return db.showPeak end,
        function(checked) db.showPeak = checked end)

    AddNumber("막대 길이", "barWidth", 60, 600, 10, ns.ApplyLayout)
    AddNumber("막대 높이", "barHeight", 4, 60, 1, ns.ApplyLayout)
    AddNumber("숫자 크기", "fontSize", 8, 40, 1, ns.ApplyLayout)
    AddNumber("전체 크기 배율", "scale", 0.3, 5, 0.1, ns.ApplyPosition)

    AddHeader("속도 눈금")
    AddNumber("활공 막대 하한 (yd/s)", "glideMin", 1, 400, 1)
    AddNumber("활공 막대 상한 (yd/s)", "glideMax", 1, 400, 5)
    AddNumber("최소 표시 속도 (0=끔)", "minSpeed", 0, 200, 1)
    AddNumber("지상 막대 최대치 (%)", "groundMax", 100, 2000, 50)

    AddHeader("성능")
    AddNumber("갱신 주기 (초)", "drawRate", 0.02, 0.5, 0.01, ns.RestartDraw)

    y = y - 8
    AddButton("모든 설정 기본값으로", 180, function()
        ns.ResetAll()
        Refresh()
    end)

    panel:SetScript("OnShow", Refresh)

    -- Settings 캔버스가 호출하는 표준 콜백
    panel.OnCommit  = function() end
    panel.OnDefault = function() ns.ResetAll() end
    panel.OnRefresh = Refresh

    ------------------------------------------------------------------
    -- 등록
    ------------------------------------------------------------------
    if Settings and Settings.RegisterCanvasLayoutCategory then
        category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
        category.ID = panel.name
        Settings.RegisterAddOnCategory(category)
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panel)
    end

    Refresh()
end

----------------------------------------------------------------------
-- 설정 창 열기 (/ms)
----------------------------------------------------------------------
function ns.OpenOptions()
    if not panel then return end

    if category and Settings and Settings.OpenToCategory then
        Settings.OpenToCategory(category:GetID())
    elseif InterfaceOptionsFrame_OpenToCategory then
        -- 구버전: 첫 호출이 무시되는 버그가 있어 두 번 부른다
        InterfaceOptionsFrame_OpenToCategory(panel)
        InterfaceOptionsFrame_OpenToCategory(panel)
    end
end
