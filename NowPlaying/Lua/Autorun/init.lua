-- Now Playing: client-side card that slides in when the main music track changes, naming the song and its mod or
-- soundtrack. Needs Lua For Barotrauma (LuaCs).
--
-- Runs in one Hook.Patch (Before) on static Barotrauma.GUI.Update, which GameMain.Update calls once per 60 Hz tick,
-- paused or not (GameMain.cs:825), just before the game collects the components to draw. It is too large for the JIT
-- to inline, so the patch always runs; small neighbours such as FileSelection.AddToGUIUpdateList can be inlined.
-- LuaCs runs scripts in the lobby, a round and the editors, not in the main menu, and loading screens skip GUI.Update.
-- Re-running on cl_reloadlua cleans up through the "stop" hook.

local M = {}
M.Path = ...
local mod_info = select(2, ...)
M.Package = type(mod_info) == "table" and mod_info.Package or nil

M.VERSION = "0.1.0"
M.PACKAGE_NAME = "Now Playing"
M.VANILLA_SOURCE = "Barotrauma soundtrack"
M.CARD_TAG = "NowPlaying.card"
M.PATCH_ID = "NowPlaying.GUI.Update"
M.STOP_HOOK_ID = "NowPlaying.stop"
M.ROUND_HOOK_ID = "NowPlaying.roundStart"

M.DT = 1 / 60
M.POLL_INTERVAL = 15

-- At round start the game may start a few songs before one fits the place. It rechecks every 5 s and fades the old
-- song for about 5 s more, so a song that lasted 11 s normally stays. Counted in polls of 0.25 s.
M.SETTLE_POLLS = 44
M.SETTLE_MAX_POLLS = 180 -- after 45 s show whatever plays
M.BAR_INTERVAL = 4
M.SLIDE_IN_SECONDS = 0.26
M.SLIDE_OUT_SECONDS = 0.32
M.MAX_ERRORS = 10

M.REF_WIDTH = 380
M.REF_HEIGHT = 96
M.REF_SCOPE_X = 20
M.REF_SCOPE_Y = 17
M.REF_SCOPE_SIZE = 62
M.REF_TEXT_X = 96
M.REF_BAR_STEP = 4
M.REF_BAR_WIDTH = 2.5
M.REF_HEADER_OFFSET_X = 21
M.REF_RIGHT_PAD = 22
M.REF_TOP_LIP = 28
M.REF_BOTTOM_LIP = 14

M.CORNERS = {
    TopRight = true,
    TopLeft = true,
    BottomLeft = true,
    BottomRight = true,
}
M.DEFAULT_CORNER = "TopRight"
M.MIN_SECONDS = 2
M.MAX_SECONDS = 30
M.DEFAULT_SECONDS = 5
M.DEFAULT_ALWAYS_SHOW = false

M.CORNER_SETTING = "Corner"
M.SECONDS_SETTING = "Seconds"
M.ALWAYS_SHOW_SETTING = "AlwaysShow"

M.enabled = false

local BAR_FREQS = { 0.37, 0.53, 0.43, 0.61, }
local BAR_PHASES = { 0.4, 1.7, 3.1, 4.6, }

local function round(value)
    return math.floor(value + 0.5)
end

local function clamp(value, lo, hi)
    if value < lo then return lo end
    if value > hi then return hi end
    return value
end

function M.log(message)
    print("[Now Playing] " .. tostring(message))
end

local logged = {}

local function log_once(key, message)
    if logged[key] then return end
    logged[key] = true
    M.log(message)
end

-- Pure formatting and layout helpers --------------------------------------------------------------------------------

-- Extracts a readable song title from a SoundPath.Value (both slash kinds).
function M.format_title(path)
    if type(path) ~= "string" then
        return ""
    end
    local cleaned = path:gsub("[/\\]+$", "")
    if cleaned == "" then
        return ""
    end
    local file_name = cleaned:match("([^/\\]+)$") or cleaned
    local stem = file_name:match("^(.+)%.[^%.]+$") or file_name
    local title = stem:gsub("_", " ")
    title = title:gsub("^%s*[Ll][Aa][Yy][Ee][Rr]%s+%d+%s*%-%s*", "", 1)
    title = title:match("^%s*(.-)%s*$") or ""
    if title == "" then
        return file_name
    end
    return title
end

-- Returns the package name for a music clip, or "Barotrauma soundtrack" for the vanilla core package.
function M.format_source(clip)
    if clip == nil then
        return M.VANILLA_SOURCE
    end
    local pkg = clip.ContentPackage
    local vanilla = ContentPackageManager ~= nil and ContentPackageManager.VanillaCorePackage or nil
    if pkg == nil or (vanilla ~= nil and pkg == vanilla) then
        return M.VANILLA_SOURCE
    end
    local name = pkg.Name
    if type(name) == "string" then
        local trimmed = name:match("^%s*(.-)%s*$")
        if trimmed ~= nil and trimmed ~= "" then
            return trimmed
        end
    end
    return M.VANILLA_SOURCE
end

local function measure_width(font, text)
    if font == nil or text == "" then
        return 0
    end
    local ok, size = pcall(function() return font.MeasureString(text) end)
    if ok and size ~= nil and type(size.X) == "number" then
        return size.X
    end
    log_once("measure", "could not measure text (" .. tostring(size) .. "); long titles are not shortened.")
    return nil
end

-- Shortens text with "..." using the font's measured pixel width so it fits within max_width.
function M.fit_text(text, font, max_width)
    if type(text) ~= "string" or text == "" or max_width <= 0 then
        return ""
    end
    local full_w = measure_width(font, text)
    if full_w == nil or full_w <= max_width then
        return text
    end
    local ellipsis = "..."
    local ellipsis_w = measure_width(font, ellipsis) or 0
    if ellipsis_w >= max_width then
        return ellipsis
    end
    local lo, hi = 0, #text
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        local cand = text:sub(1, mid):gsub("%s+$", "") .. ellipsis
        local cw = measure_width(font, cand)
        if cw ~= nil and cw <= max_width then
            lo = mid
        else
            hi = mid - 1
        end
    end
    -- Avoid splitting a multi-byte UTF-8 character on reference Lua (continuation bytes are 0x80..0xBF).
    while lo > 0 and lo < #text do
        local b = string.byte(text, lo + 1)
        if b ~= nil and b >= 128 and b < 192 then
            lo = lo - 1
        else
            break
        end
    end
    local prefix = text:sub(1, lo):gsub("%s+$", "")
    return prefix .. ellipsis
end

-- Computes resting (x, y) and horizontal off-screen slide delta for the chosen corner.
function M.compute_placement(corner, card_w, card_h, canvas_w, canvas_h, hud)
    local pad = hud.Padding
    local x, y, edge
    if corner == "TopLeft" then
        x = hud.CrewArea.Right + pad
        y = hud.ButtonAreaTop.Bottom + pad
        edge = "left"
    elseif corner == "BottomLeft" then
        x = pad
        y = hud.ChatBoxArea.Top - pad - card_h
        edge = "left"
    elseif corner == "BottomRight" then
        x = canvas_w - pad - card_w
        y = hud.HealthBarAfflictionArea.Top - pad - card_h
        edge = "right"
    else
        x = canvas_w - pad - card_w
        y = hud.ButtonAreaTop.Bottom + pad
        edge = "right"
    end
    x = clamp(round(x), 0, math.max(0, canvas_w - card_w))
    y = clamp(round(y), 0, math.max(0, canvas_h - card_h))
    local offscreen_dx
    if edge == "right" then
        offscreen_dx = canvas_w - x
    else
        offscreen_dx = -(x + card_w)
    end
    return x, y, offscreen_dx
end

-- Client-only gate (Spec a) -----------------------------------------------------------------------------------------

if not CLIENT then
    return M
end

-- Logging and safe collection iteration -----------------------------------------------------------------------------

local function list_count(collection)
    local ok, count = pcall(function() return collection.Count end)
    if ok and type(count) == "number" then
        return count
    end
    return nil
end

local function each(collection, fn)
    if collection == nil then return end
    local count = list_count(collection)
    if count ~= nil then
        for i = 0, count - 1 do
            fn(collection[i])
        end
        return
    end
    if type(collection) == "table" then
        for _, value in ipairs(collection) do
            fn(value)
        end
        return
    end
    for value in collection do
        fn(value)
    end
end

-- State -------------------------------------------------------------------------------------------------------------

local disabled = false
local consecutive_errors = 0
local poll_calls = 0
local bar_calls = 0
local bar_step = 0
local logged_first_song = false
local texts_pending = false -- the song's texts are not on the card yet; retried every tick until they are

local last_shown_path = nil

local settling = false -- a round just started: wait until one song stays
local settle_path = nil
local settle_same = 0 -- polls that saw settle_path
local settle_total = 0
local current_title = ""
local current_source = ""

-- Animation state: "hidden" | "in" | "hold" | "out"
local phase = "hidden"
local progress = 0 -- 0 = off-screen, 1 = resting position
local in_u = 0
local out_u = 0
local hold_elapsed = 0

-- Card UI references (kept locally; never calls component.GetChild(i)).
local card_frame = nil
local scope_img = nil
local bars = nil
local bar_heights = { 0, 0, 0, 0, }
local bar_x = { 0, 0, 0, 0, }
local bar_w = 2
local bar_min_h = 3
local bar_max_h = 11
local bar_bottom = 0
local header_tb = nil
local title_tb = nil
local source_tb = nil
local title_font = nil
local source_font = nil
local col_width = 0

local built_scale = nil
local built_title_size = nil
local built_source_size = nil
local built_canvas_w = nil
local built_canvas_h = nil
local placed_corner = nil
local rest_x = 0
local rest_y = 0
local offscreen_dx = 0
local last_slide_dx = nil

local scope_sprite = nil
local scope_missing = false

-- Engine reflection and static references ---------------------------------------------------------------------------

local hud_layout = nil
local force_upper_no = nil

local color_green = nil
local color_cream = nil
local color_grey = nil

local function destroy_card()
    local frame = card_frame
    card_frame = nil
    scope_img = nil
    bars = nil
    header_tb = nil
    title_tb = nil
    source_tb = nil
    title_font = nil
    source_font = nil
    built_scale = nil
    built_canvas_w = nil
    built_canvas_h = nil
    placed_corner = nil
    last_slide_dx = nil
    bar_heights[1] = 0
    bar_heights[2] = 0
    bar_heights[3] = 0
    bar_heights[4] = 0
    if frame ~= nil then
        pcall(function() frame.Visible = false end)
        pcall(function() frame.RemoveFromGUIUpdateList(true) end)
        pcall(function() frame.RectTransform.ClearChildren() end)
        pcall(function() frame.RectTransform.Parent = nil end)
    end
end

local function release_sprite()
    local spr = scope_sprite
    scope_sprite = nil
    if spr ~= nil then
        pcall(function() spr.Remove() end)
    end
end

local function turn_off(message)
    disabled = true
    M.enabled = false
    phase = "hidden"
    progress = 0
    destroy_card()
    release_sprite()
    log_once("off", message .. " Now Playing is off until the next load.")
end

-- Resolve our package for Mod Settings lookup (uses mod_info.Package, else scans enabled packages).
local function resolve_package()
    if M.Package ~= nil then
        return M.Package
    end
    if ContentPackageManager == nil then
        return nil
    end
    local found = nil
    pcall(function()
        local enabled = ContentPackageManager.EnabledPackages
        if enabled == nil or enabled.All == nil then return end
        each(enabled.All, function(pkg)
            if found == nil and pkg ~= nil and pkg.Name == M.PACKAGE_NAME then
                found = pkg
            end
        end)
    end)
    M.Package = found
    return found
end

local function find_setting(name, kinds)
    local pkg = resolve_package()
    if ConfigService == nil or pkg == nil then
        M.log("setting " .. name .. " is not available (no settings service or package); its default is used.")
        return nil
    end
    local reason = "not found"
    for i = 1, #kinds do
        local kind = kinds[i]
        if kind then
            local ok, has, setting = pcall(function() return ConfigService.TryGetConfig(kind, pkg, name) end)
            if ok and has == true and setting ~= nil then
                return setting
            end
            if not ok then reason = tostring(has) end
        end
    end
    M.log("setting " .. name .. " is not available (" .. reason .. "); its default is used.")
    return nil
end

local corner_setting = find_setting(M.CORNER_SETTING, {
    SettingList ~= nil and SettingList.String or false,
    SettingBase ~= nil and SettingBase.String or false,
})
local seconds_setting = find_setting(M.SECONDS_SETTING, {
    SettingRangeBase ~= nil and SettingRangeBase.Int32 or false,
    SettingBase ~= nil and SettingBase.Int32 or false,
    SettingRangeBase ~= nil and SettingRangeBase.Single or false,
    SettingBase ~= nil and SettingBase.Single or false,
    SettingBase ~= nil and SettingBase.Double or false,
})
local always_show_setting = find_setting(M.ALWAYS_SHOW_SETTING, {
    SettingBase ~= nil and SettingBase.Boolean or false,
})

local function read_setting(setting, name, default, is_valid)
    if setting == nil then
        return default
    end
    local ok, value = pcall(function() return setting.Value end)
    if not ok then
        log_once("setting_" .. name, "could not read setting " .. name .. " (" .. tostring(value)
            .. "); using default.")
        return default
    end
    if not is_valid(value) then
        return default
    end
    return value
end

local function is_valid_corner(value)
    return type(value) == "string" and M.CORNERS[value] == true
end

local function is_valid_seconds(value)
    return type(value) == "number" and value == value and value >= M.MIN_SECONDS and value <= M.MAX_SECONDS
end

local function is_valid_boolean(value)
    return type(value) == "boolean"
end

local function get_corner()
    return read_setting(corner_setting, M.CORNER_SETTING, M.DEFAULT_CORNER, is_valid_corner)
end

local function get_seconds()
    return read_setting(seconds_setting, M.SECONDS_SETTING, M.DEFAULT_SECONDS, is_valid_seconds)
end

local function is_always_show()
    return read_setting(always_show_setting, M.ALWAYS_SHOW_SETTING, M.DEFAULT_ALWAYS_SHOW, is_valid_boolean)
end

-- Each reflection / registration call gets its own pcall (rules B5, Spec b).
do
    local ok, result = pcall(function() return LuaUserData.RegisterType("Barotrauma.SoundPlayer") end)
    if not ok then
        turn_off("could not register SoundPlayer (" .. tostring(result) .. ").")
    else
        local desc = result
        ok, result = pcall(function() LuaUserData.MakeFieldAccessible(desc, "currentMusic") end)
        if not ok then
            turn_off("could not open the private field SoundPlayer.currentMusic (" .. tostring(result) .. ").")
        else
            ok, result = pcall(function() return SoundPlayer.currentMusic end)
            if not ok then
                turn_off("could not read SoundPlayer.currentMusic (" .. tostring(result) .. ").")
            end
        end
    end
end

if not disabled then
    pcall(function() LuaUserData.RegisterType("Barotrauma.HUDLayoutSettings") end)
    local ok_hud, err_hud = pcall(function()
        hud_layout = LuaUserData.CreateStatic("Barotrauma.HUDLayoutSettings")
        if hud_layout == nil then
            error("HUDLayoutSettings is nil")
        end
    end)
    if not ok_hud then
        turn_off("could not access HUDLayoutSettings (" .. tostring(err_hud) .. ").")
    end
end

if not disabled then
    pcall(function() LuaUserData.RegisterType("Barotrauma.ContentPath") end)
    -- LuaCs registers no top-level game enum, so CreateStatic would give nil here.
    local ok_upper, err_upper = pcall(function()
        force_upper_no = LuaUserData.CreateEnumTable("Barotrauma.ForceUpperCase").No
        if force_upper_no == nil then error("No is missing") end
    end)
    if not ok_upper then
        log_once("upper", "could not read ForceUpperCase (" .. tostring(err_upper) .. "); titles show in capitals.")
    end
    local ok_col, err_col = pcall(function()
        color_green = Color(154, 213, 163, 255)
        color_cream = Color(228, 217, 167, 255)
        color_grey = Color(153, 153, 153, 255)
    end)
    if not ok_col then
        turn_off("could not create colors (" .. tostring(err_col) .. ").")
    end
end

-- Card building and updates -----------------------------------------------------------------------------------------

local function load_scope_sprite()
    if scope_sprite ~= nil or scope_missing then
        return scope_sprite
    end
    if Sprite == nil or M.Path == nil or M.Path == "" then
        scope_missing = true
        log_once("scope", "could not load Images/scope.png (path or Sprite unavailable); showing without icon.")
        return nil
    end
    local sprite_path = M.Path .. "/Images/scope.png"
    local created = nil
    local ok, err = pcall(function()
        -- For a missing file the Sprite constructor makes the game open its console, which pauses single player.
        if File.Exists(sprite_path) ~= true then
            error("no such file: " .. sprite_path)
        end
        created = Sprite(sprite_path, Vector2(0.5, 0.5))
        if created == nil or created.Loaded ~= true then
            error("missing texture for " .. sprite_path)
        end
    end)
    if not ok then
        if created ~= nil then
            pcall(function() created.Remove() end)
        end
        scope_missing = true
        log_once("scope", "could not load Images/scope.png (" .. tostring(err) .. "); showing card without icon.")
        return nil
    end
    scope_sprite = created
    return scope_sprite
end

local function set_all_colors(comp, col)
    comp.Color = col
    comp.HoverColor = col
    comp.SelectedColor = col
    comp.PressedColor = col
    comp.DisabledColor = col
end

local function apply_bar_heights(step)
    if bars == nil then return end
    local span = bar_max_h - bar_min_h
    for i = 1, 4 do
        local wave = 0.5 + 0.5 * math.sin(step * BAR_FREQS[i] + BAR_PHASES[i])
        local h = clamp(round(bar_min_h + span * wave), bar_min_h, bar_max_h)
        if h ~= bar_heights[i] then
            local rt = bars[i].RectTransform
            rt.NonScaledSize = Point(bar_w, h)
            rt.AbsoluteOffset = Point(bar_x[i], bar_bottom - h)
            bar_heights[i] = h
        end
    end
end

local function apply_card_texts()
    if title_tb ~= nil then
        title_tb.Text = M.fit_text(current_title, title_font, col_width)
    end
    if source_tb ~= nil then
        source_tb.Text = M.fit_text(current_source, source_font, col_width)
    end
    texts_pending = false
    if not logged_first_song then
        logged_first_song = true
        M.log(current_title .. " (" .. current_source .. ")")
    end
end

local function apply_slide_offset()
    if card_frame == nil then return end
    local dx = round(offscreen_dx * (1 - progress))
    if dx ~= last_slide_dx then
        card_frame.RectTransform.ScreenSpaceOffset = Point(dx, 0)
        last_slide_dx = dx
    end
end

local function place_card(corner, card_w, card_h, canvas_w, canvas_h)
    rest_x, rest_y, offscreen_dx = M.compute_placement(corner, card_w, card_h, canvas_w, canvas_h, hud_layout)
    card_frame.RectTransform.AbsoluteOffset = Point(rest_x, rest_y)
    last_slide_dx = nil
    apply_slide_offset()
    placed_corner = corner
end

local function read_top_bar_height(scale)
    local fallback = round(M.REF_TOP_LIP * scale)
    local ok, h = pcall(function() return GUI.Style.ItemFrameTopBarHeight end)
    if ok and type(h) == "number" and h > 0 then
        return math.max(fallback, h)
    end
    return fallback
end

local function build_card(scale, canvas_w, canvas_h, corner)
    destroy_card()

    local card_w = math.max(1, round(M.REF_WIDTH * scale))
    local card_h = math.max(1, round(M.REF_HEIGHT * scale))
    local top_y = read_top_bar_height(scale)
    local bottom_lip = round(M.REF_BOTTOM_LIP * scale)
    local inner_bottom = math.max(top_y + 3, card_h - bottom_lip)
    local inner_h = inner_bottom - top_y

    local row1_y = top_y
    local row1_h = math.max(1, round(inner_h * 0.26))
    local row2_y = row1_y + row1_h
    local row2_h = math.max(1, round(inner_h * 0.42))
    local row3_y = row2_y + row2_h
    local row3_h = math.max(1, inner_bottom - row3_y)

    local text_x = round(M.REF_TEXT_X * scale)
    local right_pad = round(M.REF_RIGHT_PAD * scale)
    local header_offset_x = round(M.REF_HEADER_OFFSET_X * scale)
    local text_col_w = math.max(1, card_w - text_x - right_pad)
    local header_w = math.max(1, card_w - (text_x + header_offset_x) - right_pad)

    local new_bar_w = math.max(1, round(M.REF_BAR_WIDTH * scale))
    local new_bar_step = math.max(new_bar_w + 1, round(M.REF_BAR_STEP * scale))
    local new_bar_bottom = row1_y + row1_h - math.max(1, round(2 * scale))
    local new_bar_max_h = math.max(4, row1_h - math.max(2, round(3 * scale)))
    local new_bar_min_h = math.max(2, round(new_bar_max_h * 0.28))

    local frame = nil
    local pending_rt = nil
    local new_scope_img = nil
    local new_bars = {}
    local new_header_tb = nil
    local new_title_tb = nil
    local new_source_tb = nil
    local new_title_font = nil
    local new_source_font = nil

    local ok, err = pcall(function()
        -- LuaCs's GUI.Canvas is the GUICanvas class (LibClient.lua), so the live canvas is its Instance.
        local frame_rt = GUI.RectTransform(Point(card_w, card_h), GUI.Canvas.Instance, GUI.Anchor.TopLeft)
        pending_rt = frame_rt
        frame_rt.IsFixedSize = true
        frame = GUI.Frame(frame_rt, "ItemUI")
        pending_rt = nil
        frame.CanBeFocused = false
        frame.UserData = M.CARD_TAG
        frame.Visible = false

        local spr = load_scope_sprite()
        if spr ~= nil then
            local scope_size = math.max(1, round(M.REF_SCOPE_SIZE * scale))
            local scope_rt = GUI.RectTransform(Point(scope_size, scope_size), frame.RectTransform, GUI.Anchor.TopLeft)
            pending_rt = scope_rt
            scope_rt.IsFixedSize = true
            scope_rt.AbsoluteOffset = Point(round(M.REF_SCOPE_X * scale), round(M.REF_SCOPE_Y * scale))
            new_scope_img = GUI.Image(scope_rt, spr, true)
            pending_rt = nil
            new_scope_img.CanBeFocused = false
            new_scope_img.LoadAsynchronously = false
        end

        for i = 1, 4 do
            local bx = text_x + (i - 1) * new_bar_step
            local b_rt = GUI.RectTransform(Point(new_bar_w, new_bar_min_h), frame.RectTransform, GUI.Anchor.TopLeft)
            pending_rt = b_rt
            b_rt.IsFixedSize = true
            b_rt.AbsoluteOffset = Point(bx, new_bar_bottom - new_bar_min_h)
            local bar = GUI.Frame(b_rt, nil, color_green)
            pending_rt = nil
            bar.CanBeFocused = false
            set_all_colors(bar, color_green)
            new_bars[i] = bar
            bar_x[i] = bx
            bar_heights[i] = 0
        end

        local zero_pad = Vector4(0, 0, 0, 0)
        local small_font = GUI.Style.SmallFont or GUI.Style.Font
        new_title_font = GUI.Style.SubHeadingFont or GUI.Style.Font
        new_source_font = small_font

        local header_rt = GUI.RectTransform(Point(header_w, row1_h), frame.RectTransform, GUI.Anchor.TopLeft)
        pending_rt = header_rt
        header_rt.IsFixedSize = true
        header_rt.AbsoluteOffset = Point(text_x + header_offset_x, row1_y)
        new_header_tb = GUI.TextBlock(header_rt, "NOW PLAYING", color_green, small_font,
            GUI.Alignment.CenterLeft, false, nil)
        pending_rt = nil
        new_header_tb.CanBeFocused = false
        new_header_tb.Padding = zero_pad
        new_header_tb.OverflowClip = true
        new_header_tb.OverrideTextColor(color_green)

        local title_rt = GUI.RectTransform(Point(text_col_w, row2_h), frame.RectTransform, GUI.Anchor.TopLeft)
        pending_rt = title_rt
        title_rt.IsFixedSize = true
        title_rt.AbsoluteOffset = Point(text_x, row2_y)
        new_title_tb = GUI.TextBlock(title_rt, "", color_cream, new_title_font,
            GUI.Alignment.CenterLeft, false, nil)
        pending_rt = nil
        new_title_tb.CanBeFocused = false
        new_title_tb.Padding = zero_pad
        new_title_tb.OverflowClip = true
        -- SubHeading sets forceuppercase="true" in vanilla style.xml; keep track titles in mixed case.
        if force_upper_no ~= nil then
            new_title_tb.ForceUpperCase = force_upper_no
        end
        new_title_tb.OverrideTextColor(color_cream)

        local source_rt = GUI.RectTransform(Point(text_col_w, row3_h), frame.RectTransform, GUI.Anchor.TopLeft)
        pending_rt = source_rt
        source_rt.IsFixedSize = true
        source_rt.AbsoluteOffset = Point(text_x, row3_y)
        new_source_tb = GUI.TextBlock(source_rt, "", color_grey, new_source_font,
            GUI.Alignment.CenterLeft, false, nil)
        pending_rt = nil
        new_source_tb.CanBeFocused = false
        new_source_tb.Padding = zero_pad
        new_source_tb.OverflowClip = true
        new_source_tb.OverrideTextColor(color_grey)
    end)

    if not ok then
        -- Remove any partially constructed component or orphaned RectTransform (Spec i).
        if pending_rt ~= nil then
            pcall(function() pending_rt.Parent = nil end)
        end
        if frame ~= nil then
            pcall(function() frame.Visible = false end)
            pcall(function() frame.RemoveFromGUIUpdateList(true) end)
            pcall(function() frame.RectTransform.ClearChildren() end)
            pcall(function() frame.RectTransform.Parent = nil end)
        end
        error(err, 0)
    end

    card_frame = frame
    scope_img = new_scope_img
    bars = new_bars
    bar_w = new_bar_w
    bar_min_h = new_bar_min_h
    bar_max_h = new_bar_max_h
    bar_bottom = new_bar_bottom
    header_tb = new_header_tb
    title_tb = new_title_tb
    source_tb = new_source_tb
    title_font = new_title_font
    source_font = new_source_font
    col_width = text_col_w
    built_scale = scale
    built_canvas_w = canvas_w
    built_canvas_h = canvas_h

    texts_pending = true

    local ready, ready_err = pcall(function()
        built_title_size = title_font.Size
        built_source_size = source_font.Size
        apply_bar_heights(bar_step)
        place_card(corner, card_w, card_h, canvas_w, canvas_h)
    end)
    if not ready then
        destroy_card() -- never leave a half-placed card for the next tick to reuse
        error(ready_err, 0)
    end
end

local function ensure_card(corner)
    local scale = GUI.Scale
    local canvas_rect = GUI.Canvas.Instance.Rect
    local canvas_w = canvas_rect.Width
    local canvas_h = canvas_rect.Height
    -- The font sizes also follow the game's Text Scale setting, and the texts are cut to their width. Each size is
    -- rounded by itself, so one can change without the other.
    if card_frame == nil or scale ~= built_scale or canvas_w ~= built_canvas_w or canvas_h ~= built_canvas_h
        or title_font.Size ~= built_title_size or source_font.Size ~= built_source_size then
        build_card(scale, canvas_w, canvas_h, corner)
        return true
    elseif corner ~= placed_corner then
        local card_w = math.max(1, round(M.REF_WIDTH * scale))
        local card_h = math.max(1, round(M.REF_HEIGHT * scale))
        place_card(corner, card_w, card_h, canvas_w, canvas_h)
    end
    return false
end

-- Song polling and animation state machine --------------------------------------------------------------------------

local function reverse_to_slide_in()
    local rem = clamp(1 - progress, 0, 1)
    in_u = clamp(1 - (rem ^ (1 / 3)), 0, 1)
    phase = "in"
    hold_elapsed = 0
end

local function show_song(path, title, source)
    last_shown_path = path
    current_title = title
    current_source = source

    texts_pending = true

    if phase == "hidden" then
        phase = "in"
        progress = 0
        in_u = 0
        hold_elapsed = 0
        bar_calls = 0
    elseif phase == "in" then
        hold_elapsed = 0
    elseif phase == "hold" then
        hold_elapsed = 0
    elseif phase == "out" then
        reverse_to_slide_in()
    end
end

local function on_round_start()
    settling = true
    settle_path = nil
    settle_same = 0
    settle_total = 0
end

-- True while the round's first songs are still changing. path is nil when no song plays.
local function is_settling(path)
    if not settling then return false end
    settle_total = settle_total + 1
    if path ~= nil then
        if path ~= settle_path then
            settle_path = path
            settle_same = 0
        end
        settle_same = settle_same + 1
    end
    if settle_same >= M.SETTLE_POLLS or settle_total >= M.SETTLE_MAX_POLLS then
        settling = false
    end
    return settling
end

local function poll_music()
    local music = SoundPlayer.currentMusic
    if music == nil then
        return
    end
    -- LuaCs copies the array into a table, so slot 0 is [1]. If another mod registers the array type, it arrives as
    -- userdata that counts from 0 instead.
    local clip
    if type(music) == "userdata" then
        clip = music[0]
    else
        clip = music[1]
    end
    if clip == nil then
        is_settling(nil)
        return
    end
    local sound_path = clip.SoundPath
    if sound_path == nil then
        return
    end
    local path = sound_path.Value
    if type(path) ~= "string" or path == "" then
        return
    end
    if is_settling(path) or path == last_shown_path then
        return
    end
    local title = M.format_title(path)
    local source = M.format_source(clip)
    show_song(path, title, source)
end

local function advance_animation(hold_seconds, always_show)
    -- While a new round's songs are still changing, a card with the last song's name would be wrong: let it leave.
    if settling and settle_path ~= nil and settle_path ~= last_shown_path then
        always_show = false
        if phase == "in" or phase == "hold" then
            phase = "out"
            out_u = math.sqrt(1 - progress)
        end
    end

    if phase == "hidden" then
        if always_show and last_shown_path ~= nil then
            phase = "in"
            progress = 0
            in_u = 0
            hold_elapsed = 0
            bar_calls = 0
        end
        return
    end

    if phase == "in" then
        in_u = math.min(1, in_u + M.DT / M.SLIDE_IN_SECONDS)
        local inv = 1 - in_u
        progress = 1 - inv * inv * inv
        if in_u >= 1 then
            progress = 1
            phase = "hold"
            hold_elapsed = 0
        end
    elseif phase == "hold" then
        progress = 1
        if always_show then
            hold_elapsed = 0
        else
            hold_elapsed = hold_elapsed + M.DT
            if hold_elapsed >= hold_seconds then
                phase = "out"
                out_u = 0
            end
        end
    elseif phase == "out" then
        if always_show then
            reverse_to_slide_in()
        else
            out_u = math.min(1, out_u + M.DT / M.SLIDE_OUT_SECONDS)
            progress = 1 - out_u * out_u
            if out_u >= 1 then
                progress = 0
                phase = "hidden"
            end
        end
    end
end

local function tick()
    if disabled then return end
    -- When HUD is disabled, do not add the card and do not advance its timing (Spec e).
    if GUI.DisableHUD == true then
        return
    end

    poll_calls = poll_calls + 1
    if poll_calls >= M.POLL_INTERVAL then
        poll_music()
        poll_calls = 0 -- only after a good read: a failing one is retried every call, so MAX_ERRORS can turn it off
    end

    local corner = get_corner()
    local hold_seconds = get_seconds()
    local always_show = is_always_show()

    advance_animation(hold_seconds, always_show)

    if phase == "hidden" then
        if card_frame ~= nil then
            card_frame.Visible = false
        end
        return
    end

    local built_now = ensure_card(corner)
    if texts_pending then
        apply_card_texts()
    end
    apply_slide_offset()

    if built_now then
        bar_calls = 0
    else
        bar_calls = bar_calls + 1
        if bar_calls >= M.BAR_INTERVAL then
            bar_calls = 0
            bar_step = bar_step + 1
            apply_bar_heights(bar_step)
        end
    end

    card_frame.Visible = true
    card_frame.AddToGUIUpdateList(false, 0)
end

-- Patch and lifecycle hooks -----------------------------------------------------------------------------------------

local function on_gui_update(_, _)
    if disabled then return end
    local ok, err = pcall(tick)
    if ok then
        consecutive_errors = 0
        return
    end
    consecutive_errors = consecutive_errors + 1
    log_once("tick", "update error: " .. tostring(err))
    if consecutive_errors >= M.MAX_ERRORS then
        turn_off("update failed " .. tostring(consecutive_errors) .. " calls in a row (" .. tostring(err) .. ").")
    end
    return
end

local function on_stop()
    disabled = true
    M.enabled = false
    phase = "hidden"
    progress = 0
    destroy_card()
    release_sprite()
end

do
    local ok, err = pcall(function()
        Hook.Add("stop", M.STOP_HOOK_ID, on_stop)
    end)
    if not ok and not disabled then
        turn_off("could not add stop hook (" .. tostring(err) .. ").")
    end
end

if not disabled then
    local ok, err = pcall(function()
        Hook.Patch(
            M.PATCH_ID,
            "Barotrauma.GUI",
            "Update",
            { "System.Single", },
            on_gui_update,
            Hook.HookMethodType.Before
        )
    end)
    if not ok then
        turn_off("could not patch Barotrauma.GUI.Update (" .. tostring(err) .. ").")
    end
end

if not disabled then
    local ok, err = pcall(function() Hook.Add("roundStart", M.ROUND_HOOK_ID, on_round_start) end)
    if not ok then
        log_once("round", "could not add roundStart hook (" .. tostring(err) .. "); no wait at round start.")
    end
end

if not disabled then
    M.enabled = true
end

-- Read-only state snapshot for offline tests.
function M._debug_state()
    return {
        disabled = disabled,
        phase = phase,
        progress = progress,
        last_shown_path = last_shown_path,
        current_title = current_title,
        current_source = current_source,
        card_frame = card_frame,
        scope_img = scope_img,
        bars = bars,
        header_tb = header_tb,
        title_tb = title_tb,
        source_tb = source_tb,
        rest_x = rest_x,
        rest_y = rest_y,
        offscreen_dx = offscreen_dx,
        built_scale = built_scale,
        placed_corner = placed_corner,
        scope_sprite = scope_sprite,
        scope_missing = scope_missing,
        consecutive_errors = consecutive_errors,
    }
end

return M
