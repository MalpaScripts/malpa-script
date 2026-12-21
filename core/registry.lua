-- ============================================================================
-- Universal Hub v3.0 — Core: Module Registry
-- File: core/registry.lua
-- ============================================================================

return function(ctx)
    local Janitor = ctx.Janitor
    local warnf = (ctx.Utils and ctx.Utils.Warn) or function(fmt, ...)
        warn("[UniversalHub] " .. string.format(fmt, ...))
    end
    local makeWeakTable = (ctx.Utils and ctx.Utils.MakeWeakTable) or function()
        return setmetatable({}, { __mode = "k" })
    end
    local getChar = (ctx.Utils and ctx.Utils.GetChar) or function()
        local bus = ctx.StateBus
        if type(bus) ~= "table" or type(bus.Get) ~= "function" then
            return nil, nil, nil
        end
        return bus:Get("sys.char"), bus:Get("sys.hum"), bus:Get("sys.root")
    end

    local Registry = {
        _ctx = ctx,
        _modules = {},
        _order = {},
    }

    local function getBus()
        return (Registry._ctx and Registry._ctx.StateBus) or ctx.StateBus
    end

    local function getScheduler()
        return (Registry._ctx and Registry._ctx.Scheduler) or ctx.Scheduler
    end

    function Registry:Register(def)
        assert(type(def) == "table", "Registry:Register expects table")
        assert(type(def.id) == "string" and def.id ~= "", "Module id required")
        assert(not self._modules[def.id], "Duplicate module: " .. def.id)

        local bus = getBus()
        local sched = getScheduler()
        local stateKey = def.stateKey or ("mod." .. def.id .. ".enabled")

        local entry = {
            id = def.id,
            tab = def.tab or "NetUtils",
            meta = def.meta or {},
            stateKey = stateKey,
            enabled = false,
            janitor = Janitor.new(),
            def = def,
            _unsub = nil,
        }

        local modCtx = {
            id = def.id,
            stateKey = stateKey,
            janitor = entry.janitor,
            state = bus,
            appCtx = Registry._ctx or ctx,
            weakTable = makeWeakTable,
            getChar = getChar,
        }
        entry.ctx = modCtx

        if type(bus) == "table" and type(bus.Define) == "function" then
            bus:Define(stateKey, def.default == true, def.persist ~= false)
        end

        local gate = function()
            local b = getBus()
            local unloaded = (type(b) == "table" and type(b.Get) == "function") and b:Get("sys.unloaded", false) or false
            return entry.enabled and not unloaded
        end

        if type(sched) == "table" then
            if type(def.OnRender) == "function" and type(sched.AddLoop) == "function" then
                sched:AddLoop("Render", def.id, gate, function(dt)
                    def.OnRender(modCtx, dt)
                end)
            end
            if type(def.OnHeartbeat) == "function" and type(sched.AddLoop) == "function" then
                sched:AddLoop("Heartbeat", def.id, gate, function(dt)
                    def.OnHeartbeat(modCtx, dt)
                end)
            end
            if type(def.OnStepped) == "function" and type(sched.AddLoop) == "function" then
                sched:AddLoop("Stepped", def.id, gate, function(dt)
                    def.OnStepped(modCtx, dt)
                end)
            end
            if type(def.OnSlowTick) == "function" and type(sched.AddSlow) == "function" then
                sched:AddSlow(def.id, def.slowInterval or 0.25, gate, function(dt)
                    def.OnSlowTick(modCtx, dt)
                end)
            end
        end

        local function applyState(val)
            local target = (val == true)
            if target == entry.enabled then return end

            if target then
                entry.enabled = true
                if type(def.OnEnable) == "function" then
                    local ok, err = pcall(def.OnEnable, modCtx)
                    if not ok then
                        warnf("Enable[%s] failed: %s", def.id, tostring(err))
                        entry.enabled = false
                        entry.janitor:Cleanup()
                        local b = getBus()
                        if type(b) == "table" and type(b.Set) == "function" then
                            b:Set(stateKey, false, { source = "registry_rollback" })
                        end
                    end
                end
            else
                entry.enabled = false
                if type(def.OnDisable) == "function" then
                    local ok, err = pcall(def.OnDisable, modCtx)
                    if not ok then
                        warnf("Disable[%s] failed: %s", def.id, tostring(err))
                    end
                end
                entry.janitor:Cleanup()
            end
        end

        if type(bus) == "table" and type(bus.Subscribe) == "function" then
            entry._unsub = bus:Subscribe(stateKey, applyState, true)
        elseif def.default == true then
            applyState(true)
        end

        self._modules[def.id] = entry
        table.insert(self._order, entry)
        return entry
    end

    function Registry:Get(id)
        return self._modules[id]
    end

    function Registry:List()
        local out = {}
        for i = 1, #self._order do
            out[i] = self._order[i]
        end
        return out
    end

    function Registry:IsEnabled(id)
        local entry = self._modules[id]
        return entry ~= nil and entry.enabled == true
    end

    function Registry:Enable(id)
        local entry = self._modules[id]
        if not entry then return false end
        local bus = getBus()
        if type(bus) == "table" and type(bus.Set) == "function" then
            bus:Set(entry.stateKey, true, { source = "registry" })
            return true
        end
        return false
    end

    function Registry:Disable(id)
        local entry = self._modules[id]
        if not entry then return false end
        local bus = getBus()
        if type(bus) == "table" and type(bus.Set) == "function" then
            bus:Set(entry.stateKey, false, { source = "registry" })
            return true
        end
        return false
    end

    function Registry:Toggle(id)
        local entry = self._modules[id]
        if not entry then return false end
        if entry.enabled then
            return self:Disable(id)
        end
        return self:Enable(id)
    end

    function Registry:NotifyCharacter(char, hum, hrp)
        for i = 1, #self._order do
            local entry = self._order[i]
            if entry.enabled and type(entry.def.OnCharacter) == "function" then
                local ok, err = pcall(entry.def.OnCharacter, entry.ctx, char, hum, hrp)
                if not ok then
                    warnf("OnCharacter[%s]: %s", tostring(entry.id), tostring(err))
                end
            end
        end
    end

    function Registry:UnloadAll()
        local sched = getScheduler()
        for i = #self._order, 1, -1 do
            local entry = self._order[i]
            if entry.enabled then
                entry.enabled = false
                if type(entry.def.OnDisable) == "function" then
                    local ok, err = pcall(entry.def.OnDisable, entry.ctx)
                    if not ok then
                        warnf("Unload Disable[%s]: %s", tostring(entry.id), tostring(err))
                    end
                end
            end
            if type(entry.def.OnCleanup) == "function" then
                local ok, err = pcall(entry.def.OnCleanup, entry.ctx)
                if not ok then
                    warnf("Unload Cleanup[%s]: %s", tostring(entry.id), tostring(err))
                end
            end
            if type(entry._unsub) == "function" then
                pcall(entry._unsub)
                entry._unsub = nil
            end
            if type(sched) == "table" and type(sched.RemoveById) == "function" then
                pcall(sched.RemoveById, sched, entry.id)
            end
            entry.janitor:Cleanup()
        end
    end

    local mod = {
        id = "core.registry",
    }

    function mod.Init(c)
        Registry._ctx = c or ctx
        if Registry._ctx then
            Registry._ctx.Registry = Registry
        end
    end

    function mod.NotifyCharacter(char, hum, hrp)
        Registry:NotifyCharacter(char, hum, hrp)
    end

    function mod.UnloadAll()
        Registry:UnloadAll()
    end

    function mod.Cleanup(c)
        Registry:UnloadAll()
        table.clear(Registry._modules)
        table.clear(Registry._order)
        local target = c or Registry._ctx
        if target then
            target.Registry = nil
        end
        Registry._ctx = nil
    end

    return mod
end
