-- ============================================================================
-- Universal Hub v3.0 — Modular Loader
-- Repo: MalpaScripts/malpa-script (branch: main)
-- ============================================================================

if type(game) ~= "userdata" and type(game) ~= "table" then
    error("[UniversalHub] Скрипт должен запускаться внутри клиента Roblox.")
end

local env = (getgenv and getgenv()) or _G

local function getService(name)
    local svc = game:GetService(name)
    if type(cloneref) == "function" then
        local ok, cloned = pcall(cloneref, svc)
        if ok and cloned then return cloned end
    end
    return svc
end

-- ===== 1. КОНФИГУРАЦИЯ И УТИЛИТЫ =====
local APP = {
    Name = "Universal Hub",
    Version = "3.0",
    Tag = "[UniversalHub]",
    Author = "MalpaScripts",
    DiscordUrl = "https://discord.com/users/1083379912171335692",
    ConfigRoot = "MalpaScripts",
    ConfigDir = "MalpaScripts/UniversalHub",
    SharePrefix = "UHUB1:",
    RepoOwner = "MalpaScripts",
    RepoName = "malpa-script",
    Branch = (type(env.MalpaBranch) == "string" and env.MalpaBranch ~= "") and env.MalpaBranch or "main",
    FluentUrl = "https://github.com/dawid-scripts/Fluent/releases/latest/download/main.lua",
}

local function logInfo(fmt, ...)
    print(string.format("%s " .. fmt, APP.Tag, ...))
end

local function logWarn(fmt, ...)
    warn(string.format("%s " .. fmt, APP.Tag, ...))
end

local function safeCall(label, fn, ...)
    local ok, a, b, c = pcall(fn, ...)
    if not ok then
        logWarn("%s: %s", tostring(label), tostring(a))
        return false, a
    end
    return true, a, b, c
end

-- ===== 2. JANITOR (изоляция коннектов и инстансов) =====
local Janitor = {}
Janitor.__index = Janitor

function Janitor.new()
    return setmetatable({ _tasks = {} }, Janitor)
end

function Janitor:Add(taskObj, methodName)
    if taskObj == nil then return nil end
    table.insert(self._tasks, { obj = taskObj, method = methodName })
    return taskObj
end

function Janitor:Connect(signal, fn)
    local conn = signal:Connect(fn)
    return self:Add(conn, "Disconnect")
end

function Janitor:Cleanup()
    for i = #self._tasks, 1, -1 do
        local entry = self._tasks[i]
        self._tasks[i] = nil
        local obj, method = entry.obj, entry.method
        local t = typeof(obj)
        if t == "RBXScriptConnection" then
            if obj.Connected then pcall(obj.Disconnect, obj) end
        elseif t == "Instance" then
            pcall(obj.Destroy, obj)
        elseif type(obj) == "function" then
            pcall(obj)
        elseif type(obj) == "table" or t == "userdata" then
            local m = (method and obj[method])
                or obj.Disconnect or obj.Destroy or obj.Remove or obj.Cleanup
            if type(m) == "function" then pcall(m, obj) end
        end
    end
end

-- ===== 3. СЕРВИСЫ И ФЛАГИ =====
local Services = {
    Players = getService("Players"),
    RunService = getService("RunService"),
    UserInputService = getService("UserInputService"),
    TweenService = getService("TweenService"),
    StarterGui = getService("StarterGui"),
    CoreGui = getService("CoreGui"),
    Workspace = getService("Workspace"),
    HttpService = getService("HttpService"),
    Lighting = getService("Lighting"),
    Stats = getService("Stats"),
    CollectionService = getService("CollectionService"),
    TeleportService = getService("TeleportService"),
    ContextActionService = getService("ContextActionService"),
    ReplicatedStorage = getService("ReplicatedStorage"),
}

local userFlags = type(env.MalpaFlags) == "table" and env.MalpaFlags or {}
local Flags = {
    Debug = userFlags.Debug == true,
    AutoLoad = userFlags.AutoLoad ~= false,
    StrictModules = userFlags.StrictModules == true,
}

-- ===== 4. HTTP / ЗАГРУЗЧИК (ПУБЛИЧНОЕ РЕПО + ЗАЩИТА ОТ КЭША) =====
local requestCounter = 0

local function resolveOptionalAuthHeader()
    local raw = env.MalpaAuth or env.MalpaToken
    if type(raw) ~= "string" then return nil end
    raw = raw:gsub("^%s+", ""):gsub("%s+$", "")
    if raw == "" then return nil end
    if raw:match("^Bearer%s+") or raw:match("^token%s+") then
        return raw
    end
    return "token " .. raw
end

local function buildRawUrl(pathOrUrl, isAbsolute)
    local url = pathOrUrl
    if not isAbsolute then
        local cleanPath = tostring(pathOrUrl):gsub("^/+", "")
        local customBase = (type(env.MalpaBaseUrl) == "string" and env.MalpaBaseUrl ~= "")
            and env.MalpaBaseUrl:gsub("/+$", "")
            or string.format("https://raw.githubusercontent.com/%s/%s/%s", APP.RepoOwner, APP.RepoName, APP.Branch)
        url = customBase .. "/" .. cleanPath
    end

    requestCounter = requestCounter + 1
    local sep = url:find("?", 1, true) and "&" or "?"
    local cacheSalt = string.format("%sv=%s&cb=%d_%d", sep, APP.Version, os.time(), requestCounter)
    return url .. cacheSalt
end

local function validateResponseBody(body, label)
    if type(body) ~= "string" or #body == 0 then
        return nil, label .. ": пустой ответ"
    end
    if body:match("^%s*<") then
        return nil, label .. ": вместо Lua получен HTML (проверь URL или ветку репозитория)"
    end
    if body:match("^%s*404%s*:") or body == "404: Not Found" then
        return nil, label .. ": HTTP 404 (файл не найден)"
    end
    if body:match('^%s*{%s*"message"%s*:') then
        return nil, label .. ": ответ API с ошибкой: " .. body:sub(1, 140)
    end
    return body
end

local function fetch(pathOrUrl, isAbsolute)
    local url = buildRawUrl(pathOrUrl, isAbsolute)
    local authHeader = not isAbsolute and resolveOptionalAuthHeader() or nil
    local reqFn = (syn and syn.request) or request or http_request or (http and http.request)
    local reqErr = nil

    if type(reqFn) == "function" then
        local headers = {
            ["Cache-Control"] = "no-cache, no-store, max-age=0",
            ["Pragma"] = "no-cache",
        }
        if authHeader then
            headers["Authorization"] = authHeader
        end

        local ok, res = pcall(reqFn, {
            Url = url,
            Method = "GET",
            Headers = headers,
        })
        if ok and type(res) == "table" then
            if type(res.StatusCode) ~= "number" or (res.StatusCode >= 200 and res.StatusCode < 300) then
                local validBody, vErr = validateResponseBody(res.Body, tostring(pathOrUrl))
                if validBody then return validBody end
                reqErr = vErr
            else
                reqErr = string.format("HTTP %d для %s", res.StatusCode, tostring(pathOrUrl))
            end
        else
            reqErr = string.format("request(%s) error: %s", tostring(pathOrUrl), tostring(res))
        end

        -- Если токен не задан (публичный репозиторий), пробуем обычный game:HttpGet как резервный путь
        if authHeader then
            return nil, reqErr
        end
    end

    local ok, body = pcall(function() return game:HttpGet(url) end)
    if not ok then
        return nil, reqErr or string.format("HttpGet(%s) error: %s", tostring(pathOrUrl), tostring(body))
    end
    return validateResponseBody(body, tostring(pathOrUrl))
end

-- ===== 5. ЕДИНЫЙ КОНТЕКСТ CTX =====
local rootJanitor = Janitor.new()
local charJanitor = Janitor.new()
local localPlayer = Services.Players.LocalPlayer

local ctx = {
    App = APP,
    Env = env,
    Services = Services,
    LocalPlayer = localPlayer,
    Flags = Flags,
    Janitor = Janitor,
    RootJanitor = rootJanitor,
    CharJanitor = charJanitor,

    -- Заполняются на этапах старта
    Fluent = nil,
    StateBus = nil,
    I18n = nil,
    Limits = nil,
    Scheduler = nil,
    Registry = nil,
    UIController = nil,
    Config = nil,
    Modules = {},
    ModuleOrder = {},
    LoadedFiles = {},

    Utils = {
        Log = logInfo,
        Warn = logWarn,
        SafeCall = safeCall,
        MakeWeakTable = function()
            return setmetatable({}, { __mode = "k" })
        end,
        MountGui = function(gui)
            local ok = pcall(function()
                if gethui then
                    gui.Parent = gethui()
                elseif syn and syn.protect_gui then
                    syn.protect_gui(gui)
                    gui.Parent = Services.CoreGui
                else
                    gui.Parent = Services.CoreGui
                end
            end)
            if not ok or not gui.Parent then
                gui.Parent = localPlayer:WaitForChild("PlayerGui")
            end
        end,
        GetChar = function()
            local bus = ctx.StateBus
            if type(bus) ~= "table" or type(bus.Get) ~= "function" then
                return nil, nil, nil
            end
            return bus:Get("sys.char"), bus:Get("sys.hum"), bus:Get("sys.root")
        end,
    },

    HTTP = {
        Fetch = fetch,
    },
}

local function stateGet(key, fallback)
    local bus = ctx.StateBus
    if type(bus) == "table" and type(bus.Get) ~= "function" then
        return fallback
    end
    if type(bus) == "table" and type(bus.Get) == "function" then
        return bus:Get(key, fallback)
    end
    return fallback
end

local function stateSet(key, value, meta)
    local bus = ctx.StateBus
    if type(bus) == "table" and type(bus.Set) == "function" then
        return bus:Set(key, value, meta)
    end
    return false
end

function ctx.HTTP.LoadModule(path)
    local src, fetchErr = fetch(path, false)
    if not src then
        logWarn("Не удалось скачать %s: %s", path, tostring(fetchErr))
        return nil, fetchErr
    end

    local chunk, compileErr = loadstring(src, "@" .. path)
    if not chunk then
        logWarn("Ошибка компиляции %s: %s", path, tostring(compileErr))
        return nil, compileErr
    end

    local okExec, factory = pcall(chunk)
    if not okExec then
        logWarn("Ошибка выполнения файла %s: %s", path, tostring(factory))
        return nil, factory
    end
    if type(factory) ~= "function" then
        local msg = string.format("%s должен возвращать function(ctx) ... end, получено %s", path, type(factory))
        logWarn("%s", msg)
        return nil, msg
    end

    local okMod, mod = pcall(factory, ctx)
    if not okMod then
        logWarn("Ошибка инициализации %s(ctx): %s", path, tostring(mod))
        return nil, mod
    end
    if type(mod) ~= "table" then
        local msg = string.format("%s(ctx) должен возвращать таблицу модуля", path)
        logWarn("%s", msg)
        return nil, msg
    end

    ctx.LoadedFiles[path] = mod
    return mod
end

-- ===== 6. ВЫГРУЗКА ПРЕДЫДУЩЕЙ КОПИИ И ЗАГРУЗКА FLUENT =====
if type(env.MalpaUnload) == "function" then
    safeCall("выгрузка прошлой копии", env.MalpaUnload)
    env.MalpaUnload = nil
end

do
    local body, err = fetch(APP.FluentUrl, true)
    if not body then
        logWarn("Не удалось загрузить Fluent: %s", tostring(err))
        pcall(function()
            Services.StarterGui:SetCore("SendNotification", { Title = APP.Name, Text = "Ошибка загрузки Fluent UI.", Duration = 6 })
        end)
        return
    end

    local fn, cerr = loadstring(body, "@Fluent.lua")
    if not fn then
        logWarn("Ошибка компиляции Fluent: %s", tostring(cerr))
        return
    end

    local okLib, lib = pcall(fn)
    if not okLib or type(lib) ~= "table" then
        logWarn("Ошибка запуска Fluent: %s", tostring(lib))
        return
    end
    ctx.Fluent = lib
end

-- ===== 7. ПОСЛЕДОВАТЕЛЬНЫЙ СТАРТ ЯДРА И МОДУЛЕЙ =====
local coreFiles = {
    "core/state_bus.lua",
    "core/registry.lua",
    "core/ui.lua",
    "core/ui_controller.lua",
    "core/config_inspector.lua",
}

local featureModules = {
    "modules/overview.lua",
    "modules/movement.lua",
    "modules/combat.lua",
    "modules/visuals.lua",
    "modules/farm_tp.lua",
    "modules/utils_net.lua",
    "modules/configs.lua",
}

local unloading = false
local function unloadAll()
    if unloading then return end
    unloading = true

    if type(ctx.StateBus) == "table" and type(ctx.StateBus.Set) == "function" then
        safeCall("StateBus:Set(sys.unloaded)", ctx.StateBus.Set, ctx.StateBus, "sys.unloaded", true)
    end

    for i = #ctx.ModuleOrder, 1, -1 do
        local mod = ctx.ModuleOrder[i]
        if type(mod.Disable) == "function" then
            safeCall("Disable:" .. tostring(mod.id), mod.Disable, ctx)
        end
        if type(mod.Cleanup) == "function" then
            safeCall("Cleanup:" .. tostring(mod.id), mod.Cleanup, ctx)
        end
    end

    if type(ctx.Registry) == "table" and type(ctx.Registry.UnloadAll) == "function" then
        safeCall("Registry:UnloadAll", ctx.Registry.UnloadAll, ctx.Registry)
    end
    if type(ctx.Scheduler) == "table" and type(ctx.Scheduler.Stop) == "function" then
        safeCall("Scheduler:Stop", ctx.Scheduler.Stop, ctx.Scheduler)
    end

    for i = #coreFiles, 1, -1 do
        local coreMod = ctx.LoadedFiles[coreFiles[i]]
        if coreMod and type(coreMod.Cleanup) == "function" then
            safeCall("Cleanup:" .. coreFiles[i], coreMod.Cleanup, ctx)
        end
    end

    charJanitor:Cleanup()
    rootJanitor:Cleanup()

    table.clear(ctx.Modules)
    table.clear(ctx.ModuleOrder)
    table.clear(ctx.LoadedFiles)
    env.MalpaUnload = nil
end

ctx.Unload = unloadAll
env.MalpaUnload = unloadAll

-- Этап 1: загрузка и Init core/*
for _, path in ipairs(coreFiles) do
    local coreMod, err = ctx.HTTP.LoadModule(path)
    if not coreMod then
        logWarn("Критическая ошибка ядра (%s): %s", path, tostring(err))
        unloadAll()
        return
    end
    if type(coreMod.Init) == "function" then
        local ok, iErr = safeCall("Init:" .. path, coreMod.Init, ctx)
        if not ok then
            logWarn("Критическая ошибка Init(%s): %s", path, tostring(iErr))
            unloadAll()
            return
        end
    end
end

-- Этап 2: загрузка и регистрация вкладок из modules/*
for _, path in ipairs(featureModules) do
    local mod, err = ctx.HTTP.LoadModule(path)
    if not mod then
        if Flags.StrictModules then
            unloadAll()
            return
        end
    else
        local modId = mod.id or path
        ctx.Modules[modId] = mod
        table.insert(ctx.ModuleOrder, mod)
        if type(mod.Init) == "function" then
            safeCall("Init:" .. modId, mod.Init, ctx)
        end
    end
end

-- Этап 3: запуск планировщика, событий персонажа и ввода
local function onCharacterAdded(char)
    charJanitor:Cleanup()
    if stateGet("sys.unloaded", false) then return end
    stateSet("sys.char", char)

    local hum = char:WaitForChild("Humanoid", 10)
    local hrp = char:WaitForChild("HumanoidRootPart", 10)
    if not hum or not hrp or stateGet("sys.char") ~= char then return end

    stateSet("sys.hum", hum)
    stateSet("sys.root", hrp)
    if type(ctx.Registry) == "table" and type(ctx.Registry.NotifyCharacter) == "function" then
        safeCall("Registry:NotifyCharacter", ctx.Registry.NotifyCharacter, ctx.Registry, char, hum, hrp)
    end
end

local function onCharacterRemoving()
    charJanitor:Cleanup()
    stateSet("sys.char", nil)
    stateSet("sys.hum", nil)
    stateSet("sys.root", nil)
end

if type(ctx.Scheduler) == "table" and type(ctx.Scheduler.Start) == "function" then
    safeCall("Scheduler:Start", ctx.Scheduler.Start, ctx.Scheduler)
end
if localPlayer.Character then
    task.spawn(onCharacterAdded, localPlayer.Character)
end
rootJanitor:Connect(localPlayer.CharacterAdded, onCharacterAdded)
rootJanitor:Connect(localPlayer.CharacterRemoving, onCharacterRemoving)

if ctx.UIController and type(ctx.UIController.BindInput) == "function" then
    ctx.UIController:BindInput()
end

if ctx.UIController and ctx.UIController.Window then
    safeCall("SelectTab(1)", ctx.UIController.Window.SelectTab, ctx.UIController.Window, 1)
end

-- Этап 4: авто-конфиг и финальное применение биндов
if Flags.AutoLoad and ctx.Config and type(ctx.Config.RunAutoload) == "function" then
    task.spawn(function()
        task.wait(0.35)
        if stateGet("sys.unloaded", false) then return end
        safeCall("Config.RunAutoload", ctx.Config.RunAutoload)
    end)
end

if Flags.Debug then
    logInfo("Загружено файлов: %d", #ctx.ModuleOrder + #coreFiles)
end
