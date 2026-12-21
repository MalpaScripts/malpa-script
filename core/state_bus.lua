-- ============================================================================
-- Universal Hub v3.0 — Core: StateBus, I18n, Limits, Scheduler
-- File: core/state_bus.lua
-- ============================================================================

return function(ctx)
    local Services = ctx.Services
    local RunService = Services.RunService
    local Janitor = ctx.Janitor
    local warnf = (ctx.Utils and ctx.Utils.Warn) or function(fmt, ...)
        warn("[UniversalHub] " .. string.format(fmt, ...))
    end

    local function cloneArray(t)
        if type(table.clone) == "function" then
            return table.clone(t)
        end
        local copy = {}
        for i = 1, #t do
            copy[i] = t[i]
        end
        return copy
    end

    -- ===== 1. STATEBUS =====
    local StateBus = {
        _values = {},
        _defaults = {},
        _persist = {},
        _subs = {},
        _anySubs = {},
    }

    function StateBus:Define(key, defaultValue, persist)
        if key == nil then return end
        if self._defaults[key] == nil then
            self._defaults[key] = defaultValue
        end
        if self._values[key] == nil then
            self._values[key] = defaultValue
        end
        if persist ~= false then
            self._persist[key] = true
        end
    end

    function StateBus:Get(key, fallback)
        if key == nil then return fallback end
        local v = self._values[key]
        if v == nil then
            return fallback
        end
        return v
    end

    function StateBus:GetDefault(key)
        return self._defaults[key]
    end

    function StateBus:IsPersistent(key)
        return self._persist[key] == true
    end

    function StateBus:Set(key, value, meta)
        if key == nil then return false end
        local old = self._values[key]
        if old == value and type(value) ~= "table" then
            return false
        end
        self._values[key] = value

        local list = self._subs[key]
        if list then
            for _, fn in ipairs(cloneArray(list)) do
                local ok, err = pcall(fn, value, old, meta)
                if not ok then
                    warnf("StateBus[%s]: %s", tostring(key), tostring(err))
                end
            end
        end

        for _, fn in ipairs(cloneArray(self._anySubs)) do
            local ok, err = pcall(fn, key, value, old, meta)
            if not ok then
                warnf("StateBus[*]: %s", tostring(err))
            end
        end

        return true
    end

    function StateBus:Subscribe(key, fn, fireNow)
        if key == nil or type(fn) ~= "function" then
            return function() end
        end
        self._subs[key] = self._subs[key] or {}
        table.insert(self._subs[key], fn)

        if fireNow then
            pcall(fn, self._values[key], nil, { init = true })
        end

        return function()
            local list = self._subs[key]
            if not list then return end
            local idx = table.find(list, fn)
            if idx then
                table.remove(list, idx)
            end
        end
    end

    function StateBus:OnAny(fn)
        if type(fn) ~= "function" then
            return function() end
        end
        table.insert(self._anySubs, fn)
        return function()
            local idx = table.find(self._anySubs, fn)
            if idx then
                table.remove(self._anySubs, idx)
            end
        end
    end

    function StateBus:ExportPersistent()
        local out = {}
        for k in pairs(self._persist) do
            local v = self._values[k]
            if typeof(v) == "Color3" then
                out[k] = {
                    __color = {
                        math.floor(v.R * 255 + 0.5),
                        math.floor(v.G * 255 + 0.5),
                        math.floor(v.B * 255 + 0.5),
                    },
                }
            elseif v ~= nil then
                out[k] = v
            end
        end
        return out
    end

    function StateBus:Cleanup()
        table.clear(self._subs)
        table.clear(self._anySubs)
        table.clear(self._values)
        table.clear(self._defaults)
        table.clear(self._persist)
    end

    -- ===== 2. I18N (точечная реактивная локализация) =====
    local I18n = {
        _bindings = {},
        _unsub = nil,
    }

    function I18n.Pick(ru, en)
        return StateBus:Get("sys.lang", "ru") == "ru" and ru or (en or ru)
    end

    function I18n.Bind(aliveObj, applyFn)
        if type(applyFn) ~= "function" then return nil end
        local entry = { alive = aliveObj, apply = applyFn }
        table.insert(I18n._bindings, entry)
        local ok, err = pcall(applyFn, I18n.Pick)
        if not ok then
            warnf("I18n initial bind: %s", tostring(err))
        end
        return entry
    end

    function I18n.RefreshAll()
        for i = #I18n._bindings, 1, -1 do
            local b = I18n._bindings[i]
            local okAlive = (b.alive == nil)
                or (typeof(b.alive) == "Instance" and b.alive.Parent ~= nil)
                or (type(b.alive) == "function" and b.alive())
            if not okAlive then
                table.remove(I18n._bindings, i)
            else
                local ok, err = pcall(b.apply, I18n.Pick)
                if not ok then
                    warnf("I18n refresh: %s", tostring(err))
                end
            end
        end
    end

    function I18n.Cleanup()
        if type(I18n._unsub) == "function" then
            pcall(I18n._unsub)
            I18n._unsub = nil
        end
        table.clear(I18n._bindings)
    end

    -- ===== 3. ЧЕСТНЫЕ ОГРАНИЧЕНИЯ ROBLOX =====
    local Limits = {
        ServerGodMode = {
            ru = "Ограничение Roblox: серверный урон/скрипты урона на стороне сервера отменить нельзя. Работает только против локальных триггеров, падения и локального отката HP.",
            en = "Roblox limit: server-authoritative damage cannot be cancelled from the client. Works only on local touch hazards, fall velocity and client-side HP restore.",
        },
        SilentAim = {
            ru = "Ограничение Roblox: работает только в играх с клиентским расчётом попаданий или через локальный перехват камеры/луча. Серверная валидация хитбоксов не обходится.",
            en = "Roblox limit: only works when the game trusts client raycasts/targets or via local camera/ray hooks. Server-validated hitboxes cannot be bypassed.",
        },
        SniperJobId = {
            ru = "Ограничение Roblox: вход по UserId/JobId невозможен, если у цели закрыта приватность Presence, сервер заполнен или является приватным/резервным.",
            en = "Roblox limit: joining by UserId/JobId fails if target privacy hides Presence, or the server is full/private/reserved.",
        },
        HighlightCap = {
            ru = "Ограничение движка: Roblox одновременно рендерит ~31 Highlight. Превышение лимита скрывает лишнюю подсветку — используйте Billboard/линии для массовых объектов.",
            en = "Engine limit: Roblox renders ~31 Highlights at once. Exceeding this hides visuals — prefer Billboards/markers for bulk objects.",
        },
    }

    -- ===== 4. SCHEDULER (разделение Render / Stepped / Heartbeat / Slow) =====
    local Scheduler = {
        _janitor = Janitor.new(),
        _started = false,
        _render = {},
        _heartbeat = {},
        _stepped = {},
        _slow = {},
    }

    function Scheduler:AddLoop(kind, id, gateFn, fn)
        local list = (kind == "Render" and self._render)
            or (kind == "Heartbeat" and self._heartbeat)
            or (kind == "Stepped" and self._stepped)
        assert(list, "Unknown loop kind: " .. tostring(kind))
        table.insert(list, { id = id, gate = gateFn, fn = fn, warned = false })
    end

    function Scheduler:AddSlow(id, intervalSec, gateFn, fn)
        table.insert(self._slow, {
            id = id,
            interval = tonumber(intervalSec) or 0.25,
            acc = 0,
            gate = gateFn,
            fn = fn,
            warned = false,
        })
    end

    function Scheduler:RemoveById(id)
        for _, bucket in ipairs({ self._render, self._heartbeat, self._stepped, self._slow }) do
            for i = #bucket, 1, -1 do
                if bucket[i].id == id then
                    table.remove(bucket, i)
                end
            end
        end
    end

    local function runBucket(bucket, dt)
        for i = 1, #bucket do
            local job = bucket[i]
            local okGate, shouldRun = pcall(job.gate)
            if okGate and shouldRun then
                local ok, err = pcall(job.fn, dt)
                if not ok and not job.warned then
                    job.warned = true
                    warnf("Loop[%s] error: %s", tostring(job.id), tostring(err))
                end
            end
        end
    end

    function Scheduler:Start()
        if self._started then return end
        self._started = true

        self._janitor:Connect(RunService.RenderStepped, function(dt)
            if StateBus:Get("sys.unloaded", false) then return end
            runBucket(self._render, dt)
        end)

        self._janitor:Connect(RunService.Stepped, function(_, dt)
            if StateBus:Get("sys.unloaded", false) then return end
            runBucket(self._stepped, dt)
        end)

        self._janitor:Connect(RunService.Heartbeat, function(dt)
            if StateBus:Get("sys.unloaded", false) then return end
            runBucket(self._heartbeat, dt)
            for i = 1, #self._slow do
                local job = self._slow[i]
                local okGate, shouldRun = pcall(job.gate)
                if okGate and shouldRun then
                    job.acc = job.acc + dt
                    if job.acc >= job.interval then
                        local stepDt = job.acc
                        job.acc = 0
                        local ok, err = pcall(job.fn, stepDt)
                        if not ok and not job.warned then
                            job.warned = true
                            warnf("SlowLoop[%s] error: %s", tostring(job.id), tostring(err))
                        end
                    end
                else
                    job.acc = 0
                end
            end
        end)
    end

    function Scheduler:Stop()
        self._started = false
        self._janitor:Cleanup()
        table.clear(self._render)
        table.clear(self._heartbeat)
        table.clear(self._stepped)
        table.clear(self._slow)
    end

    -- ===== 5. ЖИЗНЕННЫЙ ЦИКЛ МОДУЛЯ ЯДРА =====
    local mod = {
        id = "core.state_bus",
    }

    function mod.Init(c)
        StateBus:Define("sys.lang", "ru", true)
        StateBus:Define("sys.theme", "Aqua", true)
        StateBus:Define("sys.menuKey", "Insert", true)
        StateBus:Define("sys.menuOpen", false, false)
        StateBus:Define("sys.hudVisible", true, true)
        StateBus:Define("sys.snap", true, true)
        StateBus:Define("sys.acrylic", false, true)
        StateBus:Define("sys.transparency", false, true)
        StateBus:Define("sys.accent", nil, true)
        StateBus:Define("sys.unloaded", false, false)
        StateBus:Define("sys.char", nil, false)
        StateBus:Define("sys.hum", nil, false)
        StateBus:Define("sys.root", nil, false)

        StateBus:Define("tp.waypoints", {}, true)
        StateBus:Define("sniper.list", {}, true)

        StateBus:Define("cfg.name", "default", false)
        StateBus:Define("cfg.selected", nil, false)
        StateBus:Define("cfg.autoload", false, false)
        StateBus:Define("cfg.shareOut", "", false)
        StateBus:Define("cfg.importStr", "", false)
        StateBus:Define("cfg.apply.features", true, false)
        StateBus:Define("cfg.apply.binds", true, false)
        StateBus:Define("cfg.apply.ui", true, false)
        StateBus:Define("cfg.apply.waypoints", true, false)
        StateBus:Define("ui.movement.trollSpoiler", false, false)

        I18n._unsub = StateBus:Subscribe("sys.lang", function()
            I18n.RefreshAll()
        end)

        c.StateBus = StateBus
        c.I18n = I18n
        c.Limits = Limits
        c.Scheduler = Scheduler
    end

    function mod.Cleanup(c)
        Scheduler:Stop()
        I18n.Cleanup()
        StateBus:Cleanup()
        if c then
            c.Scheduler = nil
            c.I18n = nil
            c.StateBus = nil
        end
    end

    return mod
end
