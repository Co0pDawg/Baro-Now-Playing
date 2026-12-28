-- Offline test suite for Now Playing (Lua 5.2 / MoonSharp).
-- Run on reference Lua and MoonSharp:
--   lua tests/run_tests.lua
--   pwsh -NoProfile -File <kit>/scripts/run_moonsharp.ps1 -Script tests/run_tests.lua
-- Check engine member claims against the installed game:
--   lua tests/run_tests.lua --engine-members <path>/engine-members.txt
--   pwsh -NoProfile -File <kit>/scripts/check_engine.ps1 -Members <path>/engine-members.txt -GameDir "<game>"

if not (table.pack and table.unpack) then
    io.stderr:write("run_tests.lua needs Lua 5.2 or later\n")
    io.stderr:flush()
    os.exit(2)
end

local script_dir = (arg and arg[0] or ""):match("^(.*)[/\\][^/\\]*$") or "."
local MOD_DIR = script_dir .. "/../NowPlaying"
local MOD_FILE = MOD_DIR .. "/Lua/Autorun/init.lua"

-- Assertions --------------------------------------------------------------------------------------------------------

local passed, failed = 0, 0
local real_print = print

local function check(name, condition, detail)
    if condition then
        passed = passed + 1
    else
        failed = failed + 1
        real_print("FAIL " .. name .. (detail and (": " .. detail) or ""))
    end
end

local function eq(name, got, want)
    check(name, got == want, "got " .. tostring(got) .. ", want " .. tostring(want))
end

local function test(name, body)
    local ok, err = pcall(body)
    check(name .. " (ran without error)", ok, tostring(err))
end

-- Engine stubs and member tracking ----------------------------------------------------------------------------------

local engine_names = {}
local untyped_objects = 0

local function engine_type(type_name, members, is_enum)
    for key, value in pairs(members) do
        local line = type_name .. "\t" .. tostring(key)
        if is_enum then
            if type(value) ~= "number" or value ~= math.floor(value) then
                error(type_name .. "." .. tostring(key) .. " is not a whole number: " .. tostring(value), 2)
            end
            line = line .. "\t" .. string.format("%d", value)
        end
        engine_names[line] = true
    end
    return members
end

local function clr_object(members, type_name)
    if type_name then
        engine_type(type_name, members)
    else
        untyped_objects = untyped_objects + 1
    end
    local sentinel = {}
    local store = {}
    for k, v in pairs(members) do
        store[k] = v
    end
    return setmetatable({}, {
        __index = function(_, key)
            local val = store[key]
            if val == nil then
                error("cannot access field " .. tostring(key) .. " of " .. tostring(type_name or "userdata"), 2)
            end
            if val == sentinel then
                return nil
            end
            if type(val) == "table" and rawget(val, "__getter") then
                return rawget(val, "__getter")()
            end
            return val
        end,
        __newindex = function(_, key, value)
            local cur = store[key]
            if cur == nil then
                error("cannot set field " .. tostring(key) .. " of " .. tostring(type_name or "userdata"), 2)
            end
            if type(cur) == "table" and rawget(cur, "__setter") then
                rawget(cur, "__setter")(value)
                return
            end
            if value == nil then
                store[key] = sentinel
            else
                store[key] = value
            end
        end,
    })
end

local function prop(getter, setter)
    return { __getter = getter, __setter = setter, }
end

local function clr_enumerable(get_values)
    local values = get_values()
    local i = 0
    return function()
        i = i + 1
        return values[i]
    end
end

local function make_point(x, y)
    return { __kind = "Point", X = x, Y = y, }
end

local function make_vector2(x, y)
    return { __kind = "Vector2", X = x, Y = y, }
end

local function make_vector4(x, y, z, w)
    return { __kind = "Vector4", X = x, Y = y, Z = z, W = w, }
end

local function make_color(r, g, b, a)
    return { __kind = "Color", R = r, G = g, B = b, A = a or 255, }
end

local function make_rect(x, y, w, h)
    return {
        __kind = "Rectangle",
        X = x,
        Y = y,
        Width = w,
        Height = h,
        Left = x,
        Top = y,
        Right = x + w,
        Bottom = y + h,
    }
end

local function require_kind(val, kind, label)
    if type(val) ~= "table" or val.__kind ~= kind then
        error(label .. " expects " .. kind .. ", got " .. tostring(val), 3)
    end
end

-- Enums (exact numeric values checked by check_engine.ps1).
local ANCHOR = engine_type("Barotrauma.Anchor", {
    TopLeft = 0,
    TopCenter = 1,
    TopRight = 2,
    CenterLeft = 3,
    Center = 4,
    CenterRight = 5,
    BottomLeft = 6,
    BottomCenter = 7,
    BottomRight = 8,
}, true)

local ALIGNMENT = engine_type("Barotrauma.Alignment", {
    CenterX = 1,
    Left = 2,
    Right = 4,
    CenterY = 8,
    Top = 16,
    Bottom = 32,
    TopLeft = 18,
    CenterLeft = 10,
    Center = 9,
}, true)

local FORCE_UPPER_CASE = engine_type("Barotrauma.ForceUpperCase", {
    Inherit = 0,
    No = 1,
    Yes = 2,
}, true)

local world = {}

local function make_rect_transform(size, parent, anchor)
    require_kind(size, "Point", "RectTransform size")
    if anchor ~= nil and type(anchor) ~= "number" then
        error("RectTransform anchor must be Anchor enum", 2)
    end
    local state = {
        parent = parent,
        children = {},
        gui_component = nil,
        non_scaled_size = size,
        absolute_offset = make_point(0, 0),
        screen_space_offset = make_point(0, 0),
        is_fixed_size = false,
    }
    local rt
    local function detach_from(p)
        if p == nil then return end
        local list = world.rt_children[p]
        if list == nil then return end
        for i = 1, #list do
            if list[i] == rt then
                table.remove(list, i)
                break
            end
        end
    end
    local function attach_to(p)
        if p == nil then return end
        local list = world.rt_children[p]
        if list == nil then
            list = {}
            world.rt_children[p] = list
        end
        for i = 1, #list do
            if list[i] == rt then return end
        end
        list[#list + 1] = rt
    end

    rt = clr_object({
        Parent = prop(
            function() return state.parent end,
            function(new_parent)
                if state.parent == new_parent then return end
                detach_from(state.parent)
                state.parent = new_parent
                attach_to(new_parent)
            end
        ),
        GUIComponent = prop(
            function() return state.gui_component end,
            function(v) state.gui_component = v end
        ),
        NonScaledSize = prop(
            function() return state.non_scaled_size end,
            function(v)
                require_kind(v, "Point", "NonScaledSize")
                state.non_scaled_size = v
                world.bar_size_writes = world.bar_size_writes + 1
            end
        ),
        AbsoluteOffset = prop(
            function() return state.absolute_offset end,
            function(v)
                if world.fail_place and state.parent == world.canvas then error("simulated placing failure") end
                require_kind(v, "Point", "AbsoluteOffset")
                state.absolute_offset = v
            end
        ),
        ScreenSpaceOffset = prop(
            function() return state.screen_space_offset end,
            function(v)
                require_kind(v, "Point", "ScreenSpaceOffset")
                state.screen_space_offset = v
            end
        ),
        IsFixedSize = prop(
            function() return state.is_fixed_size end,
            function(v) state.is_fixed_size = v == true end
        ),
        Rect = prop(
            function()
                return make_rect(
                    state.absolute_offset.X + state.screen_space_offset.X,
                    state.absolute_offset.Y + state.screen_space_offset.Y,
                    state.non_scaled_size.X,
                    state.non_scaled_size.Y
                )
            end
        ),
        Children = prop(
            function()
                local list = world.rt_children[rt] or {}
                local snap = {}
                for i = 1, #list do snap[i] = list[i] end
                return clr_enumerable(function() return snap end)
            end
        ),
        ClearChildren = function()
            local list = world.rt_children[rt]
            if list == nil then return end
            local copy = {}
            for i = 1, #list do copy[i] = list[i] end
            for i = 1, #copy do
                copy[i].Parent = nil
            end
        end,
    }, "Barotrauma.RectTransform")

    world.rt_children[rt] = state.children
    if parent ~= nil then
        attach_to(parent)
    end
    return rt
end

-- width_now, when given, returns the current character width: the game's font object stays the same
-- and changes size with the Text Scale setting.
local function make_font(char_width, width_now)
    return clr_object({
        Size = prop(function() return width_now and width_now() or char_width end),
        MeasureString = function(str)
            if world.fail_measure then error("simulated measure failure") end
            local text = tostring(str or "")
            local width = width_now and width_now() or char_width
            return make_vector2(#text * width, width * 1.4)
        end,
    }, "Barotrauma.GUIFont")
end

local function make_package(name)
    return clr_object({
        Name = name,
    }, "Barotrauma.ContentPackage")
end

local function make_clip(path_value, pkg)
    local cp = clr_object({
        Value = path_value,
    }, "Barotrauma.ContentPath")
    return clr_object({
        SoundPath = cp,
        ContentPackage = prop(function() return pkg end),
    }, "Barotrauma.BackgroundMusic")
end

local function make_setting(initial_value, should_throw)
    local val = initial_value
    local throws = should_throw == true
    return setmetatable({
        _set = function(new_val) val = new_val end,
        _set_throws = function(flag) throws = flag == true end,
    }, {
        __index = function(t, key)
            if key == "Value" then
                if throws then
                    error("setting read failed")
                end
                return val
            end
            return rawget(t, key)
        end,
    })
end

local function make_canvas(w, h)
    local state = { w = w, h = h, }
    local canvas
    canvas = clr_object({
        Rect = prop(function() return make_rect(0, 0, state.w, state.h) end),
        Children = prop(function()
            local list = world.rt_children[canvas] or {}
            local snap = {}
            for i = 1, #list do snap[i] = list[i] end
            return clr_enumerable(function() return snap end)
        end),
    }, "Barotrauma.GUICanvas")
    world.rt_children[canvas] = {}
    world.canvas_state = state
    return canvas
end

local function reset_stubs(opts)
    opts = opts or {}
    local scale = opts.scale or 1.0
    local canvas_w = opts.canvas_w or 1920
    local canvas_h = opts.canvas_h or 1080

    world = {
        hooks = {},
        patches = {},
        printed = {},
        rt_children = {},
        update_list = {},
        sprites = {},
        all_components = {},
        bar_size_writes = 0,
        scale = scale,
        disable_hud = opts.disable_hud == true,
        current_music = opts.current_music or {},
        current_music_accessible = false,
        fail_make_accessible = opts.fail_make_accessible == true,
        fail_music_read = opts.fail_music_read == true,
        fail_sprite = opts.fail_sprite == true,
        missing_files = opts.missing_files == true,
        fail_register = opts.fail_register == true,
        fail_frame = opts.fail_frame == true,
        fail_static = opts.fail_static == true,
        fail_hook_add = opts.fail_hook_add == true,
        fail_hook_patch = opts.fail_hook_patch == true,
        fail_config = opts.fail_config == true,
        fail_enum = opts.fail_enum == true,
        fail_place = opts.fail_place == true,
        text_scale = 1,
        frame_styles = {},
        fail_build_on_textblock = opts.fail_build_on_textblock,
        textblock_count = 0,
        top_bar_height = opts.top_bar_height or 28,
        hud_padding = opts.hud_padding or math.floor(11 * scale),
        button_area_top = opts.button_area_top or make_rect(11, 11, canvas_w - 22, 50),
        crew_area = opts.crew_area or make_rect(11, 72, 400, 600),
        chat_box_area = opts.chat_box_area or make_rect(11, canvas_h - 11 - 270, 475, 270),
        health_affliction_area = opts.health_affliction_area or make_rect(canvas_w - 170, canvas_h - 220, 142, 50),
        settings = opts.settings or {
            Corner = make_setting("TopRight"), Seconds = make_setting(5), AlwaysShow = make_setting(false),
        },
    }

    CLIENT = opts.client ~= false
    SERVER = opts.server == true

    Point = make_point
    Vector2 = make_vector2
    Vector4 = make_vector4
    Color = make_color

    -- The game rounds each font's size by itself, so a small Text Scale step can change one and not the other.
    local function title_width() return math.floor(10 * world.scale * world.text_scale + 0.5) end
    local function small_width() return math.floor(7 * world.scale * world.text_scale + 0.5) end
    world.small_font = make_font(nil, small_width)
    world.title_font = make_font(nil, title_width)
    world.vanilla_pkg = make_package("Vanilla")
    world.mod_pkg = make_package("Now Playing")
    world.music_mod_pkg = make_package("Music of The Abyss")

    local enabled_pkgs = engine_type("Barotrauma.ContentPackageManager+EnabledPackages", {
        All = function()
            return clr_enumerable(function()
                return { world.vanilla_pkg, world.mod_pkg, world.music_mod_pkg, }
            end)
        end,
    })
    local enabled_pkgs_proxy = setmetatable({}, {
        __index = function(_, key)
            if enabled_pkgs[key] then return enabled_pkgs[key]() end
            error("cannot access field " .. tostring(key) .. " of EnabledPackages", 2)
        end,
    })

    local cpm_members = engine_type("Barotrauma.ContentPackageManager", {
        VanillaCorePackage = function() return world.vanilla_pkg end,
        EnabledPackages = function() return enabled_pkgs_proxy end,
    })
    ContentPackageManager = setmetatable({}, {
        __index = function(_, key)
            if cpm_members[key] then return cpm_members[key]() end
            error("cannot access field " .. tostring(key) .. " of ContentPackageManager", 2)
        end,
    })

    local sound_members = engine_type("Barotrauma.SoundPlayer", {
        currentMusic = function()
            if not world.current_music_accessible then
                error("cannot access private field currentMusic of Barotrauma.SoundPlayer")
            end
            if world.fail_music_read then
                error("SoundPlayer.currentMusic read failed")
            end
            if world.music_userdata then return world.music_userdata end
            -- Return a fresh table copy with holes preserved (1..6), matching MoonSharp C# array copy.
            local copy = {}
            for i = 1, 6 do
                if world.current_music[i] ~= nil then
                    copy[i] = world.current_music[i]
                end
            end
            return copy
        end,
    })
    SoundPlayer = setmetatable({}, {
        __index = function(_, key)
            if sound_members[key] then return sound_members[key]() end
            error("cannot access field " .. tostring(key) .. " of SoundPlayer", 2)
        end,
    })

    local hud_members = engine_type("Barotrauma.HUDLayoutSettings", {
        Padding = function() return world.hud_padding end,
        ButtonAreaTop = function() return world.button_area_top end,
        CrewArea = function() return world.crew_area end,
        ChatBoxArea = function() return world.chat_box_area end,
        HealthBarAfflictionArea = function() return world.health_affliction_area end,
    })
    local hud_static = setmetatable({}, {
        __index = function(_, key)
            if hud_members[key] then return hud_members[key]() end
            error("cannot access field " .. tostring(key) .. " of HUDLayoutSettings", 2)
        end,
    })


    world.canvas = make_canvas(canvas_w, canvas_h)

    local style_members = engine_type("Barotrauma.GUIStyle", {
        Font = function() return make_font(8 * world.scale) end,
        SmallFont = function() return world.small_font end,
        SubHeadingFont = function() return world.title_font end,
        ItemFrameTopBarHeight = function() return math.floor(world.top_bar_height * math.min(world.scale, 1.1)) end,
    })
    local style_proxy = setmetatable({}, {
        __index = function(_, key)
            if style_members[key] then return style_members[key]() end
            error("cannot access field " .. tostring(key) .. " of GUIStyle", 2)
        end,
    })

    local gui_static_members = engine_type("Barotrauma.GUI", {
        Update = true,
        Scale = function() return world.scale end,
        DisableHUD = function() return world.disable_hud end,
    })
    -- LuaCs's GUI table has its own Canvas: the GUICanvas class, whose instance members raise (LibClient.lua).
    local canvas_static_members = engine_type("Barotrauma.GUICanvas", {
        Instance = function() return world.canvas end,
    })
    local canvas_static = setmetatable({}, {
        __index = function(_, key)
            if canvas_static_members[key] then return canvas_static_members[key]() end
            error("attempt to access instance member " .. tostring(key) .. " from a static userdata", 2)
        end,
    })
    local gui_static = setmetatable({}, {
        __index = function(_, key)
            if gui_static_members[key] then return gui_static_members[key]() end
            error("cannot access field " .. tostring(key) .. " of GUI", 2)
        end,
    })

    local function register_component(comp)
        world.all_components[#world.all_components + 1] = comp
        return comp
    end

    local function make_frame(rt, style, color)
        if world.fail_frame then error("simulated Frame build failure") end
        local visible = true
        local can_focus = true
        local user_data = nil
        local col = color or make_color(255, 255, 255, 255)
        local comp
        comp = clr_object({
            RectTransform = rt,
            Visible = prop(function() return visible end, function(v) visible = v == true end),
            CanBeFocused = prop(function() return can_focus end, function(v) can_focus = v == true end),
            UserData = prop(function() return user_data end, function(v) user_data = v end),
            Color = prop(function() return col end, function(v) col = v end),
            HoverColor = prop(function() return col end, function(v) col = v end),
            SelectedColor = prop(function() return col end, function(v) col = v end),
            PressedColor = prop(function() return col end, function(v) col = v end),
            DisabledColor = prop(function() return col end, function(v) col = v end),
            AddToGUIUpdateList = function()
                if visible then
                    world.update_list[#world.update_list + 1] = comp
                end
            end,
            RemoveFromGUIUpdateList = function()
                for i = #world.update_list, 1, -1 do
                    if world.update_list[i] == comp then
                        table.remove(world.update_list, i)
                    end
                end
            end,
        }, "Barotrauma.GUIFrame")
        rt.GUIComponent = comp
        world.frame_styles[#world.frame_styles + 1] = style or "(none)"
        return register_component(comp)
    end

    local function make_textblock(rt, text, _, font, _, _, _)
        world.textblock_count = world.textblock_count + 1
        if world.fail_build_on_textblock and world.textblock_count == world.fail_build_on_textblock then
            error("simulated TextBlock build failure")
        end
        local visible = true
        local can_focus = true
        local cur_text = tostring(text or "")
        local cur_font = font
        local cur_pad = make_vector4(0, 0, 0, 0)
        local overflow_clip = false
        local force_upper = FORCE_UPPER_CASE.Inherit
        local comp = clr_object({
            RectTransform = rt,
            Visible = prop(function() return visible end, function(v) visible = v == true end),
            CanBeFocused = prop(function() return can_focus end, function(v) can_focus = v == true end),
            Text = prop(function() return cur_text end, function(v)
                if world.fail_text then error("simulated text failure") end
                cur_text = tostring(v or "")
            end),
            Font = prop(function() return cur_font end, function(v) cur_font = v end),
            Padding = prop(
                function() return cur_pad end,
                function(v)
                    require_kind(v, "Vector4", "Padding")
                    cur_pad = v
                end
            ),
            OverflowClip = prop(function() return overflow_clip end, function(v) overflow_clip = v == true end),
            ForceUpperCase = prop(function() return force_upper end, function(v) force_upper = v end),
            OverrideTextColor = function(c)
                require_kind(c, "Color", "OverrideTextColor")
            end,
            SetTextPos = function() end,
        }, "Barotrauma.GUITextBlock")
        rt.GUIComponent = comp
        return register_component(comp)
    end

    local function make_image(rt, spr, scale_to_fit)
        local _ = scale_to_fit
        local visible = true
        local can_focus = true
        local load_async = true
        local cur_sprite = spr
        local comp = clr_object({
            RectTransform = rt,
            Visible = prop(function() return visible end, function(v) visible = v == true end),
            CanBeFocused = prop(function() return can_focus end, function(v) can_focus = v == true end),
            LoadAsynchronously = prop(function() return load_async end, function(v) load_async = v == true end),
            Sprite = prop(function() return cur_sprite end, function(v) cur_sprite = v end),
        }, "Barotrauma.GUIImage")
        rt.GUIComponent = comp
        return register_component(comp)
    end

    GUI = setmetatable({
        GUI = gui_static,
        Canvas = canvas_static,
        Style = style_proxy,
        RectTransform = make_rect_transform,
        Frame = make_frame,
        TextBlock = make_textblock,
        Image = make_image,
        Anchor = ANCHOR,
        Alignment = ALIGNMENT,
    }, {
        __index = function(_, key)
            return gui_static[key]
        end,
    })

    Sprite = function(path, origin)
        require_kind(origin, "Vector2", "Sprite origin")
        local removed = false
        local has_texture = not world.fail_sprite
        local spr = clr_object({
            Loaded = prop(function() return has_texture and not removed end),
            Remove = function()
                removed = true
            end,
        }, "Barotrauma.Sprite")
        world.sprites[#world.sprites + 1] = {
            path = path,
            sprite = spr,
            is_removed = function() return removed end,
        }
        return spr
    end

    File = {
        Exists = function(path) return not world.missing_files and path:sub(-17) == "/Images/scope.png" end,
    }

    LuaUserData = {
        RegisterType = function(type_name)
            if world.fail_register then error("RegisterType failed for " .. type_name) end
            return { type_name = type_name, }
        end,
        MakeFieldAccessible = function(desc, field_name)
            if world.fail_make_accessible then
                error("MakeFieldAccessible failed for " .. tostring(field_name))
            end
            if desc and desc.type_name == "Barotrauma.SoundPlayer" and field_name == "currentMusic" then
                world.current_music_accessible = true
            end
        end,
        -- As in LuaCs: a top-level game enum is not registered, so CreateStatic has nothing for it.
        CreateStatic = function(type_name)
            if world.fail_static then error("simulated CreateStatic failure") end
            if type_name == "Barotrauma.HUDLayoutSettings" then
                return hud_static
            end
            return nil
        end,
        CreateEnumTable = function(type_name)
            if world.fail_enum or type_name ~= "Barotrauma.ForceUpperCase" then
                error("tried to create an enum table with a type that doesn't exist: " .. tostring(type_name))
            end
            return FORCE_UPPER_CASE
        end,
    }

    SettingBase = { Boolean = "bool", Int32 = "int", Single = "float", Double = "double", String = "string", }
    SettingList = { String = "listString", }
    SettingRangeBase = { Int32 = "rangeInt", Single = "rangeFloat", }

    ConfigService = {
        TryGetConfig = function(kind, pkg, name)
            if world.fail_config then error("simulated config failure") end
            if pkg ~= world.mod_pkg then return false, nil end
            local kinds = { Corner = "listString", Seconds = "rangeInt", AlwaysShow = "bool", }
            local s = world.settings[name]
            if s ~= nil and kind == kinds[name] then
                return true, s
            end
            return false, nil
        end,
    }

    Hook = {
        HookMethodType = { Before = 0, After = 1, },
        Add = function(event_name, id, fn)
            if world.fail_hook_add then error("simulated Hook.Add failure") end
            world.hooks[event_name] = world.hooks[event_name] or {}
            world.hooks[event_name][id] = fn
        end,
        Patch = function(id, class_name, method_name, param_types, fn, hook_type)
            if world.fail_hook_patch then error("simulated Hook.Patch failure") end
            world.patches[id] = {
                id = id,
                class_name = class_name,
                method_name = method_name,
                param_types = param_types,
                fn = fn,
                hook_type = hook_type,
            }
        end,
    }
end

local function load_mod(opts)
    opts = opts or {}
    local mod_path = opts.path or MOD_DIR
    local info = opts.mod_info
    if info == nil then
        info = { Package = world.mod_pkg, }
    end
    print = function(line) world.printed[#world.printed + 1] = tostring(line) end
    local chunk = assert(loadfile(MOD_FILE))
    local ok, mod = pcall(chunk, mod_path, info)
    print = real_print
    if not ok then
        error(mod, 0)
    end
    return mod
end

local function step_gui(count)
    local patch = world.patches["NowPlaying.GUI.Update"]
    assert(patch ~= nil, "GUI.Update patch not registered")
    local last_results = nil
    print = function(line) world.printed[#world.printed + 1] = tostring(line) end
    for _ = 1, (count or 1) do
        world.update_list = {}
        local res = table.pack(pcall(patch.fn, nil, {}))
        if not res[1] then
            print = real_print
            error(res[2], 0)
        end
        last_results = res
    end
    print = real_print
    return last_results
end

local function fire_stop()
    print = function(line) world.printed[#world.printed + 1] = tostring(line) end
    for _, fn in pairs(world.hooks.stop or {}) do
        local ok, err = pcall(fn)
        if not ok then
            print = real_print
            error(err, 0)
        end
    end
    print = real_print
end

-- Tests -------------------------------------------------------------------------------------------------------------

test("client only: registers nothing when CLIENT is false", function()
    reset_stubs({ client = false, server = true, })
    local mod = load_mod()
    eq("enabled false", mod.enabled, false)
    eq("no patches", next(world.patches), nil)
    eq("no hooks", next(world.hooks), nil)
end)

test("registers one GUI.Update Before patch and no think hook", function()
    reset_stubs()
    local mod = load_mod()
    eq("enabled", mod.enabled, true)
    eq("no think hook", world.hooks.think, nil)
    local patch = world.patches["NowPlaying.GUI.Update"]
    check("patch registered", patch ~= nil)
    eq("patch class", patch.class_name, "Barotrauma.GUI")
    eq("patch method", patch.method_name, "Update")
    eq("patch parameter", patch.param_types[1], "System.Single")
    eq("patch before", patch.hook_type, Hook.HookMethodType.Before)
    eq("patch has one parameter", #patch.param_types, 1)
    -- Patch callback must return 0 values (plain return, never return nil).
    local res = step_gui(1)
    eq("patch returns 0 values", res.n, 1)
end)

test("title formatting: Layer prefix, underscores, both slash kinds, fallback", function()
    reset_stubs()
    local mod = load_mod()
    eq("forward slash", mod.format_title("Content/Sounds/Music/Wondrous Places.ogg"), "Wondrous Places")
    eq("backslash", mod.format_title("Content\\Sounds\\Music\\Wondrous Places.ogg"), "Wondrous Places")
    eq("mixed slashes", mod.format_title("Mods/Abyss\\Music/Ambience_of_the_Abyss.ogg"), "Ambience of the Abyss")
    eq("layer prefix 3", mod.format_title("Content/Sounds/Music/Layer 3 - Leaving Start Location.ogg"),
        "Leaving Start Location")
    eq("layer prefix 12", mod.format_title("Content/Sounds/Music/Layer 12 - Objective Complete.ogg"),
        "Objective Complete")
    eq("layer prefix with underscores", mod.format_title("Layer_1_-_Monsters_Nearby.ogg"), "Monsters Nearby")
    eq("intensity layer kept", mod.format_title("Content/Sounds/Music/Intensity Layer 1.ogg"), "Intensity Layer 1")
    eq("empty after layer prefix falls back to filename", mod.format_title("Music/Layer 1 - .ogg"), "Layer 1 - .ogg")
    eq("empty after underscores falls back to filename", mod.format_title("Music/___.ogg"), "___.ogg")
    eq("trimmed whitespace", mod.format_title("Music/  Waves of Jupiter  .ogg"), "Waves of Jupiter")
end)

test("vanilla and mod source formatting", function()
    reset_stubs()
    local mod = load_mod()
    local vanilla_clip = make_clip("Content/Sounds/Music/Wondrous Places.ogg", world.vanilla_pkg)
    local mod_clip = make_clip("Mods/Abyss/Music/Ambience.ogg", world.music_mod_pkg)
    local nil_pkg_clip = make_clip("Content/Sounds/Music/Unknown.ogg", nil)
    eq("vanilla source", mod.format_source(vanilla_clip), "Barotrauma soundtrack")
    eq("mod source", mod.format_source(mod_clip), "Music of The Abyss")
    eq("nil package source", mod.format_source(nil_pkg_clip), "Barotrauma soundtrack")
end)

test("nil slots, slots 2 to 6 ignored, crossfade nil, same song vs different song", function()
    reset_stubs()
    local mod = load_mod()
    -- All nil slots: stays hidden.
    step_gui(30)
    eq("all nil stays hidden", mod._debug_state().phase, "hidden")
    eq("nothing printed", #world.printed, 0)

    -- Songs only in slots 2 to 6 (table with holes): never shown.
    world.current_music = {
        [2] = make_clip("Content/Sounds/Music/Biome Noise Loop - Cold Caverns.ogg", world.vanilla_pkg),
        [4] = make_clip("Content/Sounds/Music/Intensity Layer 2.ogg", world.vanilla_pkg),
        [6] = make_clip("Content/Sounds/Music/Intensity Layer 4.ogg", world.vanilla_pkg),
    }
    step_gui(30)
    eq("slots 2-6 stay hidden", mod._debug_state().phase, "hidden")
    eq("slots 2-6 nothing printed", #world.printed, 0)

    -- Put a song in slot 1: polls on call 15 and prints first song line.
    local song_a = make_clip("Content/Sounds/Music/Wondrous Places.ogg", world.vanilla_pkg)
    world.current_music = { [1] = song_a, }
    step_gui(14)
    eq("not polled before 15th call", mod._debug_state().phase, "hidden")
    step_gui(1)
    eq("polled on 15th call", mod._debug_state().phase, "in")
    eq("first song log", world.printed[1], "[Now Playing] Wondrous Places (Barotrauma soundtrack)")

    -- Let card finish sliding in (0.26s ~ 16 calls), hold (5s = 300 calls), slide out (0.32s ~ 20 calls).
    step_gui(400)
    eq("slid out to hidden", mod._debug_state().phase, "hidden")

    -- Crossfade gap (nil) then same song A: must NOT show again.
    world.current_music = {}
    step_gui(30)
    eq("nil crossfade stays hidden", mod._debug_state().phase, "hidden")
    world.current_music = { [1] = make_clip("Content/Sounds/Music/Wondrous Places.ogg", world.vanilla_pkg), }
    step_gui(30)
    eq("same song after nil does not re-show", mod._debug_state().phase, "hidden")

    -- Different song B: shows again, and does NOT print a second log line.
    world.current_music = { [1] = make_clip("Mods/Abyss/Ambience of the Abyssopelagic.ogg", world.music_mod_pkg), }
    step_gui(15)
    eq("different song shows", mod._debug_state().phase, "in")
    eq("title updated", mod._debug_state().current_title, "Ambience of the Abyssopelagic")
    eq("source updated", mod._debug_state().current_source, "Music of The Abyss")
    eq("only first song printed", #world.printed, 1)
end)

test("unreadable SoundPlayer.currentMusic logs once and turns off", function()
    reset_stubs({ fail_make_accessible = true, })
    local mod = load_mod()
    eq("disabled on inaccessible field", mod.enabled, false)
    eq("state disabled", mod._debug_state().disabled, true)
    eq("logged once", #world.printed, 1)
    check("mentions currentMusic", world.printed[1]:find("currentMusic", 1, true) ~= nil)
    eq("no patch registered", next(world.patches), nil)
end)

test("long title and source shortened with ellipsis by measured width", function()
    reset_stubs()
    local mod = load_mod()
    local long_title = "Subaquatic Symphony for Hammer And Metal And Extra Long Orchestra Movement"
    local long_mod = make_package("A Very Long Music Mod Package Name That Exceeds The Card Width Easily")
    world.current_music = { [1] = make_clip("Content/Sounds/Music/" .. long_title .. ".ogg", long_mod), }
    step_gui(15)
    local st = mod._debug_state()
    local shown_title = st.title_tb.Text
    local shown_source = st.source_tb.Text
    check("title shortened with ...", shown_title:sub(-3) == "..." and #shown_title < #long_title)
    check("source shortened with ...", shown_source:sub(-3) == "..." and #shown_source < #long_mod.Name)
    local col_w = 380 - 96 - 22
    check("title fits measured width", st.title_tb.Font.MeasureString(shown_title).X <= col_w)
    check("source fits measured width", st.source_tb.Font.MeasureString(shown_source).X <= col_w)
    -- ItemUI top lip must not cover text.
    check("header clears ItemUI top lip", st.header_tb.RectTransform.AbsoluteOffset.Y >= world.top_bar_height)
    eq("title ForceUpperCase.No", st.title_tb.ForceUpperCase, FORCE_UPPER_CASE.No)
end)

test("DisableHUD skips adding card and freezes timing", function()
    reset_stubs()
    local mod = load_mod()
    world.current_music = { [1] = make_clip("Content/Sounds/Music/Wondrous Places.ogg", world.vanilla_pkg), }
    step_gui(15) -- starts sliding in
    step_gui(20) -- now in hold
    eq("in hold", mod._debug_state().phase, "hold")
    check("added to update list while visible", #world.update_list == 1)

    -- Turn on DisableHUD for 600 ticks (10 seconds > 5s default hold).
    world.disable_hud = true
    local writes_before = world.bar_size_writes
    step_gui(600)
    eq("not added to update list when DisableHUD", #world.update_list, 0)
    eq("still in hold (timing frozen)", mod._debug_state().phase, "hold")
    eq("bars did not move while DisableHUD", world.bar_size_writes, writes_before)

    -- Turn DisableHUD back off: card re-appears immediately and still has ~5s hold left.
    world.disable_hud = false
    step_gui(1)
    eq("added back to update list", #world.update_list, 1)
    eq("still in hold after resuming", mod._debug_state().phase, "hold")
    step_gui(250)
    eq("still holding at ~4.2s", mod._debug_state().phase, "hold")
    step_gui(80)
    check("leaves hold after full 5s", mod._debug_state().phase ~= "hold")
end)

test("each corner clears its HUD area and slides from nearest side edge", function()
    local corner_s = make_setting("TopRight")
    reset_stubs({ settings = { Corner = corner_s, }, })
    local mod = load_mod()
    world.current_music = { [1] = make_clip("Content/Sounds/Music/Wondrous Places.ogg", world.vanilla_pkg), }
    step_gui(15)

    -- What is drawn: starts off screen, slides, rests on the computed place.
    local function drawn() return mod._debug_state().card_frame.RectTransform.Rect end
    local first_x = drawn().X
    check("first frame is mostly off the right edge", first_x > 1920 - 380 and first_x < 1920)
    step_gui(20)
    eq("rests at x", drawn().X, 1920 - world.hud_padding - 380)
    eq("rests at y", drawn().Y, world.button_area_top.Bottom + world.hud_padding)

    -- TopRight: right edge minus Padding, below ButtonAreaTop, slides from right (+dx).
    local st = mod._debug_state()
    eq("TopRight x", st.rest_x, 1920 - world.hud_padding - 380)
    eq("TopRight y", st.rest_y, world.button_area_top.Bottom + world.hud_padding)
    check("TopRight slides from right", st.offscreen_dx > 0)

    -- TopLeft: below ButtonAreaTop, right of CrewArea, slides from left (-dx).
    corner_s._set("TopLeft")
    step_gui(1)
    st = mod._debug_state()
    eq("TopLeft drawn x", drawn().X, st.rest_x)
    eq("TopLeft drawn y", drawn().Y, st.rest_y)
    eq("TopLeft x", st.rest_x, world.crew_area.Right + world.hud_padding)
    eq("TopLeft y", st.rest_y, world.button_area_top.Bottom + world.hud_padding)
    check("TopLeft slides from left", st.offscreen_dx < 0)

    -- BottomLeft: above ChatBoxArea, slides from left (-dx).
    corner_s._set("BottomLeft")
    step_gui(1)
    st = mod._debug_state()
    eq("BottomLeft drawn x", drawn().X, st.rest_x)
    eq("BottomLeft drawn y", drawn().Y, st.rest_y)
    eq("BottomLeft x", st.rest_x, world.hud_padding)
    eq("BottomLeft y", st.rest_y, world.chat_box_area.Top - world.hud_padding - 96)
    check("BottomLeft slides from left", st.offscreen_dx < 0)

    -- BottomRight: above HealthBarAfflictionArea, slides from right (+dx).
    corner_s._set("BottomRight")
    step_gui(1)
    st = mod._debug_state()
    eq("BottomRight drawn x", drawn().X, st.rest_x)
    eq("BottomRight drawn y", drawn().Y, st.rest_y)
    eq("BottomRight x", st.rest_x, 1920 - world.hud_padding - 380)
    eq("BottomRight y", st.rest_y, world.health_affliction_area.Top - world.hud_padding - 96)
    check("BottomRight slides from right", st.offscreen_dx > 0)
end)

test("scale and canvas size change rebuild card with no leaked component", function()
    reset_stubs({ scale = 1.0, canvas_w = 1920, canvas_h = 1080, })
    local mod = load_mod()
    world.current_music = { [1] = make_clip("Content/Sounds/Music/Wondrous Places.ogg", world.vanilla_pkg), }
    step_gui(15)
    local first_frame = mod._debug_state().card_frame
    eq("1 child on canvas initially", #world.rt_children[world.canvas], 1)
    eq("initial width 380", first_frame.RectTransform.NonScaledSize.X, 380)

    -- Change GUI.Scale to 1.5 -> must rebuild and detach old frame.
    world.scale = 1.5
    step_gui(1)
    local second_frame = mod._debug_state().card_frame
    check("rebuilt on scale change", second_frame ~= first_frame)
    eq("old frame detached", first_frame.RectTransform.Parent, nil)
    eq("still 1 child on canvas", #world.rt_children[world.canvas], 1)
    eq("scaled width 570", second_frame.RectTransform.NonScaledSize.X, 570)
    eq("scaled height 144", second_frame.RectTransform.NonScaledSize.Y, 144)

    -- Change canvas size -> must rebuild again, still 1 child on canvas.
    world.canvas_state.w = 2560
    world.canvas_state.h = 1440
    step_gui(1)
    local third_frame = mod._debug_state().card_frame
    check("rebuilt on canvas resize", third_frame ~= second_frame)
    eq("still 1 child after resize", #world.rt_children[world.canvas], 1)
end)

test("live settings: Seconds, AlwaysShow, and invalid/missing fallbacks", function()
    local corner_s = make_setting("BogusCorner")
    local seconds_s = make_setting(999)
    local always_s = make_setting("not_a_bool")
    reset_stubs({
        settings = {
            Corner = corner_s,
            Seconds = seconds_s,
            AlwaysShow = always_s,
        },
    })
    local mod = load_mod()
    world.current_music = { [1] = make_clip("Content/Sounds/Music/Wondrous Places.ogg", world.vanilla_pkg), }
    step_gui(15)
    -- Invalid Corner falls back to TopRight.
    eq("invalid corner fallback", mod._debug_state().placed_corner, "TopRight")

    -- Invalid Seconds (999) falls back to 5s (not 999s!).
    step_gui(16) -- finish slide in
    step_gui(290)
    eq("still in hold before 5s", mod._debug_state().phase, "hold")
    step_gui(20)
    eq("slides out after 5s default", mod._debug_state().phase, "out")

    -- Turn AlwaysShow on live during slide-out: reverses back in and stays on screen forever.
    always_s._set(true)
    step_gui(1)
    eq("AlwaysShow reverses slide-out to in", mod._debug_state().phase, "in")
    step_gui(1000)
    eq("AlwaysShow keeps card in hold", mod._debug_state().phase, "hold")

    -- Set Seconds to 2 and turn AlwaysShow off: slides out after ~2s (120 ticks).
    seconds_s._set(2)
    always_s._set(false)
    step_gui(115)
    eq("holding just under 2s", mod._debug_state().phase, "hold")
    step_gui(10)
    eq("sliding out after 2s", mod._debug_state().phase, "out")

    -- Throwing setting falls back cleanly and logs once.
    seconds_s._set_throws(true)
    world.printed = {}
    step_gui(5)
    eq("throwing setting logged once", #world.printed, 1)
    world.current_music = { [1] = make_clip("Music/After The Failure.ogg", world.vanilla_pkg), }
    step_gui(15 + 16 + 200)
    eq("default 5 s used while the setting throws", mod._debug_state().phase, "hold")
end)

test("song change in each animation phase: hidden, in, hold, out", function()
    local seconds_s = make_setting(2)
    reset_stubs({ settings = { Seconds = seconds_s, }, })
    local mod = load_mod()

    -- Phase 1: hidden -> song 1 slides in.
    world.current_music = { [1] = make_clip("Music/Song One.ogg", world.vanilla_pkg), }
    step_gui(15)
    eq("hidden -> in", mod._debug_state().phase, "in")
    eq("song 1 title", mod._debug_state().title_tb.Text, "Song One")

    -- Wait until just before poll while still sliding in (tick 14 of 16 in slide-in -> 15 ticks after first poll
    -- would already be in hold; instead use progress check right inside "in").
    -- Actually slide-in takes 16 ticks (0.26*60 = 15.6), so 15 ticks later is STILL in "in" (15/15.6 = 0.96)!
    world.current_music = { [1] = make_clip("Music/Song Two.ogg", world.vanilla_pkg), }
    step_gui(14)
    eq("still in before 2nd poll", mod._debug_state().phase, "in")
    local prog_before = mod._debug_state().progress
    step_gui(1) -- 2nd poll hits during "in"!
    eq("song 2 swaps text in place during in", mod._debug_state().title_tb.Text, "Song Two")
    check("did not restart from 0 during in", mod._debug_state().progress >= prog_before)

    -- Finish slide-in and advance 90 ticks (~1.5s) into the 2s hold.
    step_gui(90)
    eq("in hold", mod._debug_state().phase, "hold")

    -- Phase 3: hold -> song 3 swaps text in place and restarts the 2s hold!
    world.current_music = { [1] = make_clip("Music/Song Three.ogg", world.vanilla_pkg), }
    step_gui(15)
    eq("still in hold on song 3", mod._debug_state().phase, "hold")
    eq("song 3 text", mod._debug_state().title_tb.Text, "Song Three")
    step_gui(105) -- 105 more ticks (< 120): if hold had NOT restarted it would already have slid out!
    eq("hold was restarted", mod._debug_state().phase, "hold")

    -- Let hold expire and move halfway into slide-out (~10 ticks into 19-tick slide-out).
    step_gui(25)
    eq("now sliding out", mod._debug_state().phase, "out")
    local out_prog = mod._debug_state().progress
    check("midway in slide-out", out_prog > 0.1 and out_prog < 0.95)

    -- Phase 4: out -> song 4 reverses and slides back in from current position (no jump to 0 or 1).
    world.current_music = { [1] = make_clip("Music/Song Four.ogg", world.vanilla_pkg), }
    -- Poll aligns on multiples of 15: step until poll triggers while still in "out".
    -- We are at 15+15+90+15+105+25 = 265 ticks -> 5 ticks to next poll (270), still in "out"!
    step_gui(4)
    local out_before_poll = mod._debug_state().progress
    eq("still in out before poll", mod._debug_state().phase, "out")
    step_gui(1)
    local st = mod._debug_state()
    eq("out -> in on song 4", st.phase, "in")
    eq("song 4 text", st.title_tb.Text, "Song Four")
    check("slides back in from current position (no reset to 0)", st.progress > out_before_poll and st.progress < 1)
end)

test("stop then rerun leaves one card, no orphan on canvas, and releases sprite", function()
    reset_stubs()
    local mod1 = load_mod()
    world.current_music = { [1] = make_clip("Content/Sounds/Music/Wondrous Places.ogg", world.vanilla_pkg), }
    step_gui(15)
    eq("1 sprite loaded", #world.sprites, 1)
    eq("sprite alive", world.sprites[1].is_removed(), false)
    eq("1 card on canvas", #world.rt_children[world.canvas], 1)

    local old_callback = world.patches["NowPlaying.GUI.Update"].fn
    fire_stop()
    world.update_list = {}
    for _ = 1, 40 do old_callback(nil, {}) end
    eq("the old callback adds nothing after stop", #world.update_list, 0)
    eq("old card detached on stop", #world.rt_children[world.canvas], 0)
    eq("old sprite released on stop", world.sprites[1].is_removed(), true)
    eq("mod1 disabled", mod1.enabled, false)

    -- Rerun (simulating cl_reloadlua).
    local mod2 = load_mod()
    eq("mod2 enabled", mod2.enabled, true)
    step_gui(15)
    eq("still exactly 1 card on canvas", #world.rt_children[world.canvas], 1)
    eq("new sprite loaded and alive", world.sprites[2].is_removed(), false)
end)

test("a music read that starts failing mid-game turns the mod off", function()
    reset_stubs()
    local mod = load_mod()
    step_gui(30)
    eq("on while reads work", mod.enabled, true)
    world.fail_music_read = true
    step_gui(30)
    eq("off after repeated failed reads", mod.enabled, false)
end)

local SONG = "Content/Sounds/Music/Wondrous Places.ogg"

test("startup failures log one line, turn the mod off and add no patch", function()
    for _, flag in ipairs({ "fail_static", "fail_hook_add", "fail_hook_patch", }) do
        reset_stubs({ [flag] = true, })
        local mod = load_mod()
        eq(flag .. " turns off", mod.enabled, false)
        eq(flag .. " logs once", #world.printed, 1)
        eq(flag .. " leaves no patch", next(world.patches), nil)
    end
end)

test("a missing scope.png never reaches the Sprite constructor", function()
    reset_stubs({ missing_files = true, })
    local mod = load_mod()
    world.current_music = { [1] = make_clip(SONG, world.vanilla_pkg), }
    step_gui(15)
    world.scale = 1.25
    step_gui(5)
    eq("no sprite made", #world.sprites, 0)
    eq("card shown without the icon", mod._debug_state().title_tb.Text, "Wondrous Places")
    local scope_logs = 0
    for _, line in ipairs(world.printed) do
        if line:find("scope.png", 1, true) then scope_logs = scope_logs + 1 end
    end
    eq("logged once", scope_logs, 1)
end)

test("each step of reaching the music field names itself when it fails", function()
    for flag, words in pairs({
        fail_register = "register SoundPlayer",
        fail_make_accessible = "open the private field",
        fail_music_read = "could not read SoundPlayer.currentMusic",
    }) do
        reset_stubs({ [flag] = true, })
        local mod = load_mod()
        eq(flag .. " turns off", mod.enabled, false)
        eq(flag .. " logs once", #world.printed, 1)
        check(flag .. " is named", world.printed[1]:find(words, 1, true) ~= nil, world.printed[1])
    end
end)

local function start_round()
    for _, fn in pairs(world.hooks.roundStart) do fn() end
end

test("round start waits until one song stays", function()
    reset_stubs()
    local mod = load_mod()
    start_round()
    for i = 1, 3 do -- the game tries three songs, 8 s each
        world.current_music = { [1] = make_clip("Music/Try " .. i .. ".ogg", world.vanilla_pkg), }
        step_gui(8 * 60)
        eq("song " .. i .. " not shown", mod._debug_state().phase, "hidden")
    end
    world.current_music = {}
    step_gui(60) -- a gap between songs
    world.current_music = { [1] = make_clip(SONG, world.vanilla_pkg), }
    step_gui(10 * 60)
    eq("not yet after 10 s", mod._debug_state().phase, "hidden")
    step_gui(75)
    eq("shown after 11 s", mod._debug_state().title_tb.Text, "Wondrous Places")
    world.current_music = { [1] = make_clip("Music/Second Song.ogg", world.vanilla_pkg), }
    step_gui(16)
    eq("later songs show at once", mod._debug_state().title_tb.Text, "Second Song")
end)

test("Always show does not keep the old song's name while a new round settles", function()
    reset_stubs({ settings = { AlwaysShow = make_setting(true), }, })
    local mod = load_mod()
    world.current_music = { [1] = make_clip("Music/Old Song.ogg", world.vanilla_pkg), }
    step_gui(60)
    start_round()
    step_gui(60)
    eq("same song playing on: card stays", mod._debug_state().phase, "hold")
    world.current_music = { [1] = make_clip(SONG, world.vanilla_pkg), }
    step_gui(40)
    eq("another song: card leaves", mod._debug_state().phase, "hidden")
    step_gui(9 * 60)
    eq("and stays away", mod._debug_state().phase, "hidden")
    step_gui(2 * 60)
    eq("then shows the song that stayed", mod._debug_state().title_tb.Text, "Wondrous Places")
    eq("and keeps it", mod._debug_state().phase, "hold")
    start_round() -- a second round, quiet at first
    world.current_music = {}
    step_gui(5 * 60)
    world.current_music = { [1] = make_clip("Music/Second Song.ogg", world.vanilla_pkg), }
    step_gui(60)
    eq("the second round counts from zero", mod._debug_state().phase, "hidden")
end)

test("round start stops waiting after 45 s, also after a quiet start", function()
    reset_stubs()
    local mod = load_mod()
    start_round()
    for i = 1, 44 do
        world.current_music = { [1] = make_clip("Music/Try " .. i .. ".ogg", world.vanilla_pkg), }
        step_gui(60)
    end
    eq("still waiting at 44 s", mod._debug_state().phase, "hidden")
    step_gui(75)
    eq("shown at 45 s", mod._debug_state().phase, "hold")
    reset_stubs()
    mod = load_mod()
    start_round()
    step_gui(46 * 60) -- no music
    world.current_music = { [1] = make_clip(SONG, world.vanilla_pkg), }
    step_gui(16)
    eq("no wait after 45 s of quiet", mod._debug_state().phase, "in")
    start_round()
    world.current_music = { [1] = make_clip("Music/Second Song.ogg", world.vanilla_pkg), }
    step_gui(16)
    eq("the next round waits again", mod._debug_state().title_tb.Text, "Wondrous Places")
end)

test("a failed Frame leaves nothing on the canvas and the next tick rebuilds", function()
    reset_stubs({ fail_frame = true, })
    local mod = load_mod()
    world.current_music = { [1] = make_clip(SONG, world.vanilla_pkg), }
    step_gui(15)
    eq("no orphan RectTransform", #world.rt_children[world.canvas], 0)
    world.fail_frame = false
    step_gui(1)
    eq("one card after the retry", #world.rt_children[world.canvas], 1)
    eq("panel style", world.frame_styles[1], "ItemUI")
    eq("title after the retry", mod._debug_state().title_tb.Text, "Wondrous Places")
end)

test("a card that cannot be placed is removed and rebuilt", function()
    reset_stubs({ fail_place = true, })
    local mod = load_mod()
    world.current_music = { [1] = make_clip(SONG, world.vanilla_pkg), }
    step_gui(15)
    eq("no half-placed card", mod._debug_state().card_frame, nil)
    eq("nothing on the canvas", #world.rt_children[world.canvas], 0)
    world.fail_place = false
    step_gui(1)
    eq("rebuilt", #world.rt_children[world.canvas], 1)
end)

test("a text update that fails once is retried for the same song", function()
    reset_stubs()
    local mod = load_mod()
    world.current_music = { [1] = make_clip(SONG, world.vanilla_pkg), }
    step_gui(20)
    world.current_music = { [1] = make_clip("Music/Second Song.ogg", world.vanilla_pkg), }
    world.fail_text = true
    step_gui(12)
    eq("old text while it fails", mod._debug_state().title_tb.Text, "Wondrous Places")
    world.fail_text = false
    step_gui(1)
    eq("new text on the next tick", mod._debug_state().title_tb.Text, "Second Song")
end)

test("AlwaysShow brings the card back after it left, and shows a first song", function()
    local always = make_setting(false)
    reset_stubs({ settings = { AlwaysShow = always, }, })
    local mod = load_mod()
    always._set(true)
    step_gui(30)
    eq("no card before any song", mod._debug_state().phase, "hidden")
    always._set(false)
    world.current_music = { [1] = make_clip(SONG, world.vanilla_pkg), }
    step_gui(15 + 16 + 300 + 30)
    eq("card has left", mod._debug_state().phase, "hidden")
    always._set(true)
    step_gui(1)
    eq("slides in again", mod._debug_state().phase, "in")
    step_gui(900)
    eq("stays", mod._debug_state().phase, "hold")
end)

test("a Text Scale change cuts the title again", function()
    reset_stubs()
    local mod = load_mod()
    world.current_music = { [1] = make_clip("Music/Moribund In An Underwater.ogg", world.vanilla_pkg), }
    step_gui(15)
    eq("fits at 100%", mod._debug_state().title_tb.Text, "Moribund In An Underwater")
    world.text_scale = 1.06
    eq("only the title font grows", world.title_font.Size - world.small_font.Size, 4)
    step_gui(1)
    check("shortened at 106%", mod._debug_state().title_tb.Text:sub(-3) == "...")
    eq("still one card", #world.rt_children[world.canvas], 1)
end)

test("a Text Scale step that changes only the small font cuts the source again", function()
    reset_stubs()
    local mod = load_mod()
    world.text_scale = 1.06
    local pkg = make_package("A Music Mod With A Fairly Long Name X")
    world.current_music = { [1] = make_clip(SONG, pkg), }
    step_gui(15)
    eq("fits at 106%", mod._debug_state().source_tb.Text, "A Music Mod With A Fairly Long Name X")
    world.text_scale = 1.08
    eq("the title font keeps its size", world.title_font.Size, 11)
    eq("the small font grows", world.small_font.Size, 8)
    step_gui(1)
    check("shortened at 108%", mod._debug_state().source_tb.Text:sub(-3) == "...")
    step_gui(5)
    eq("still one card", #world.rt_children[world.canvas], 1)
end)

test("a music array that arrives as userdata counts from 0", function()
    reset_stubs()
    local mod = load_mod()
    local real_type = type
    world.music_userdata = { [1] = make_clip("Music/Noise Loop.ogg", world.vanilla_pkg), }
    rawset(_G, "type", function(v) return v == world.music_userdata and "userdata" or real_type(v) end)
    step_gui(15)
    local phase_empty = mod._debug_state().phase
    world.music_userdata[0] = make_clip(SONG, world.vanilla_pkg)
    step_gui(15)
    rawset(_G, "type", real_type)
    eq("an empty slot 0 does not show slot 1", phase_empty, "hidden")
    eq("title from slot 0", mod._debug_state().title_tb.Text, "Wondrous Places")
end)

test("settings and capitals that cannot be read are logged and use defaults", function()
    reset_stubs({ fail_config = true, fail_enum = true, })
    local mod = load_mod()
    eq("three settings and the capitals logged", #world.printed, 4)
    world.current_music = { [1] = make_clip(SONG, world.vanilla_pkg), }
    step_gui(15)
    eq("still shows", mod._debug_state().phase, "in")
    eq("default corner", mod._debug_state().placed_corner, "TopRight")
end)

test("fit_text: failed measure, narrow column, accented letters", function()
    reset_stubs()
    local mod = load_mod()
    local font = GUI.Style.SubHeadingFont
    eq("column narrower than the dots", mod.fit_text("Some Song", font, 20), "...")
    -- 7 characters fit; on reference Lua the cut would land inside the two-byte letter.
    local cut = mod.fit_text("abc\195\169\195\169fghijkl", font, 70)
    check("ends with dots", cut:sub(-3) == "...")
    check("no half letter", cut:sub(1, -4):match("[\195]$") == nil)
    world.fail_measure = true
    print = function(line) world.printed[#world.printed + 1] = tostring(line) end
    local whole = mod.fit_text("Some Song", font, 20)
    mod.fit_text("Some Song", font, 20)
    print = real_print
    eq("whole text when it cannot measure", whole, "Some Song")
    eq("logged once", #world.printed, 1)
end)

test("partial build failure cleans up component and missing scope.png logs once", function()
    reset_stubs({ fail_build_on_textblock = 2, })
    local _ = load_mod()
    world.current_music = { [1] = make_clip("Content/Sounds/Music/Wondrous Places.ogg", world.vanilla_pkg), }
    step_gui(15)
    eq("no leaked component on canvas after partial build failure", #world.rt_children[world.canvas], 0)

    -- Missing scope.png logs once and card still shows without icon.
    reset_stubs({ fail_sprite = true, })
    local mod = load_mod()
    world.current_music = { [1] = make_clip("Content/Sounds/Music/Wondrous Places.ogg", world.vanilla_pkg), }
    step_gui(15)
    local st = mod._debug_state()
    check("card built without scope image", st.card_frame ~= nil and st.scope_img == nil)
    eq("title still shown", st.title_tb.Text, "Wondrous Places")
    -- Scale rebuild must NOT log scope missing a second time.
    local scope_logs = 0
    for i = 1, #world.printed do
        if world.printed[i]:find("scope.png", 1, true) then scope_logs = scope_logs + 1 end
    end
    eq("scope missing logged once", scope_logs, 1)
    world.scale = 1.25
    step_gui(1)
    local scope_logs_after = 0
    for i = 1, #world.printed do
        if world.printed[i]:find("scope.png", 1, true) then scope_logs_after = scope_logs_after + 1 end
    end
    eq("scope missing still logged only once after rebuild", scope_logs_after, 1)
end)

test("error cut-off after 10 consecutive failing calls hides card and turns off", function()
    reset_stubs()
    local mod = load_mod()
    world.current_music = { [1] = make_clip("Content/Sounds/Music/Wondrous Places.ogg", world.vanilla_pkg), }
    step_gui(15)
    eq("visible before errors", mod._debug_state().phase, "in")

    -- A GUI that raises on every read makes each tick fail: 9 calls, one good call, then 10.
    local real_gui = GUI
    local bad_gui = setmetatable({}, {
        __index = function() error("simulated GUI error") end,
    })
    world.printed = {}
    GUI = bad_gui
    step_gui(9)
    eq("still enabled after 9 errors", mod.enabled, true)
    eq("error logged once during 9 failures", #world.printed, 1)

    -- 1 good call resets the consecutive error counter.
    GUI = real_gui
    step_gui(1)
    eq("consecutive errors reset", mod._debug_state().consecutive_errors, 0)

    -- Now 10 consecutive errors turn the mod off and remove the card.
    GUI = bad_gui
    step_gui(10)
    GUI = real_gui
    eq("disabled after 10 consecutive errors", mod.enabled, false)
    eq("phase hidden", mod._debug_state().phase, "hidden")
    eq("card removed from canvas", #world.rt_children[world.canvas], 0)
    eq("sprite released on turn_off", world.sprites[1].is_removed(), true)
end)

test("every component in the card has CanBeFocused = false and bars update at most every 4 calls", function()
    reset_stubs()
    load_mod()
    world.current_music = { [1] = make_clip("Content/Sounds/Music/Wondrous Places.ogg", world.vanilla_pkg), }
    step_gui(15)
    check("components created", #world.all_components >= 9)
    for i = 1, #world.all_components do
        eq("component " .. i .. " unfocusable", world.all_components[i].CanBeFocused, false)
    end

    -- Equalizer bars: 3 ticks after show -> 0 bar updates; 4th tick -> updates.
    local writes_at_show = world.bar_size_writes
    step_gui(3)
    eq("no bar update before 4th call", world.bar_size_writes, writes_at_show)
    step_gui(1)
    check("bars updated on 4th call", world.bar_size_writes > writes_at_show)
end)

test("titles of real file names", function()
    reset_stubs()
    local mod = load_mod()
    local names = {
        ["Content/Sounds/Music/Water Of The SSN Rusty Clown.ogg"] = "Water Of The SSN Rusty Clown",
        ["Content/Sounds/Music/Space Miner's Song.ogg"] = "Space Miner's Song",
        ["Content/Sounds/Music/Layer 11 - Crush Depth.ogg"] = "Crush Depth",
        ["Content/Sounds/Music/Tenebrous Brothers Carnival - Prelude.ogg"] = "Tenebrous Brothers Carnival - Prelude",
        ["%ModDir%/Sounds/Music/Menu Music 2.ogg"] = "Menu Music 2",
    }
    for path, title in pairs(names) do eq("title of " .. path, mod.format_title(path), title) end
end)

-- NOW_PLAYING_SOUNDS: paths of real sounds.xml files, separated by ";". Each must open and hold music.
local real_sounds = os.getenv("NOW_PLAYING_SOUNDS")
if real_sounds == nil or real_sounds == "" then
    real_print("skipped: every song in real sounds.xml files (set NOW_PLAYING_SOUNDS)")
else
    test("format_title over every song in the given sounds.xml files", function()
        reset_stubs()
        local mod = load_mod()
        for xml_path in real_sounds:gmatch("[^;]+") do
            local f, err = io.open(xml_path, "r")
            check("opens a sounds.xml", f ~= nil, tostring(err))
            if f then
                local content = f:read("*a"):gsub("<!%-%-.-%-%->", "") -- without commented-out songs
                f:close()
                local songs, bad = 0, {}
                for tag in content:gmatch("<music%s+[^>]->") do
                    local file_attr = tag:match('file="([^"]+)"')
                    if file_attr then
                        songs = songs + 1
                        local title = mod.format_title(file_attr)
                        if title == "" or title:find("_", 1, true) or title:sub(-4):lower() == ".ogg"
                            or title:match("^Layer%s+%d+%s*%-") then
                            bad[#bad + 1] = file_attr
                        end
                    end
                end
                check("the file holds music", songs > 0)
                eq("odd titles in " .. songs .. " songs", table.concat(bad, "; "), "")
            end
        end
    end)
end

-- Engine members output ---------------------------------------------------------------------------------------------

for i = 1, #(arg or {}) do
    if arg[i] == "--engine-members" then
        local path = assert(arg[i + 1], "--engine-members needs a file name")
        local lines = {}
        for line in pairs(engine_names) do
            lines[#lines + 1] = line .. "\n"
        end
        table.sort(lines)
        real_print(string.format("engine members: %d names; %d objects made by clr_object without a type "
            .. "are not in them", #lines, untyped_objects))
        local file = assert(io.open(path, "w"))
        assert(file:write(table.concat(lines)))
        assert(file:close())
    end
end

real_print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
