-- luacheck config for Now Playing (Lua 5.2 / MoonSharp / LuaCs).
-- Run from the repo root:
--   luacheck NowPlaying tests
std = "lua52"
max_line_length = 120

-- Engine globals LuaCs provides on the client; the mod reads them but must not assign them.
local luacs_globals = {
    "CLIENT",
    "SERVER",
    "Hook",
    "LuaUserData",
    "ConfigService",
    "SettingBase",
    "SettingList",
    "SettingRangeBase",
    "ContentPackageManager",
    "SoundPlayer",
    "GUI",
    "File",
    "Sprite",
    "Color",
    "Point",
    "Vector2",
    "Vector4",
}

-- The offline test runner assigns stubs for the same globals and swaps print to capture log lines.
local test_globals = { "print" }
for _, name in ipairs(luacs_globals) do
    test_globals[#test_globals + 1] = name
end

files["NowPlaying/Lua"] = {
    read_globals = luacs_globals,
}

files["tests/run_tests.lua"] = {
    globals = test_globals,
}
