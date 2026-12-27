# Testing Now Playing

## Automated offline checks

Run from the repository root:

```powershell
lua tests/run_tests.lua
pwsh -NoProfile -File <kit>/scripts/run_moonsharp.ps1 -Script tests/run_tests.lua -Dll "<path-to-MoonSharp.Interpreter.dll>"
luacheck NowPlaying tests
lua tests/run_tests.lua --engine-members engine-members.txt
pwsh -NoProfile -File <kit>/scripts/check_engine.ps1 -Members engine-members.txt -GameDir "<game>"
```

`<kit>` is the `baro-lua` skill folder of [Baro-Modding-Kit](https://github.com/Co0pDawg/Baro-Modding-Kit), `<game>` the Barotrauma folder. To also check every song name in real `sounds.xml` files, set `NOW_PLAYING_SOUNDS` to their paths, separated by `;`. Without it that test is skipped.

Offline tests use stubs for Barotrauma's GUI, layout rectangles, fonts, sprite loader, and LuaCs settings. They cannot verify actual rendering, nine-slice borders, font metrics, real `HUDLayoutSettings` alignment, or live LuaCs Mod Settings UI.

## In-game checklist

### Setup

1. Copy or link `NowPlaying` into `<Barotrauma install>\LocalMods\NowPlaying`.
2. In **Settings → Mods**, enable **Lua For Barotrauma** and **Now Playing** (and optionally a music mod such as *Music of The Abyss* for check 10).
3. Restart or apply mods so LuaCs loads the client script. Open the console with **F3** when inspecting logs or running `cl_reloadlua` / `togglehud`.

### Checks

- [ ] **1. First song in a round**
  - **Steps:** Launch the game with music on, load a campaign or start a single player round, and wait for the music to start. Then open the console (**F3**).
  - **Expected:** No card in the main menu (LuaCs does not run mods there). In the round, the card slides in from the right edge, below the top button bar: dark device panel, round sonar tile with a music note, four moving green bars beside `NOW PLAYING`, the song in cream and `Barotrauma soundtrack` (or the music mod's name) in grey. The panel's top edge covers no text. The console shows one `[Now Playing] <song> (<source>)` line and no `[LUA ERROR]` or overload warning.
- [ ] **1a. Wait at round start**
  - **Steps:** Load a campaign docked at an outpost and listen to the music.
  - **Expected:** No card while the game changes songs, also with **Always show** on. It appears about 11 seconds after the last change, or after 45 seconds at most. Later song changes show at once.
- [ ] **2. Click-through (`CanBeFocused = false`)**
  - **Steps:** Move the cursor over the visible card and click buttons or world objects underneath it (easier to test with **Always show** enabled).
  - **Expected:** Clicks pass straight through the card; the card never takes focus or blocks interaction.
- [ ] **3. Slide timing, hold, crossfade, and same song**
  - **Steps:** Watch the card slide in (~0.26 s ease-out), hold for 5 seconds, and slide back out (~0.32 s). Let the same track keep playing or crossfade briefly.
  - **Expected:** The card slides cleanly off the right edge after ~5 seconds and does not re-appear for the same track. Only the first song shown printed a console line.
- [ ] **4. Song change while visible and during slide-out**
  - **Steps:** Enter a round (or change screens/situations so music switches) while the card is holding, and again while it is sliding out.
  - **Expected:** While holding, the title/source swap in place and the hold restarts. During slide-out, the text swaps and the card reverses smoothly back in from its current position.
- [ ] **5. All four corners live in Mod Settings**
  - **Steps:** In **Settings → Mods → Now Playing**, enable **Always show** and switch **Card corner** through `TopRight`, `TopLeft`, `BottomLeft`, and `BottomRight` while in a round. Then turn **Always show** off and trigger a song change in a left and a right corner.
  - **Expected:** The card moves immediately in each corner: below top buttons (`TopRight`), below top buttons and right of the crew list (`TopLeft`), above the chat box (`BottomLeft`), and above the health/affliction bar (`BottomRight`). With **Always show** off, the card slides in from its own side of the screen.
- [ ] **6. Live `Seconds` slider and `AlwaysShow` toggle**
  - **Steps:** With **Always show** off, set **Display seconds** to `2` and trigger a song change, then `10` and trigger another. After the card has left, turn **Always show** on and wait 15 seconds, then turn it off.
  - **Expected:** The slider moves from `2` to `30` in steps of 1. The card stays about 2 seconds, then about 10. Turning **Always show** on brings the card back with the last song and it stays; turning it off lets it leave after the display time.
- [ ] **7. Paused game and screen changes**
  - **Steps:** Pause (**Esc**) while the card is on screen, then unpause. Go to the next level, then quit to the main menu, then load the campaign again.
  - **Expected:** The card keeps moving and times out while paused. It is hidden on loading screens and carries on afterwards. Quitting to the main menu removes it. After loading again, one card shows for the current song.
- [ ] **8. HUD disabled (`GUI.DisableHUD`)**
  - **Steps:** While the card is visible, toggle the HUD off (e.g. `togglehud` in console) for more than 5 seconds, then toggle it back on.
  - **Expected:** The card disappears while HUD is disabled and resumes from where it left off (remaining hold time intact) when HUD returns.
- [ ] **9. HUD scale, text scale and resolution**
  - **Steps:** With **Always show** on, change **HUD Scale**, **Text Scale** and the resolution in **Settings → Graphics**. Also try the lowest HUD Scale with the highest Text Scale.
  - **Expected:** One card, rebuilt at the new size and place, with nothing left over. Long titles and mod names still end in `...` inside the panel. At normal scales the three text rows do not overlap; at the lowest HUD Scale with the highest Text Scale, letters such as g and y may touch the line below: note how it looks.
- [ ] **10. Modded music, `Layer` prefix, and long title truncation**
  - **Steps:** Play a track with a `Layer <n> - ` file name (e.g. `Layer 3 - Leaving Start Location.ogg`, when leaving a location), a very long track name (e.g. `Subaquatic Symphony for Hammer And Metal.ogg`, in the lobby or submarine editor), and a track from a music mod.
  - **Expected:** `Layer 3 - ` is stripped from the title; overly wide titles or mod names end with `...` inside the right frame margin without overflowing; modded tracks show the mod's package name instead of `Barotrauma soundtrack`.
- [ ] **11. `cl_reloadlua` rerun**
  - **Steps:** While the card is visible, run `cl_reloadlua` in the console.
  - **Expected:** The old card disappears with no orphan left on screen, the reloaded script shows one card for the current track, and the console has no `[LUA ERROR]` lines.
- [ ] **12. Multiplayer client and votes**
  - **Steps:** Host or join a multiplayer server with **Lua For Barotrauma** and **Now Playing** enabled.
  - **Expected:** The card works in the lobby and in the round with no server errors or desyncs. Call a vote with the card at top right: note whether it hides part of the vote panel (another corner avoids it).
