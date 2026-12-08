-- Pokeball Colors
--
-- Under COLORS = ADVANCED (PaletteFX.mode "redpp"), every ball toss,
-- ball shake, and the resting caught ball render in that ball's own
-- colors instead of the SGB zone palette under the sprite.
--
-- How (all verified against engine source, gen1recomp-dev):
--   * BattleState:animSpriteColors(s, px, py) is the single funnel that
--     resolves colors for every anim-layer OAM sprite (BattleState.lua
--     ~5228; drawAnimLayer builds its colorFn from it, for both the
--     playing animation and the resting lockedBall).  We wrap it.
--   * Ball toss tiles run under rOBP0: s.obp == "f0", or "f0x" while
--     DoBallTossSpecialEffects has the palette complemented (the
--     Master/Ultra flicker).  Vanilla's f0 shade map ({0,3,3}) collapses
--     DMG colors 2 and 3 onto one shade, so on hardware the ball is
--     two-tone; the wrap REPLACES the whole return, so it is not bound by
--     that map and can hand back three distinct colors (see the third
--     color note below).  On "f0x" blocks we swap the light/dark pair,
--     which keeps the flicker in the ball's own colors.
--
-- The third color (0.1.15).  Verified by reading the generated tilesheet
-- pixels, not assumed: the ball tiles use ALL THREE opaque DMG indices --
-- 1 = bottom crescent + center dot, 2 = upper body mass, 3 = perimeter
-- outline ring.  So a third region has always been there; what is actually wanted coloured (a band along the crescent seam, as
-- on a real Poke Ball) is NOT that region -- those pixels are index 2,
-- indistinguishable from the body.
--
-- So an optional `line` color comes with re-indexed art: a copy of the
-- generated sheet in which, for the six ball tiles only, the seam pixels
-- become index 3 and the outline ring becomes index 2.  Rendered with
-- { accent, body, line } that is exactly the band; rendered with
-- { accent, body, body } it is pixel-identical to vanilla, which is why
-- balls with no `line` never touch it.  The copy is REBUILT AT RUNTIME
-- from the player's own extracted sheet -- no ROM-derived art is shipped
-- in this repo (see BAND_TILES).
--
-- The substitution is deliberately made at AnimPlayer:sheetImage rather
-- than by patching the battle_anims registry.  A `tilesheet:0` patch
-- would be global -- every mode, and every other animation drawing from
-- tileset 0 (BLOCKBALL_ANIM, SOFTBOILED and the spiral-balls emitters all
-- reuse these exact tiles) -- and would collide with any other mod
-- patching that record.  The wrap instead swaps the image for the frames
-- of a ball toss/shake by a ball that has a `line`, under ADVANCED, with
-- the option on: nothing else in the game ever sees the re-indexed sheet.
--   * Which ball is in flight: toss rows carry opts.ball into
--     AnimPlayer:start (BattleState.lua ~1188), and
--     BattleState:ballChain(tossAnim, caught, shakes, ball) sees the
--     ball for the whole toss/poof/shake chain (~4502) -- SHAKE_ANIM
--     rows carry shakes but not the ball, so we remember it from the
--     chain.  Both trackers below feed the wrap.
--   * Colors live here, keyed by item id, rather than on the ball's own
--     record.  mod.exports.colors is the table itself and registerColors
--     is the supported way in.
--     CORRECTION (0.1.21): this note used to say the balls registry
--     "is strictly validated and has NO color field".  That is wrong.
--     Verified on engine 0.1.78 by registering one: Schemas.check's
--     spec.fields path preserves unknown keys and errors only on a
--     near-miss typo of a known field.  A ball CAN carry its own colour
--     and this mod could read it -- an ergonomics change, not a
--     capability one, and deliberately not made (see the Gold note at
--     the bottom for why no new Gen 1-only depth is being added).
--
-- Untouched on purpose: POOF clouds (ambient zone colors, like vanilla),
-- every non-ball animation, all color modes other than ADVANCED
-- (animSpriteColors returns nil in the mono modes and we pass that
-- through), and the GEN1/MODERN catch math (pure cosmetics).

return function(mod)
  local VERSION = "0.1.86"
  mod.exports.version = VERSION

  mod.options:define({
    { key = "enabled", type = "toggle",
      -- Not "(ADVANCED mode)" any more: that is a Gen 1 colour mode, and
      -- this switch gates the Gen 2 work too.
      label = "Colored balls", default = true },
    { key = "center_balls", type = "toggle",
      label = "Colored balls at POKeMON CENTER", default = true },
    { key = "ball_art_takeover", type = "toggle",
      label = "My ball colors over other mods", default = false },
    { key = "gen2_recolor", type = "toggle",
      -- "GEN 2", not "GOLD family": this covers Gold, Silver AND Crystal,
      -- and naming one of the three in a setting that governs all of them
      -- reads as though the other two are excluded.
      label = "Recolor balls in GEN 2 games", default = true },
    -- WHERE the editor is reached from.  A player reported the PC crashing
    -- with a mod that replaces it, and suggested moving the editor into the
    -- mod's own settings -- which the engine cannot do: ManagerState renders
    -- only `toggle` and `choice` rows (ManagerState.lua:1057/1067) and has no
    -- row type that can push a screen.  The START menu can, through the same
    -- {label, onSelect} shape the PC uses, and it is the safer of the two: it
    -- caps and scrolls at maxVisible (StartMenu.lua:192) whereas the Gen 1 PC
    -- sizes its box as `#items * 2 + 2` with no bound at all.
    --
    -- Default stays PC so nobody's muscle memory
    -- moves.  Entries are read POSITIONALLY: [1] displays, [2] is stored.
    { key = "editor_entry", type = "choice",
      label = "BALL COLORS menu is in",
      choices = { { "PC", "pc" }, { "START MENU", "start" },
                  { "BOTH", "both" } },
      default = "pc" },
    { key = "dev_all_balls_in_marts", type = "toggle",
      label = "DEV: every ball sold in marts", default = false },
  })

  local PaletteFX = require("src.render.PaletteFX")
  local BattleState = require("src.battle.BattleState")
  local AnimPlayer = require("src.battle.AnimPlayer")
  local Runtime = require("src.mods.Runtime")
  -- FireRed, LeafGreen, Ruby, Sapphire and Emerald (0.1.74).  Read once, at
  -- load: the loader takes its own generation from the same call
  -- (src/mods/Loader.lua:416), and every src.*.game3.* require below is
  -- refused on a Gen 1/2 boot (Loader.lua:139), so nothing Gen 3 may be
  -- touched unless this is true.
  local GEN3 = require("src.core.GameVersion").generation() == 3
  -- Resolves a sheet path for the editor preview.  A plain require, not a
  -- guarded one: Assets is shared by both generations, and reading it as a
  -- bare value is what gen2check cannot follow -- it degrades the site to an
  -- "unresolved:" note, which would hide the next REAL finding here.
  local Assets = require("src.render.Assets")

  -- Forward declarations.  Lua compiles a name used before its `local` as a
  -- GLOBAL, which is nil at runtime and fails silently -- the trap this
  -- project has been bitten by before.  These are assigned further down but
  -- read by the resolver machinery above their assignment, so they are
  -- declared here on purpose.
  local activeBattle      -- the BattleState whose ball chain is running
  local gameRef           -- the live game, from game.ready
  local goldPinFor        -- Gold only: fn(ball, mon, battle) -> name, row
  local goldBallPaletteBase -- Gold: BattleState.ballPalette as it was BEFORE
                          -- this mod wrapped it, recorded by
                          -- installGoldCenter.  Kept here rather than read
                          -- back off the engine table so goldSeed never has
                          -- to index an engine module as a value (gen2check
                          -- degrades that to an `unresolved:` note, which
                          -- would hide the next real finding at the site).
  local previewBallArt    -- fn(game, entry) -> Image of the REAL ball, or nil
                          -- (defined below BAND_TILES, whose seam coordinates
                          -- it reuses; the editor screen is registered above
                          -- that point, so it has to be an upvalue like
                          -- goldPinFor rather than a local at the use site)
  local throwCache        -- resolver result and saved-override cache per throw

  -- { body = the ball's main color, accent = its smaller highlight },
  -- 0-255 RGB.  CONFIRMED from a 0.1.0 capture: under the f0 shade map
  -- the ball sprite's BODY is DMG colors 2/3 (the "dark" slot -- about
  -- 2x the pixel area) and the accent is color 1, i.e. the opposite of
  -- what 0.1.0 assumed.  So `body` goes to slots 2/3 and `accent` to
  -- slot 1.  Native colors follow the series art; the nine
  -- custom_pokeballs colors were sampled from that mod's own
  -- assets/balls/*.png.
  -- `line` (optional, 0.1.15) is the third color: the band along the seam
  -- between the two halves.  Absent = the ball renders exactly as it did
  -- before 0.1.15, vanilla art and all.  Given to the four native balls
  -- whose series art has a visible black band AND whose own two colors
  -- leave room for it to read.
  --
  -- ULTRA_BALL takes the OTHER flavour, `outline` (0.1.36).  It used to be
  -- gold over a near-black crescent, which meant its toss strobe read as
  -- gold-ball/black-ball rather than as one ball flickering.  Two yellows
  -- with a black rim keeps it unmistakably an Ultra Ball, turns the strobe
  -- into a shimmer between the two golds, and puts the black where the
  -- sprite already has a region for it.  The nine custom_pokeballs entries are
  -- likewise left alone -- those colors were sampled from that mod's own
  -- art and this mod has no basis to invent a band for someone else's
  -- ball.  Their author (and Too Many Balls, mod id kanto_balls, for
  -- GS/PREMIER) can opt in through registerColors at any time.
  local BLACK = { 0, 0, 0 }
  local COLORS = {
    -- native
    -- Every native ball defaults to `outline` (the black rim on the vanilla
    -- art) rather than `line` (the re-indexed seam band):
    -- the band should be something a player opts into per ball
    -- from the editor, not what RESTORE DEFAULT hands back.  It also makes
    -- Gen 1 agree with Gen 2, where slot 3 is the outline and no banded art
    -- exists at all.  The whole `line` path -- BAND_TILES, bandSheet, the
    -- sheetImage swap -- is untouched and still reached by any ball whose
    -- saved entry chooses BAND.
    POKE_BALL   = { body = { 224,  72,  56 }, accent = { 248, 216, 208 },
                    outline = BLACK },
    GREAT_BALL  = { body = {  56, 112, 216 }, accent = { 208, 224, 248 },
                    outline = BLACK },
    ULTRA_BALL  = { body = { 248, 208,  64 }, accent = { 176, 120,  16 },
                    outline = BLACK },
    MASTER_BALL = { body = { 152,  72, 200 }, accent = { 232, 200, 248 },
                    outline = BLACK },
    SAFARI_BALL = { body = { 112, 160,  72 }, accent = { 224, 232, 200 },
                    outline = BLACK },
    -- custom_pokeballs (harmless entries if that mod is absent)
    QUICK_BALL  = { body = { 232, 216,  56 }, accent = {  40,  88, 168 } },
    TIMER_BALL  = { body = { 232, 232, 232 }, accent = { 192,  56,  48 } },
    NET_BALL    = { body = {  80, 176, 168 }, accent = { 216, 240, 236 } },
    DUSK_BALL   = { body = {  64,  88,  64 }, accent = { 200, 160,  48 } },
    HEAVY_BALL  = { body = { 144, 152, 160 }, accent = {  48,  56,  64 } },
    REPEAT_BALL = { body = { 224, 104,  56 }, accent = { 240, 224, 128 } },
    DREAM_BALL  = { body = { 232, 152, 192 }, accent = { 248, 224, 232 } },
    LEVEL_BALL  = { body = { 224, 184,  72 }, accent = {  48,  40,  32 } },
    DIVE_BALL   = { body = {  88, 152, 224 }, accent = { 216, 240, 248 } },
  }
  mod.exports.colors = COLORS

  -- Per-save player choices. The editor stores the third visible colour once
  -- plus which region receives it; a four-colour Game Boy OBJ sprite has one
  -- transparent slot and only three visible slots, so band and outline cannot
  -- be independently coloured at the same time.
  local COLOR_SAVE_KEY = "ball_color_overrides"
  local EDITOR_SCREEN = "PokeballColorEditor"
  local EDITOR_PC_ROW = "pokeball_colors_editor"

  local function rgbCopy(c)
    return { c[1], c[2], c[3] }
  end

  local function entryCopy(c)
    if not c then return nil end
    local out = { body = rgbCopy(c.body), accent = rgbCopy(c.accent) }
    if c.line then out.line = rgbCopy(c.line) end
    if c.outline then out.outline = rgbCopy(c.outline) end
    return out
  end

  -- CACHED, because these are read from DRAW paths.  resolveEntry consults
  -- savedEntry before it consults throwCache, and resolveEntry is reached
  -- once per anim sprite per frame through animSpriteColors -- so an
  -- uncached savedOverrides was a mod.save:get plus three table allocations
  -- per sprite per frame during every toss, shake and resting ball.  The
  -- ball list's saved-marker column read it once per visible row per frame
  -- on top of that.
  --
  -- Invalidated in exactly the three places the answer can change: this
  -- mod's own writes, and game.ready -- which is a DIFFERENT save, so the
  -- cache must not survive it.  Nothing else writes this key; it is
  -- published as owns.colorEditorSave precisely so nothing else does.
  local overridesCache          -- the raw save table
  local entryCache              -- id -> built entry | false (known absent)

  local function invalidateOverrides()
    overridesCache, entryCache = nil, nil
    throwCache = {}
  end

  local function savedOverrides()
    if overridesCache then return overridesCache end
    local rows = mod.save:get(COLOR_SAVE_KEY)
    overridesCache = type(rows) == "table" and rows or {}
    return overridesCache
  end

  local function savedEntry(id)
    entryCache = entryCache or {}
    local hit = entryCache[id]
    if hit ~= nil then return hit or nil end
    local row = savedOverrides()[id]
    if type(row) ~= "table" or type(row.body) ~= "table"
       or type(row.accent) ~= "table" or type(row.third) ~= "table" then
      entryCache[id] = false
      return nil
    end
    local out = { body = rgbCopy(row.body), accent = rgbCopy(row.accent) }
    out[row.style == "outline" and "outline" or "line"] = rgbCopy(row.third)
    entryCache[id] = out
    return out
  end

  local function saveEntry(id, entry, style)
    local rows = savedOverrides()
    rows[id] = {
      body = rgbCopy(entry.body), accent = rgbCopy(entry.accent),
      third = rgbCopy(entry.line or entry.outline or entry.body),
      style = style == "outline" and "outline" or "line",
    }
    mod.save:set(COLOR_SAVE_KEY, rows)
    invalidateOverrides()
  end

  local function clearSavedEntry(id)
    local rows = savedOverrides()
    rows[id] = nil
    mod.save:set(COLOR_SAVE_KEY, rows)
    invalidateOverrides()
  end

  -- What this mod owns, for other mods to check before touching
  -- anything (see the ownership note in the README):
  --   colors           -- the color table and the rendering
  --   caughtBallField  -- mon.caughtBall, written at catch time.  Other
  --                       mods may READ it freely (a ribbon for balls
  --                       caught in X, etc).  Do not write it WHILE THIS
  --                       MOD IS INSTALLED.  If you need the field to
  --                       exist without this mod, write it only when
  --                       exports.owns.caughtBallField is absent, and
  --                       never overwrite a non-nil value -- then the two
  --                       writers can never disagree, and neither has to
  --                       know the other's load order.  Absent on mons
  --                       caught before 0.1.12 or with this mod
  --                       uninstalled, so always nil-check it.
  --   caughtBallColor / caughtBallPalette -- written only for balls whose
  --     colour is dynamic, so the Center can show what a ball actually
  --     looked like when it caught something.  Same rule as caughtBall:
  --     read freely, do not write while this mod is installed.
  mod.exports.owns = {
    colors = true,
    caughtBallField = "mon.caughtBall",
    caughtBallColorField = "mon.caughtBallColor",
    caughtBallPaletteField = "mon.caughtBallPalette",
    caughtBallPaletteRowField = "mon.caughtBallPaletteRow",
    colorResolvers = true,
    colorPresets = true,           -- exports.registerPreset
    colorEditorSave = COLOR_SAVE_KEY,
    colorEditorScreen = EDITOR_SCREEN,
  }

  -- ------------------------------------------------------------------
  -- Public registration API for other ball mods.
  --
  --   local pbc = mod.find("pokeball_colors")
  --   if pbc then pbc.exports.registerColors({
  --     MY_BALL = { body = {r,g,b}, accent = {r,g,b},
  --                 line = {r,g,b} },   -- optional, 0.1.15+
  --   }) end
  --
  -- `line` is the band along the seam.  Omit it and the ball renders
  -- two-tone on vanilla art exactly as it did before 0.1.15 -- which is
  -- also what happens if the player turns the band option off, or if this
  -- mod is an older copy that has never heard of the key.  So supplying
  -- it is always safe and never a hard dependency.
  --
  -- Owns the only-if-absent rule so callers cannot get it wrong: a key
  -- already present (a user override, or another mod that got there
  -- first) is never overwritten.  Safe to call at any time -- colors are
  -- read at draw time -- though game.ready is the conventional spot.
  -- Returns added, skipped.
  -- ------------------------------------------------------------------
  -- A color entry is OPAQUE past the keys validated here.  Anything else
  -- a caller puts on it (their own bookkeeping, a future key this mod
  -- does not know yet) is stored untouched and never rejected, so a
  -- newer caller keeps working against an older copy of this mod.  By
  -- the same rule an RGB list is checked for AT LEAST three numbers, not
  -- exactly three -- a fourth element (alpha, say) is the caller's
  -- business and only the first three are ever read.
  local function validColor(c)
    if type(c) ~= "table" then return false end
    for _, k in ipairs({ "body", "accent" }) do
      local v = c[k]
      if type(v) ~= "table" or #v < 3 then return false end
      for i = 1, 3 do
        if type(v[i]) ~= "number" then return false end
      end
    end
    -- optional keys: validated only when present, never required
    for _, k in ipairs({ "line", "outline" }) do
      local v = c[k]
      if v ~= nil then
        if type(v) ~= "table" or #v < 3 then return false end
        for i = 1, 3 do
          if type(v[i]) ~= "number" then return false end
        end
      end
    end
    return true
  end

  mod.exports.registerColors = function(colors)
    if type(colors) ~= "table" then
      mod.log:warn("registerColors: expected a table of id -> color")
      return 0, 0
    end
    local added, skipped = 0, 0
    for id, c in pairs(colors) do
      if type(id) ~= "string" or not validColor(c) then
        mod.log:warn("registerColors: bad entry for %s "
          .. "(need { body = {r,g,b}, accent = {r,g,b}, "
          .. "line = {r,g,b} optional })", tostring(id))
        skipped = skipped + 1
      elseif COLORS[id] ~= nil then
        skipped = skipped + 1          -- already set: never clobber
      else
        COLORS[id] = c
        added = added + 1
      end
    end
    if added > 0 then
      mod.log:info("registerColors: added %d ball color(s)", added)
    end
    return added, skipped
  end

  -- ------------------------------------------------------------------
  -- Dynamic colors (0.1.25), for a ball whose colour is not a constant --
  -- Too Many Balls' KECLEON BALL is the first.
  --
  --   pbc.exports.registerColorResolver("KECLEON_BALL", function(ctx)
  --     return { body = {r,g,b}, accent = {r,g,b}, line = {r,g,b} }
  --   end)
  --
  -- ctx carries `ball`, `surface` ("battle" | "catch"), and whatever the
  -- calling site has: `battle`, `mon`, `game`.  Return nil to fall back to
  -- the static entry, so a resolver that has nothing to say in a given
  -- situation costs nothing.
  --
  -- RESOLVED ONCE PER THROW, not per frame, and this is the part worth
  -- knowing: the colour funnel is HOT.  animSpriteColors runs once per OAM
  -- sprite plus up to three more for a tile straddling an attribute cell,
  -- and bandColor is asked again from sheetImage for every sprite -- tens
  -- of calls a frame, thousands a second.  A resolver is called once when
  -- the chain starts and the answer is held for the whole toss/wobble/rest,
  -- which is also what makes the ball a stable colour rather than a strobe.
  -- (A per-frame `live` mode would be a real visual effect but needs the
  -- resolver to be trivial; not built, and the cache is the only thing that
  -- would have to change.)
  --
  -- A resolver that throws is disabled for the session and reported to
  -- [ERRS] rather than being retried every frame inside a draw loop.
  -- ------------------------------------------------------------------
  -- ------------------------------------------------------------------
  -- Self-check: the band sheet is only correct if WE supply the palette.
  --
  -- The re-indexed sheet moves the seam onto DMG index 3 and the outline
  -- onto 2, which is right when animSpriteColors hands back
  -- { accent, body, line } and WRONG if anything blits it raw: index 3 is
  -- black, so the ball comes out GB-grey with a black band.  That is not
  -- hypothetical -- Gold & Silver Sprites 1.4.2 ships its own pre-coloured
  -- ball art and wraps AnimPlayer.draw/drawSprites to pass `colorFn = nil`
  -- in true-colour mode, so our colour wrap is never called while our sheet
  -- wrap still fires.  Reported from a Yellow save; grey ball, black band.
  --
  -- We cannot see that from here: colorFn is nilled downstream of us (they
  -- load first at priority 99, so their wrap is inside ours and we only
  -- ever see the original argument).  So detect it by RESULT instead.
  -- Across one ball chain, substituting the sheet without our colour pass
  -- running is a contradiction -- it cannot happen when we are the ones
  -- painting -- and it is checked at the START of the next chain, when both
  -- answers are known.  One throw looks wrong, then the band switches off
  -- for the session and the other mod's own art shows through, which is
  -- the right outcome: their balls are already coloured.
  --
  -- Deliberately not keyed on that mod's id.  Any mod that suppresses the
  -- anim palette pass produces the same contradiction and gets the same
  -- answer, including ones written after this.
  -- ------------------------------------------------------------------
  -- `conflictDetected` means "another mod owns the ball animation and our
  -- palette never reaches it".  What happens then is the PLAYER'S choice:
  -- defer (default) and let that mod's own artwork show, or take the ball
  -- back with "My ball colors over other mods" -- see bakedSheet below.
  -- 0.1.31: the verdict is keyed on whether we EXPECTED to colour this
  -- ball, not on whether we swapped the band sheet in.  0.1.30 used the
  -- sheet swap, which only ever happens for a ball that HAS a `line` -- so
  -- a PREMIER BALL (a colour but no band, like every mod ball) never
  -- tripped the detector, the conflict was never noticed, and the takeover
  -- toggle could not engage whichever way it was set.  Reported from
  -- device, and the reason 0.1.30 looked like it did nothing.
  --
  -- `colorPassEverRan` also gates the band swap now.  Until our palette has
  -- been seen to reach a ball once, the re-indexed sheet is not safe to
  -- serve: raw-blitted it is grey with a black band, which is the original
  -- screenshot.  Costs the black band on the first throw of a session.
  local chainWanted, bandColorRan = false, false
  local conflictDetected, colorPassEverRan = false, false

  local RESOLVERS = {}
  local resolverDead = {}
  throwCache = {}

  -- ------------------------------------------------------------------
  -- PRESETS REGISTERED BY OTHER MODS.
  --
  -- registerColors sets a ball's DEFAULT and deliberately never clobbers one
  -- that exists, so a mod wanting to recolour a ball this mod already owns --
  -- the five natives, which is exactly the overlap -- finds every entry
  -- silently skipped.  That is correct for defaults and useless for this
  -- case.
  --
  -- So a second, additive door: contribute a NAMED colourway that appears in
  -- the editor beside this mod's own, and let the player choose.  Nothing is
  -- overwritten, nothing has to yield, and two mods with an opinion about the
  -- Poke Ball stop being a conflict at all.
  --
  --   local pbc = mod.find("pokeball_colors")
  --   if pbc and pbc.exports and pbc.exports.registerPreset then
  --     pbc.exports.registerPreset("POKE_BALL", "COLORFIX",
  --       { body = {224,72,56}, accent = {248,216,208}, outline = {24,24,24} })
  --   end
  --
  -- The entry is the same shape registerColors takes, so there is one colour
  -- shape across this whole API.  NOTE for anyone porting from a wrap of
  -- animSpriteColors: that returns { index1, index2, index3 } positionally,
  -- where index 1 is the lower crescent (our `accent`), index 2 the upper
  -- mass (our `body`) and index 3 the rim (our `outline`).  Position order is
  -- the same; only the names differ, and getting it backwards produces a
  -- plausible-looking but inverted ball.
  local MOD_PRESETS = {}

  mod.exports.registerPreset = function(ballId, name, entry)
    if type(ballId) ~= "string" or ballId == ""
       or type(name) ~= "string" or name == "" then
      mod.log:warn("registerPreset: need a ball id and a preset name")
      return false
    end
    if not validColor(entry) then
      mod.log:warn("registerPreset: bad colour for %s/%s (need "
        .. "{ body = {r,g,b}, accent = {r,g,b}, line|outline optional })",
        ballId, name)
      return false
    end
    local list = MOD_PRESETS[ballId]
    if not list then list = {} MOD_PRESETS[ballId] = list end
    for _, existing in ipairs(list) do
      if existing.name == name then
        -- non-clobber, matching registerColors: a repeated call is a no-op
        -- rather than a silent redefinition of someone else's row
        return false
      end
    end
    list[#list + 1] = {
      name = name,
      body = rgbCopy(entry.body), accent = rgbCopy(entry.accent),
      third = rgbCopy(entry.line or entry.outline or entry.body),
      style = entry.line and "line" or "outline",
    }
    mod.log:info("registerPreset: %s gained the preset %s", ballId, name)
    return true
  end

  mod.exports.registerColorResolver = function(id, fn)
    if type(id) ~= "string" or id == "" or type(fn) ~= "function" then
      mod.log:warn("registerColorResolver: need (ballId, function)")
      return false
    end
    if RESOLVERS[id] ~= nil then return false end   -- never clobber
    RESOLVERS[id] = fn
    mod.log:info("registerColorResolver: %s is now dynamic", id)
    return true
  end

  -- The one place a ball's colour is decided.  Everything below reads
  -- through this rather than indexing COLORS, so a resolver reaches every
  -- surface at once.
  local function resolveEntry(ball, ctx)
    if not ball then return nil end
    local custom = savedEntry(ball)
    if custom then return custom end
    local fn = RESOLVERS[ball]
    if fn and not resolverDead[ball] then
      local hit = throwCache[ball]
      if hit ~= nil then
        if hit ~= false then return hit end
      else
        local ok, entry = pcall(fn, ctx or { ball = ball, surface = "battle" })
        if not ok then
          resolverDead[ball] = true
          throwCache[ball] = false
          mod.log:warn("color resolver for %s errored: %s", ball,
            tostring(entry))
          Runtime.reportError("pokeball_colors",
            string.format("%s resolver failed", tostring(ball)))
        elseif entry ~= nil and validColor(entry) then
          throwCache[ball] = entry
          return entry
        else
          if entry ~= nil then
            mod.log:warn("color resolver for %s returned a bad entry; "
              .. "using its static color", ball)
          end
          throwCache[ball] = false
        end
      end
    end
    return COLORS[ball]
  end

  -- Public, so a mod reading exports.colors directly does not silently miss
  -- a resolver-backed ball.
  mod.exports.resolveColor = function(id, ctx) return resolveEntry(id, ctx) end

  -- ------------------------------------------------------------------
  -- BALL COLOR EDITOR: one wardrobe-style screen on every generation.
  --
  -- It is reached through the shared ui.pc.items hook. Red/Blue/Yellow use
  -- the saved entries only while ADVANCED colours are active, exactly like
  -- the rest of this mod; Gold/Silver/Crystal use them directly.
  -- ------------------------------------------------------------------
  local VISIBLE_EDITOR_ROWS = 8
  local GENERIC_PRESETS = {
    -- NOT "CLASSIC": with DEFAULT now first in the cycle, a preset called
    -- CLASSIC read as "put it back how it was" while actually painting the
    -- ball Poke Ball red.  Every preset name here is a colourway.
    { name = "CRIMSON", body = {224,72,56}, accent = {248,216,208},
      third = {0,0,0}, style = "outline" },
    { name = "OCEAN", body = {48,112,224}, accent = {192,232,248},
      third = {8,32,96}, style = "outline" },
    { name = "FOREST", body = {64,152,80}, accent = {208,240,184},
      third = {16,56,24}, style = "line" },
    { name = "GOLD", body = {248,208,64}, accent = {176,120,16},
      third = {0,0,0}, style = "outline" },
    { name = "PURPLE", body = {152,72,200}, accent = {232,200,248},
      third = {40,16,64}, style = "line" },
    { name = "MONO", body = {120,120,120}, accent = {232,232,232},
      third = {24,24,24}, style = "outline" },
  }
  local BALL_PRESETS = {
    POKE_BALL = {
      { "CRIMSON", {224,72,56}, {248,216,208}, {0,0,0}, "outline" },
      { "PREMIER", {240,240,232}, {224,72,56}, {120,24,24}, "line" },
      { "ROCKET", {48,48,56}, {240,48,40}, {0,0,0}, "outline" },
    },
    GREAT_BALL = {
      { "AZURE", {56,112,216}, {208,224,248}, {0,0,0}, "outline" },
      { "COBALT", {32,72,168}, {112,200,248}, {8,24,72}, "outline" },
      { "SCARLET", {200,48,56}, {248,200,112}, {72,8,16}, "line" },
    },
    ULTRA_BALL = {
      { "GOLD RIM", {248,208,64}, {176,120,16}, {0,0,0}, "outline" },
      { "RETRO", {232,192,40}, {40,40,40}, {24,24,24}, "outline" },
      { "PLATINUM", {216,224,232}, {104,112,128}, {24,24,32}, "outline" },
    },
    MASTER_BALL = {
      { "VIOLET", {152,72,200}, {232,200,248}, {0,0,0}, "outline" },
      { "GALAXY", {64,40,144}, {216,120,240}, {16,8,48}, "outline" },
      { "PEARL", {240,224,248}, {176,112,208}, {72,32,96}, "line" },
    },
    SAFARI_BALL = {
      { "OLIVE", {112,160,72}, {224,232,200}, {0,0,0}, "outline" },
      { "MARSH", {72,112,72}, {176,200,136}, {24,48,32}, "line" },
      { "DESERT", {184,144,72}, {240,216,152}, {72,48,16}, "outline" },
    },
    PARK_BALL = {
      { "PARK", {232,136,72}, {248,224,176}, {88,48,16}, "line" },
      { "BLOOM", {208,88,144}, {248,208,224}, {88,24,56}, "outline" },
    },
    FRIEND_BALL = {
      { "FRIEND", {104,184,80}, {232,216,72}, {24,72,32}, "line" },
      { "JADE", {40,144,112}, {176,240,184}, {8,56,48}, "outline" },
    },
    HEAVY_BALL = {
      { "STEEL", {144,152,160}, {216,224,232}, {48,56,64}, "outline" },
      { "IRON", {72,80,96}, {168,176,192}, {16,24,32}, "line" },
    },
    LEVEL_BALL = {
      { "LEVEL", {224,184,72}, {248,224,152}, {48,40,32}, "line" },
      { "VOLCANO", {208,72,32}, {248,184,48}, {64,16,8}, "outline" },
    },
    LURE_BALL = {
      { "LURE", {64,144,216}, {192,232,248}, {16,56,104}, "line" },
      { "DEEP SEA", {32,72,152}, {80,208,216}, {8,24,72}, "outline" },
    },
    FAST_BALL = {
      { "FAST", {232,96,48}, {248,224,72}, {96,24,8}, "line" },
      { "FLASH", {248,208,40}, {248,248,200}, {184,48,16}, "outline" },
    },
    MOON_BALL = {
      { "MOON", {80,88,120}, {216,224,232}, {24,24,48}, "outline" },
      { "ECLIPSE", {32,32,56}, {232,192,72}, {0,0,16}, "line" },
    },
    LOVE_BALL = {
      { "LOVE", {224,104,144}, {248,216,224}, {104,24,56}, "line" },
      { "HEART", {192,48,88}, {248,176,200}, {72,8,32}, "outline" },
    },
  }

  -- Too Many Balls' balls (kanto_balls, BALL_PALETTES).  Two colourways
  -- each, derived from that mod's own palette rows so the alternates read as
  -- variants of the ball rather than unrelated colours.  DEFAULT is always
  -- available above them and is what the ball ships as, so nothing here
  -- needs to restate it.  Ids absent when that mod is not installed simply
  -- never match -- presetsForBall falls to the generic list.
  local TMB_PRESETS = {
    -- ALTERNATES ONLY.  0.1.49 gave each of these balls a first preset named
    -- after the ball and derived from Too Many Balls' own palette row, so it
    -- sat next to ORIGINAL looking like a second copy of it -- and on ORIGIN
    -- BALL the two rows literally read ORIGIN and ORIGINAL.  The ball's own
    -- colour IS ORIGINAL and nothing here restates it: every row below is a
    -- genuine departure, and none is named after its ball.
    PREMIER_BALL  = { { "ONYX", {56,56,64}, {200,200,208}, {16,16,16} },
                      { "CORAL", {240,120,96}, {248,216,200}, {96,32,24} } },
    NEST_BALL     = { { "AMBER", {216,160,48}, {248,224,152}, {72,48,8} },
                      { "COBALT", {40,80,192}, {176,208,248}, {8,24,72} } },
    HEAL_BALL     = { { "MINT", {120,216,184}, {224,248,240}, {24,80,64} },
                      { "PLUM", {120,64,136}, {232,208,240}, {40,16,48} } },
    MIRROR_BALL   = { { "PRISM", {136,168,232}, {232,216,248}, {40,40,88} },
                      { "COPPER", {192,112,56}, {240,208,168}, {72,32,8} } },
    SILPH_BALL    = { { "NEON", {64,224,208}, {248,120,200}, {16,48,56} },
                      { "SLATE", {96,104,120}, {208,216,228}, {24,28,40} } },
    SNARE_BALL    = { { "BRIAR", {104,80,56}, {200,184,128}, {32,24,16} },
                      { "CITRUS", {216,208,64}, {248,248,192}, {88,80,8} } },
    CATALYST_BALL = { { "EMBER", {224,96,48}, {248,200,120}, {72,24,8} },
                      { "JADE", {48,160,120}, {200,240,220}, {8,56,40} } },
    DRIFT_BALL    = { { "STORM", {88,104,136}, {200,216,240}, {24,32,48} },
                      { "PEACH", {248,176,136}, {248,232,216}, {112,56,32} } },
    KECLEON_BALL  = { { "CITRUS", {216,208,64}, {248,248,192}, {88,80,8} },
                      { "COBALT", {40,80,192}, {176,208,248}, {8,24,72} } },
    CRADLE_BALL   = { { "DAWN", {248,192,152}, {248,232,216}, {96,56,40} },
                      { "MIDNITE", {40,40,56}, {168,176,216}, {8,8,16} } },
    ACE_BALL      = { { "TROPHY", {216,176,64}, {248,232,176}, {72,56,16} },
                      { "JADE", {48,160,120}, {200,240,220}, {8,56,40} } },
    LUXURY_BALL   = { { "VELVET", {96,32,56}, {232,184,120}, {32,8,16} },
                      { "IVORY", {240,236,224}, {200,192,168}, {56,52,40} } },
    CHERISH_BALL  = { { "ROSE", {232,128,160}, {248,216,224}, {88,24,48} },
                      { "SNOW", {236,240,248}, {184,200,224}, {56,64,80} } },
    CAGE_BALL     = { { "RUST", {152,88,48}, {216,168,112}, {48,24,8} },
                      { "MOSS", {80,136,72}, {200,232,176}, {16,48,24} } },
    CRYSTAL_BALL  = { { "FROST", {120,184,224}, {232,244,252}, {24,48,72} },
                      { "AMETHYS", {152,104,200}, {232,208,248}, {48,24,72} } },
    STRANGE_BALL  = { { "VOID", {40,32,64}, {136,120,200}, {8,8,24} },
                      { "CORAL", {240,120,96}, {248,216,200}, {96,32,24} } },
    ORIGIN_BALL   = { { "RELIC", {168,144,96}, {232,216,176}, {56,40,24} },
                      { "ONYX", {56,56,64}, {200,200,208}, {16,16,16} } },
    BEAST_BALL    = { { "AETHER", {224,232,240}, {120,200,216}, {40,56,72} },
                      { "CORAL", {240,120,96}, {248,216,200}, {96,32,24} } },
    GS_BALL       = { { "ANTIQUE", {168,136,64}, {224,208,160}, {48,32,8} },
                      { "JADE", {48,160,120}, {200,240,220}, {8,56,40} } },
    QUICK_BALL    = { { "SPARK", {248,232,96}, {248,248,216}, {96,72,8} },
                      { "SLATE", {96,104,120}, {208,216,228}, {24,28,40} } },
    TIMER_BALL    = { { "MIDNITE", {40,40,56}, {216,64,64}, {8,8,16} },
                      { "SAND", {216,192,136}, {248,240,216}, {88,72,32} } },
    NET_BALL      = { { "REEF", {64,184,144}, {240,232,168}, {16,56,48} },
                      { "SUNSET", {232,128,72}, {248,208,152}, {88,32,16} } },
    DUSK_BALL     = { { "TWILITE", {88,72,136}, {232,176,96}, {24,16,48} },
                      { "ASH", {136,136,144}, {232,232,236}, {40,40,48} } },
    REPEAT_BALL   = { { "ECHO", {160,120,200}, {232,216,248}, {48,24,72} },
                      { "MOSS", {80,136,72}, {200,232,176}, {16,48,24} } },
    DREAM_BALL    = { { "LULLABY", {136,168,216}, {240,240,248}, {32,48,80} },
                      { "PEACH", {248,176,136}, {248,232,216}, {112,56,32} } },
    DIVE_BALL     = { { "ABYSS", {16,40,88}, {80,168,200}, {0,8,24} },
                      { "LAGOON", {56,184,192}, {208,244,248}, {8,64,72} } },
  }

  -- The Gold-family palette a ball's throw ACTUALLY resolves to, or nil.
  local function goldSeed(id)
    if not (gameRef and gameRef.data and gameRef.data.gen2Palettes) then
      return nil, nil
    end
    local okBS, BS2 = pcall(require, "src.ui.gen2.BattleState")
    -- `and` TRUNCATES a call to one value, so folding this into the
    -- condition made `name` always nil, every lookup miss, and every ball
    -- open on the red POKE_BALL fallback until the player cycled a preset.
    -- The engine documents the same trap at BattleAnimView.lua:57.
    -- Deliberately the chain from BENEATH our own wrap.  Since 0.1.52 that
    -- wrap answers with this mod's colour for an un-customised cart ball, so
    -- asking it here would make ORIGINAL report our colour as the ball's own
    -- -- the one thing it must never do.  goldBallPaletteBase is what was
    -- installed before us: Too Many Balls' wrap when that mod is present,
    -- the cart's own table otherwise.
    local name
    if goldBallPaletteBase then
      local okName, res = pcall(goldBallPaletteBase, {}, id)
      if okName and type(res) == "string" then name = res end
    elseif okBS and type(BS2) == "table"
           and type(BS2.ballPalette) == "function" then
      local okName, res = pcall(BS2.ballPalette, {}, id)
      if okName and type(res) == "string" then name = res end
    end
    local set = gameRef.data.gen2Palettes.battleObjects
    local row = name and set and set[name]
    if type(row) == "table" and row[2] and row[3] and row[4] then
      return { accent = rgbCopy(row[2]), body = rgbCopy(row[3]),
               outline = rgbCopy(row[4]) }, name
    end
    return nil, name
  end

  -- This mod's OWN colourway for a ball -- the first entry of whichever
  -- table covers it.  This is what RESTORE DEFAULT hands back, and it is
  -- deliberately not "whatever the game would draw untouched": the point of
  -- the mod is its palette, so its palette is the baseline.  A ball nothing
  -- covers falls to what the game draws, then to the generic list, rather
  -- than being asserted as red.
  -- The five native balls' colours lived in two hand-maintained places:
  -- COLORS, which the Gen 1 throw reads, and the first row of BALL_PRESETS,
  -- which the editor seed and the Gen 2 assertion read.  They agreed only by
  -- inspection, and a change to one would have drawn one colour while the
  -- editor displayed another -- exactly the mismatch 0.1.48 existed to fix.
  -- Derive the preset row from COLORS instead, so there is one source and no
  -- way to desync.  The preset's NAME is its own; only the colours are taken.
  for id, preset in pairs(BALL_PRESETS) do
    local c = COLORS[id]
    if c then
      local row = preset[1]
      row[2] = rgbCopy(c.body)
      row[3] = rgbCopy(c.accent)
      row[4] = rgbCopy(c.line or c.outline or c.body)
      row[5] = c.line and "line" or "outline"
    end
  end

  local function fromRow(row)
    return { name = row[1], body = rgbCopy(row[2]), accent = rgbCopy(row[3]),
             third = rgbCopy(row[4]), style = row[5] or "outline" }
  end

  -- The CART's own balls are this mod's to dress: its colourway is their
  -- default.  A ball another mod ADDED is that mod's and keeps whatever its
  -- author registered, which is why this answers ONLY for BALL_PRESETS and
  -- nil for everything else.
  --
  -- It used to carry goldSeed / resolveEntry / generic fallbacks below this
  -- line.  They were unreachable: both callers gate on assertsGoldDefault,
  -- whose first test is `BALL_PRESETS[id] ~= nil` -- the exact condition
  -- this returns on.  Dead code describing ownership rules it never
  -- enforced is worse than none, so it is gone and the contract is the
  -- nil: a caller that wants a non-cart ball's colour asks goldSeed or
  -- resolveEntry directly, as editableEntry already does.
  local function cartDefaultPreset(id)
    local rows = BALL_PRESETS[id]
    if not rows then return nil end
    return fromRow(rows[1])
  end

  -- Does this mod paint this ball on a Gen 2 boot with nothing saved?
  -- Only the cart's own balls, so a mod ball keeps its author's colour
  -- unless the player picks something else in the editor.
  local function assertsGoldDefault(id)
    -- The generation test was missing, so this answered true on Red/Blue/
    -- Yellow too and sent editableEntry's seed through BALL_PRESETS instead
    -- of COLORS.  Harmless while the five natives agree, but BALL_PRESETS
    -- also holds the eight Johto balls, none of which COLORS has -- so on a
    -- Gen 1 boot the editor would have offered a colour the throw could not
    -- draw.  Capability, not a version name, like every other gate here.
    return BALL_PRESETS[id] ~= nil
      and gameRef and gameRef.data and gameRef.data.gen2Palettes ~= nil
      and mod.options:get("enabled")
      and mod.options:get("gen2_recolor")
  end

  -- cartDefaultPreset's {third, style} shape as the {line|outline} shape the
  -- colour entries use.
  local function entryFromPreset(p)
    local out = { body = rgbCopy(p.body), accent = rgbCopy(p.accent) }
    out[p.style == "line" and "line" or "outline"] = rgbCopy(p.third)
    return out
  end

  local function presetsForBall(id)
    local rows = BALL_PRESETS[id] or TMB_PRESETS[id]
    local out = {}
    if rows then
      for i, row in ipairs(rows) do
        out[i] = { name = row[1], body = row[2], accent = row[3],
          third = row[4], style = row[5] or "outline" }
      end
    else
      for i, g in ipairs(GENERIC_PRESETS) do out[i] = g end
    end
    -- Colourways other mods contributed, after this mod's own and before
    -- ORIGINAL -- so the list reads: ours, theirs, the ball's own.
    for _, p in ipairs(MOD_PRESETS[id] or {}) do
      out[#out + 1] = p
    end
    -- The ball's OWN colour, kept as a named choice.  Called ORIGINAL and not
    -- GEN 2 because for a mod-added ball it is not the cart's colour at all --
    -- goldSeed walks the ballPalette wrap chain, so on a Too Many Balls ball
    -- it returns the palette THAT mod registered.  ORIGINAL is true for both.
    -- Only Gen 2 has one to offer: Gen 1 has no native ball colour, the
    -- vanilla ball being two SGB zone shades.
    local native = goldSeed(id)
    if native then
      out[#out + 1] = { name = "ORIGINAL", body = native.body,
                        accent = native.accent, third = native.outline,
                        style = "outline" }
    end
    return out
  end

  local function ballCatalog(game)
    local data = game and game.data or {}
    local records = data.gen2Balls or data.balls or {}
    -- EVERY ball the game knows, mod-added included.  The SHOW MOD BALLS
    -- toggle went in 0.1.55 -- hiding balls you own from a list of balls you
    -- own is not a preference -- but its `includeMods` local stayed behind
    -- hardcoded to true, which made the filter below constant and left the
    -- VANILLA_BALLS table it consulted with no reader at all.  Both gone.
    local out, seen = {}, {}
    local function add(id)
      if seen[id] then return end
      seen[id] = true
      local item = data.items and data.items[id]
      out[#out + 1] = {
        id = id,
        label = (item and item.name) or id:gsub("_", " "),
        index = item and item.index or 9999,
      }
    end
    for id in pairs(records) do add(id) end
    -- On Gen 2 the balls REGISTRY is not where mod balls live.  Nothing at
    -- Gold's throw site reads a mod's ball record, so Too Many Balls
    -- deliberately registers only an ITEMS record there and stamps
    -- `pocket = "BALL"` at game.ready (kanto_balls/main.lua:460-495) --
    -- which is exactly the test Gold itself uses to decide something is a
    -- ball (gen2/BattleState.lua:3181).  Walking gen2Balls alone therefore
    -- showed the player nothing but the natives.
    if data.items then
      for id, def in pairs(data.items) do
        if type(def) == "table" and (def.pocket == "BALL" or def.ball) then
          add(id)
        end
      end
    end
    table.sort(out, function(a, b)
      if a.index ~= b.index then return a.index < b.index end
      return a.label < b.label
    end)
    return out
  end

  -- One [ERRS] line per ball that cannot be seeded, once each.  Silent here
  -- means "looks like a red Poke Ball for no stated reason".
  local seedFailed = {}
  local function seedFail(fmt, ...)
    local msg = "editor seed: " .. string.format(fmt, ...)
    if seedFailed[msg] then return end
    seedFailed[msg] = true
    mod.log:warn("%s", msg)
    Runtime.reportError("pokeball_colors", msg)
  end

  local function editableEntry(id)
    local saved = savedOverrides()[id]
    -- ORDER MATTERS, and it changed in 0.1.48.  On a Gen 2 boot this mod
    -- does NOT colour throws -- Gold owns its own ball palettes and we
    -- decorate -- so the truth about what a ball looks like there is Gold's
    -- palette, not our COLORS table.  Seeding from COLORS first meant the
    -- five balls we happen to carry showed our Gen 1 colours: the editor
    -- offered a PURPLE Master Ball on a game that throws a green one.
    -- So: a saved override, then what the game will actually draw, and only
    -- then our own table for a Gen 1 boot.
    local base = savedEntry(id)
    -- What is ACTUALLY on screen, in the order the throw resolves it: a
    -- saved override, then this mod's asserted colourway for a cart ball,
    -- then the ball's own palette.  Seeding from anything else is how 0.1.46
    -- ended up offering colours the game was not drawing.
    if not base and assertsGoldDefault(id) then
      base = entryFromPreset(cartDefaultPreset(id))
    end
    local goldName
    if not base then base, goldName = goldSeed(id) end
    if not base then
      base = resolveEntry(id, { ball = id, surface = "editor",
                                game = gameRef })
    end
    if not base and gameRef and gameRef.data and gameRef.data.gen2Palettes then
      -- Report rather than silently show red.  A mod ball with no resolvable
      -- palette is indistinguishable on screen from one whose owner simply
      -- chose red, which is what made CATALYST BALL and ORIGIN BALL
      -- unexplainable from a screenshot (device, 0.1.46).  Names which of
      -- the two halves failed.
      seedFail("%s: %s", tostring(id),
        goldName and ("palette " .. tostring(goldName) .. " has no row")
          or "no palette name")
    end
    base = base or COLORS.POKE_BALL
    local style = type(saved) == "table" and saved.style
      or (base.outline and "outline" or "line")
    return {
      body = rgbCopy(base.body), accent = rgbCopy(base.accent),
      third = rgbCopy(base.line or base.outline or base.body),
      style = style == "outline" and "outline" or "line",
    }
  end

  local function entryFromWorking(w)
    local out = { body = rgbCopy(w.body), accent = rgbCopy(w.accent) }
    out[w.style] = rgbCopy(w.third)
    return out
  end

  local function persistWorking(id, w)
    saveEntry(id, entryFromWorking(w), w.style)
  end

  -- Capability, not a version name -- the same test the Gold block at the
  -- bottom of this file uses.  It matters to the editor because the STYLE
  -- row is meaningless on Gen 2: Gold's ball art has no re-indexed variant,
  -- so slot 3 is the outline whatever the row says.
  local function isGen2(game)
    game = game or gameRef or mod.game
    return not not (game and game.data and game.data.gen2Palettes)
  end

  local function openColorEditor(game)
    game = game or gameRef or mod.game
    if not (game and game.stack) then return false end
    mod.ui.push(game, EDITOR_SCREEN)
    return true
  end

  mod.content.screens:register(EDITOR_SCREEN, {
    new = function(game)
      local Font, Theme = mod.ui.Font, mod.ui.Theme
      local balls = ballCatalog(game)
      local selected, scroll = 1, 0
      local mode, editRow = "list", 1
      local ball, working
      local presetIndex = 1
      local presets = GENERIC_PRESETS
      local restoredAll = false      -- one-shot confirmation on the list
      local listPaletteCache = {}
      local rgbPart, rgbChannel, rgbStep = "body", 1, 8
      local self = { game = game, isOpaque = true, isModOptions = true }

      -- Gold/Silver/Crystal space list rows two apart, like the Mart, so five
      -- fit between the header and the "n/N" line.
      --   Red/Blue/Yellow keep their approved compact list.
      local function visibleRows()
        return isGen2(self.game) and 5 or VISIBLE_EDITOR_ROWS
      end

      local function ensureVisible()
        local n = visibleRows()
        if selected <= scroll then scroll = selected - 1 end
        if selected > scroll + n then
          scroll = selected - n
        end
      end

      -- "RESTORE", not "RESTORE DEFAULT".  Row labels are truncated to nine
      -- glyphs, and nine is the ceiling rather than a choice: at x=16 they
      -- end at 88 and the ball preview starts at 96, so a longer label would
      -- run into the ball.  "RESTORE DEFAULT" therefore printed as
      -- "RESTORE D", which reads as nothing.  It pairs with RESTORE ALL at
      -- the bottom of the ball list.
      --
      -- The row's LABEL is also its identity -- the input handlers dispatch
      -- on rowKind(i), the string itself -- so this rename moves both at
      -- once and there is no second table to keep in step.
      --
      -- The STYLE row exists only where it can do something.  Gold, Silver
      -- and Crystal have no re-indexed ball art, so slot 3 is the outline
      -- whatever the row says -- 0.1.44 made it merely inert, and since
      -- 0.1.46 an inert row is not on
      -- screen at all.  Every other row shifts up by one there.
      -- Two constants, chosen between -- not two tables built on every call.
      -- This is read from the draw path and twice per input event through
      -- rowKind, so the old form allocated an array per lookup.
      local ROWS_GEN2 = { "PRESET", "BODY", "ACCENT", "THIRD", "RESTORE",
                          "DONE" }
      local ROWS_GEN1 = { "PRESET", "STYLE", "BODY", "ACCENT", "THIRD",
                          "RESTORE", "DONE" }
      local function editRows()
        return isGen2(self.game) and ROWS_GEN2 or ROWS_GEN1
      end

      -- What the visible row at `i` means, so the handlers below never have
      -- to know which layout is on screen.
      local function rowKind(i)
        return editRows()[i]
      end

      -- Does the working entry match one of the presets?  If it does not,
      -- the PRESET row must not claim it does: opening a ball seeds the
      -- editor from that ball's OWN colours and applies no preset, so
      -- showing "CLASSIC" there was a label that described nothing on
      -- screen -- and on a ball whose own colours happened to be reddish it
      -- read as "the default is wrong" (device, 0.1.46).
      local function sameRgb(a, b)
        return a and b and a[1] == b[1] and a[2] == b[2] and a[3] == b[3]
      end
      -- STYLE is part of the match.  Without it a working entry whose style
      -- is OUTLINE matched a "line" preset with the same three colours, so
      -- the PRESET row named a look the STYLE row contradicted -- and A on
      -- that row then silently flipped the style to agree with the label.
      local function matchingPreset(w, list)
        for i, p in ipairs(list or {}) do
          if sameRgb(p.body, w.body) and sameRgb(p.accent, w.accent)
             and sameRgb(p.third, w.third)
             and (p.style == "line") == (w.style == "line") then
            return i
          end
        end
        return 0                        -- 0 == "not a preset"; shows CUSTOM
      end

      local function beginEdit()
        ball = balls[selected]
        if not ball then return end
        listPaletteCache = {}
        working = editableEntry(ball.id)
        presets = presetsForBall(ball.id)
        presetIndex = matchingPreset(working, presets)
        editRow, mode = 1, "edit"
      end

      -- Every stop in the cycle is a NAMED colourway now.  0.1.49 kept a
      -- nameless DEFAULT at index 0 that meant "clear the override"; now
      -- a preset row offers names, and that
      -- the game's own colours belong in the list under an obvious one --
      -- ORIGINAL -- rather than hiding behind the word default.  Index 0 now
      -- only ever means "hand-edited RGB that matches no preset", which the
      -- row reports as CUSTOM and which cycling steps off.
      local function applyPreset()
        local p = presets[presetIndex]
        if not p then return end
        working = {
          body = rgbCopy(p.body), accent = rgbCopy(p.accent),
          third = rgbCopy(p.third), style = p.style,
        }
        persistWorking(ball.id, working)
      end

      local function adjust(v, direction)
        return math.max(0, math.min(255, v + direction * rgbStep))
      end

      function self:update(_dt)
        local input = game and game.input
        if not input then return end
        if mode == "list" then
          local last = #balls + 1        -- the RESTORE ALL row
          if input:wasPressed("up") or input:wasPressed("down")
             or input:wasPressed("b") then
            restoredAll = false
          end
          if input:wasPressed("up") and #balls > 0 then
            selected = selected > 1 and selected - 1 or last
            ensureVisible()
          elseif input:wasPressed("down") and #balls > 0 then
            selected = selected < last and selected + 1 or 1
            ensureVisible()
          elseif input:wasPressed("a") then
            if selected > #balls then
              -- RESTORE ALL: the RESTORE DEFAULT row applied to every ball
              -- in the list at once.  Clearing, for the reason given there:
              -- a cart ball then takes this mod's colourway and a mod-added
              -- ball its author's, with nothing pinned.
              for _, item in ipairs(balls) do
                clearSavedEntry(item.id)
              end
              restoredAll = true
              listPaletteCache = {}
            else
              beginEdit()
            end
          elseif input:wasPressed("b") then
            game.stack:pop()
          end
          return
        end

        if mode == "rgb" then
          if input:wasPressed("up") then
            rgbChannel = rgbChannel > 1 and rgbChannel - 1 or 3
          elseif input:wasPressed("down") then
            rgbChannel = rgbChannel < 3 and rgbChannel + 1 or 1
          elseif input:wasPressed("left") then
            working[rgbPart][rgbChannel] =
              adjust(working[rgbPart][rgbChannel], -1)
            persistWorking(ball.id, working)
          elseif input:wasPressed("right") then
            working[rgbPart][rgbChannel] =
              adjust(working[rgbPart][rgbChannel], 1)
            persistWorking(ball.id, working)
          elseif input:wasPressed("a") then
            rgbStep = rgbStep == 1 and 8 or (rgbStep == 8 and 32 or 1)
          elseif input:wasPressed("b") then
            presetIndex = matchingPreset(working, presets)
            mode = "edit"
          end
          return
        end

        -- Everything below dispatches on the row's NAME, never its number,
        -- so the Gen 2 layout (no STYLE row) needs no parallel index math.
        local rows = editRows()
        -- One stepper for both ways of changing the preset: LEFT/RIGHT and
        -- A.  A advances rather than re-applying what is already showing --
        -- re-applying looked like the button did nothing.
        local function stepPreset(direction)
          if #presets == 0 then return end
          -- 1..#presets.  From CUSTOM (0) a step enters the list at
          -- whichever end the player moved toward.
          if presetIndex == 0 then
            presetIndex = direction > 0 and 1 or #presets
          else
            presetIndex = ((presetIndex - 1 + direction) % #presets) + 1
          end
          applyPreset()
        end
        local function toggleStyle()
          working.style = working.style == "line" and "outline" or "line"
          persistWorking(ball.id, working)
          presetIndex = matchingPreset(working, presets)
        end
        if input:wasPressed("up") then
          editRow = editRow > 1 and editRow - 1 or #rows
        elseif input:wasPressed("down") then
          editRow = editRow < #rows and editRow + 1 or 1
        elseif input:wasPressed("left") or input:wasPressed("right") then
          local direction = input:wasPressed("right") and 1 or -1
          local kind = rowKind(editRow)
          if kind == "PRESET" then
            stepPreset(direction)
          elseif kind == "STYLE" then
            toggleStyle()
          end
        elseif input:wasPressed("a") then
          local kind = rowKind(editRow)
          if kind == "PRESET" then
            stepPreset(1)
          elseif kind == "STYLE" then
            toggleStyle()
          elseif kind == "BODY" or kind == "ACCENT" or kind == "THIRD" then
            rgbPart = kind:lower()
            rgbChannel, mode = 1, "rgb"
          elseif kind == "RESTORE" then
            -- CLEARING is the whole operation now.  0.1.51 wrote this mod's
            -- colourway instead, because back then clearing on Gold handed
            -- the ball to the cart palette.  0.1.52 removed that reason: with
            -- nothing saved, customGoldPalette already asserts our colourway
            -- for a cart ball and stays out of the way for a mod-added one.
            -- So clearing now means exactly "this mod's default" on both
            -- generations -- and, unlike a written entry, it does not PIN a
            -- mod ball's colour where that mod could later retune it.
            clearSavedEntry(ball.id)
            working = editableEntry(ball.id)
            presetIndex = matchingPreset(working, presets)
          elseif kind == "DONE" then
            mode = "list"
          end
        elseif input:wasPressed("b") then
          mode = "list"
        end
      end

      local previewCanvas

      local function drawBallPreview(x, y, w)
        if not w then return end
        local G = love.graphics
        previewCanvas = previewCanvas or G.newCanvas(48, 48)

        -- Gen 1's Advanced colour pass is applied to the completed 160x144
        -- frame, after this screen returns. Clearing the active shader here
        -- therefore is not enough: raw RGB primitives are still quantized by
        -- that later pass. Bake the preview into a tiny drawable and ask the
        -- renderer to replay it after the final palette composite, using the
        -- same true-colour UI seam as engine-authored sprite previews.
        G.push("all")
        G.setCanvas(previewCanvas)
        -- Binding a Canvas does NOT reset the transform or the scissor, and
        -- Gen 2 draws every state inside Playfield.push (Playfield.lua:58-66),
        -- which sets BOTH: a translate to the letterbox origin and a scissor
        -- in SCREEN space.  Inherited into a 48x48 canvas that put the drawing
        -- outside it and clipped whatever was left, so on Gold/Crystal the
        -- preview came out fully blank.  Gen 1 never showed it because its
        -- states draw into Renderer's 160x144 UI canvas at identity.  The
        -- engine warns about exactly this at Game2.lua:1441.  push("all")
        -- saved both, so pop() puts them back.
        G.origin()
        G.setScissor()
        G.clear(0, 0, 0, 0)
        local previousShader = G.getShader()
        G.setShader()
        G.setColor(1, 1, 1, 1)

        -- The REAL sprite, whenever the sheet can be read.  That is the whole
        -- point of the swatch: someone picking colours should be looking at
        -- the ball that will be thrown.
        local art = previewBallArt and previewBallArt(
          -- `true`: the third colour always paints now, so the seam/outline
          -- choice is entirely the entry's own style.
          self.game or gameRef, w, true,
          isGen2(self.game))
        if art then
          art:setFilter("nearest", "nearest")
          -- 16x16 art at 3x.  The ball's own pixels occupy x 2..13, y 4..15
          -- of that frame, so shifting by -(2*3)+6 = 0 and -(4*3)+6 = -6
          -- lands its 12x12 box centred in the 48x48 canvas.
          G.draw(art, 0, -6, 0, 3, 3)
        else
          -- FALLBACK only: no cache yet, an unreadable sheet path, a headless
          -- run.  An approximation of the ball in the same three regions --
          -- close enough to keep the editor usable, and never what the player
          -- sees when the art is available.
          local function set(c)
            G.setColor(c[1] / 255, c[2] / 255, c[3] / 255, 1)
          end
          local rim  = (w.style == "outline") and w.third or BLACK
          local seam = (w.style == "line") and w.third or BLACK
          set(rim)
          G.circle("fill", 24, 24, 22)                            -- perimeter
          set(w.accent)
          G.circle("fill", 24, 24, 20)                            -- lower half
          set(w.body)
          G.arc("fill", "pie", 24, 24, 20, math.pi, 2 * math.pi)  -- upper mass
          set(seam)
          G.rectangle("fill", 4, 21, 40, 5)                       -- the seam
          set(rim)
          G.circle("fill", 24, 24, 6)                             -- button ring
          set(w.accent)
          G.circle("fill", 24, 24, 4)                             -- button face
        end

        G.setShader(previousShader)
        G.pop()

        -- On Gen 2 this inline draw IS the preview: markUiSpriteRedraw only
        -- records while currentPass == "ui" (PaletteFX.lua:389), and that pass
        -- is set in Renderer:beginFrame, which only Gen 1's Game.lua calls
        -- (Game2 has its own present path and never reaches Renderer:endFrame's
        -- replay at Renderer.lua:1232).  So clear the shader around it rather
        -- than trusting whatever is bound to leave true RGB alone.  Harmless on
        -- Gen 1, where the replay still lands on top of it.
        local boundShader = G.getShader()
        G.setShader()
        G.setColor(1, 1, 1, 1)
        G.draw(previewCanvas, x - 24, y - 24)
        G.setShader(boundShader)
        PaletteFX.markUiSpriteRedraw(previewCanvas, nil, x - 24, y - 24)
      end

      -- Left/right affordance on the rows that cycle, the way Trainer
      -- Journey marks its PACE row.  It uses ASCII "<VALUE>", which is not
      -- an option here: neither `<` nor `>` is in the Gold charmap at all.
      -- Real arrow glyphs are, and Theme already names the one that is the
      -- SAME code on both generations:
      --   Theme.cursor       0xED  right arrow, red AND gold
      --   Theme.cursorHollow 0xEC  hollow right arrow, both
      --   0x71 left arrow, GOLD ONLY -- red has no left arrow at any code
      -- So the left arrow is drawn only where it exists, and the row still
      -- reads as adjustable on Gen 1 from the right arrow alone.
      -- ARROWS.  Established by rendering the actual glyph tiles out of both
      -- the red and gold font.png (mainBase 0x80, 16 per row), not by
      -- trusting the charmap table -- which lists arrows that are blank:
      --
      --   0xEC  hollow right triangle   present, identical on both
      --   0xED  filled right triangle   present, identical on both  (cursor)
      --   0xEE  filled DOWN triangle    present, identical on both  (more)
      --   0xDF  charmap says "left"     TILE IS EMPTY on both
      --   0xEB  charmap says "right"    empty on gold, a stub on red
      --   0x71  charmap says "left"     lives in the SWAPPABLE $60 extra
      --                                 page (extraBase 0x60, and
      --                                 FontBattleExtra can replace it), so
      --                                 0.1.46 drew whatever happened to
      --                                 hold that slot -- the stray symbol
      --                                 beside every preset name
      --
      -- So there is no left arrow to borrow, on either generation.  Draw one
      -- instead: the exact horizontal mirror of the 0xED tile, as rectangles,
      -- which is pixel-identical to the font's own arrow and needs no glyph
      -- at all.  Rows are { xOffset, width } within the 8x8 cell.
      local LEFT_ARROW_ROWS = {
        { 5, 2 }, { 4, 3 }, { 3, 4 }, { 2, 5 }, { 3, 4 }, { 4, 3 }, { 5, 2 },
      }
      local function drawLeftArrow(x, y)
        local G = love.graphics
        local r, g, b, a = G.getColor()
        G.setColor(0, 0, 0, 1)
        for i, row in ipairs(LEFT_ARROW_ROWS) do
          G.rectangle("fill", x + row[1], y + i - 1, row[2], 1)
        end
        G.setColor(r, g, b, a)
      end

      local CYCLER_RIGHT = 136          -- last column inside the frame

      -- rightEdge lets the RGB screen keep its values clear of the ball,
      -- which now sits at x 96..144.
      local function drawCycler(text, y, changeable, rightEdge)
        text = tostring(text or "")
        rightEdge = rightEdge or CYCLER_RIGHT
        -- `or` will not catch a ZERO width: 0 is truthy in Lua.  A zero would
        -- put the text at rightEdge, on top of the right arrow.
        local w = Font.width and Font.width(text)
        if type(w) ~= "number" or w <= 0 then w = #text * 8 end
        local vx = rightEdge - w
        Font.draw(text, vx, y)
        if not changeable then return end
        Font.drawCode(Theme.cursor, rightEdge, y)
        drawLeftArrow(vx - 8, y)
      end

      -- Truncate on a CODEPOINT boundary.  #s and s:sub count bytes, and item
      -- names here carry multi-byte glyphs -- POKe BALL's accented e is two
      -- -- so a cut could leave a lone continuation byte the charmap cannot
      -- map, drawing a stray glyph instead of a clean truncation.
      local function label(s, n)
        s = tostring(s or "")
        if #s <= n then return s end
        local cut = n
        -- back off while the next byte is a UTF-8 continuation (10xxxxxx)
        while cut > 0 do
          local b = s:byte(cut + 1)
          if not b or b < 0x80 or b >= 0xC0 then break end
          cut = cut - 1
        end
        return s:sub(1, cut)
      end

      -- Small true-colour chips use the same post-palette replay as the
      -- sprite. A separate canvas per screen position prevents deferred
      -- Gen 1 redraws from all sampling the last colour painted this frame.
      local chipCanvases = {}
      local function drawChip(x, y, c)
        local G = love.graphics
        local key = x .. ":" .. y
        local chip = chipCanvases[key]
        if not chip then
          chip = { canvas = G.newCanvas(6, 6) }
          chip.canvas:setFilter("nearest", "nearest")
          chipCanvases[key] = chip
        end
        local canvas = chip.canvas
        if not sameRgb(chip.color, c) then
          G.push("all")
          G.setCanvas(canvas)
          G.origin()
          G.setScissor()
          G.setShader()
          G.clear(0, 0, 0, 1)
          G.setColor(c[1] / 255, c[2] / 255, c[3] / 255, 1)
          G.rectangle("fill", 1, 1, 4, 4)
          G.pop()
          chip.color = rgbCopy(c)
        end
        G.push("all")
        G.setShader()
        G.setColor(1, 1, 1, 1)
        G.draw(canvas, x, y)
        G.pop()
        PaletteFX.markUiSpriteRedraw(canvas, nil, x, y)
      end

      function self:draw()
        local G = love.graphics
        local gen2 = isGen2(self.game)
        G.setColor(0, 0, 0, 1)
        Font.drawBox(0, 0, 20, 18)
        -- Use the game's own loaded frame, including the player's Gen 2
        -- frame choice. Gen 1 keeps its familiar single uninterrupted box.
        if gen2 then
          Font.drawBox(0, 0, 20, 3)
          Font.drawBox(0, 14, 20, 4)
        end
        if mode == "list" then
          Font.draw("BALL COLORS", 8, 8)
          if #balls == 0 then Font.draw("NO BALLS FOUND", 16, 32) end
          local marked = savedOverrides()
          local shown = visibleRows()
          local pitch = gen2 and 16 or 8
          for row = 1, shown do
            local i, item = scroll + row, balls[scroll + row]
            local y = 24 + (row - 1) * pitch
            if item then
              if i == selected then Font.drawCode(Theme.cursor, 8, y) end
              Font.draw(label(item.label, 12), 16, y)
              if marked[item.id] then Font.draw("*", 112, y) end
              local entry = listPaletteCache[item.id]
              if not entry then
                entry = editableEntry(item.id)
                listPaletteCache[item.id] = entry
              end
              drawChip(124, y + 1, entry.body)
              drawChip(132, y + 1, entry.accent)
              drawChip(140, y + 1, entry.third)
            elseif i == #balls + 1 then
              if i == selected then Font.drawCode(Theme.cursor, 8, y) end
              Font.draw("RESTORE ALL", 16, y)
            end
          end
          Font.draw(tostring(selected) .. "/" .. tostring(#balls + 1), 16, 104)
          -- Theme.moreArrow (0xEE, filled DOWN) is one of only three arrow
          -- glyphs that exist at the same code on BOTH generations -- see the
          -- note by drawLeftArrow before reaching for any other.
          if scroll + shown < #balls + 1 then
            Font.drawCode(Theme.moreArrow, 136, 104)
          end
          -- Gen 2 shows no button hints: the bottom box holds
          -- only a sentence, and only when there is something to say.
          if gen2 then
            if restoredAll then Font.draw("All restored.", 16, 120) end
          elseif restoredAll then
            Font.draw("ALL RESTORED", 16, 120)
          else
            Font.draw("A: EDIT", 16, 120)
            Font.draw("B: EXIT", 96, 120)
          end
        elseif mode == "edit" then
          Font.draw(label(ball and ball.label, 18), 8, 8)
          local rows = editRows()
          -- Two apart on Gen 2, RESTORE and DONE included.  Six
          -- rows that far apart only fit if they start right under the header.
          local gen2Y = { 24, 40, 56, 72, 88, 104 }
          if gen2 then Font.drawBox(11, 5, 8, 8) end
          for i, row in ipairs(rows) do
            local y = gen2 and gen2Y[i] or (24 + (i - 1) * 8)
            if i == editRow then Font.drawCode(Theme.cursor, 8, y) end
            Font.draw(label(row, 9), 16, y)
            if row == "BODY" or row == "ACCENT" or row == "THIRD" then
              drawChip(80, y + 1, working[row:lower()])
            end
          end
          -- Recompute after RGB or STYLE edits too: never leave a stale
          -- preset name attached to a hand-edited palette.
          local presetLabel = presetIndex > 0 and presets[presetIndex]
            and presets[presetIndex].name or "CUSTOM"
          drawCycler(label(presetLabel, 8), gen2 and gen2Y[1] or 24, #presets > 0)
          -- Only Gen 1 has a STYLE row, and it is the ONLY thing that decides
          -- where the third colour lands.  Gen 2 has no banded ball art, so
          -- slot 3 is always the rim there and the row would be inert.
          if not gen2 then
            drawCycler(working.style == "line" and "BAND" or "OUTLINE", 104, true)
          end
          drawBallPreview(120, gen2 and 72 or 60, working)
          -- B at 96, not 88: "A: SELECT" is nine glyphs at a flat 8px advance
          -- and ENDS at 88, so the two hints once printed as "A: SELECTB: BACK".
          -- One blank column separates them; confirmed on device.
          if not gen2 then
            Font.draw("A: SELECT", 16, 120)
            Font.draw("B: BACK", 96, 120)
          end
        else
          Font.draw(label(ball and ball.label, 18), 8, 8)
          Font.draw(string.upper(rgbPart) .. " RGB", 8, gen2 and 32 or 24)
          if gen2 then Font.drawBox(11, 5, 8, 8) end
          local names = { "R", "G", "B" }
          for i = 1, 3 do
            local y = 48 + (i - 1) * 16
            if i == rgbChannel then Font.drawCode(Theme.cursor, 16, y) end
            Font.draw(names[i], 32, y)
            drawCycler(("%03d"):format(working[rgbPart][i]), y, true, gen2 and 80 or 88)
            -- A monochrome level rail remains readable through Gen 1's
            -- palette pass. End ticks show the full 0..255 range.
            G.setColor(0, 0, 0, 1)
            local railWidth = gen2 and 48 or 56
            G.rectangle("fill", 32, y + 11, railWidth, 1)
            G.rectangle("fill", 32, y + 9, 1, 3)
            G.rectangle("fill", 31 + railWidth, y + 9, 1, 3)
            local level = math.floor(working[rgbPart][i] * (railWidth - 1) / 255)
            G.rectangle("fill", 31 + level, y + 9, 3, 3)
          end
          drawBallPreview(120, gen2 and 72 or 60, working)
          if gen2 then
            -- The step size is still worth knowing; said as a sentence in
            -- the bottom box, not as a button hint.
            Font.draw("Changes by " .. rgbStep .. ".", 16, 120)
          else
            Font.draw("STEP " .. rgbStep .. " (A)", 16, 104)
            Font.draw("B: BACK", 16, 120)
          end
        end
        G.setColor(1, 1, 1, 1)
      end

      -- ------------------------------------------------------------------
      -- A crash in here must not take the GAME down.
      --
      -- This screen composes with whatever else the player runs -- UI mods
      -- that replace menus, graphics mods that own the frame -- and a player
      -- reported the PC crashing on a mod set nobody here can reproduce.  An
      -- unhandled error in update or draw is a hard crash whose text the
      -- player never sees, so the report comes back as "it crashed" and the
      -- fault stays invisible.
      --
      -- So both are wrapped: the first failure is reported to [ERRS] with the
      -- engine's own message (file and line), the screen switches to a state
      -- that says so on screen, and B still backs out.  That turns an
      -- unreproducible crash into a legible one without pretending to fix it.
      local rawUpdate, rawDraw = self.update, self.draw
      local screenError = nil

      local function screenFail(where, err)
        if screenError then return end
        screenError = tostring(err or "?")
        local msg = "editor " .. where .. ": " .. screenError
        mod.log:error("%s", msg)
        Runtime.reportError("pokeball_colors", msg)
      end

      function self:update(dt)
        if screenError then
          -- Only the way out still responds, so a broken screen is never a
          -- soft-lock the player has to force-quit out of.
          local input = game and game.input
          if input and (input:wasPressed("b") or input:wasPressed("a"))
             and game.stack then
            game.stack:pop()
          end
          return
        end
        local ok, err = pcall(rawUpdate, self, dt)
        if not ok then screenFail("update", err) end
      end

      function self:draw()
        if not screenError then
          local ok, err = pcall(rawDraw, self)
          if not ok then screenFail("draw", err) end
          if not screenError then return end
        end
        -- Deliberately the plainest thing that can be drawn: whatever broke
        -- above may be the very call this would otherwise reuse.
        local G = love.graphics
        G.setColor(1, 1, 1, 1)
        G.rectangle("fill", 0, 0, 160, 144)
        G.setColor(0, 0, 0, 1)
        local okFont = pcall(function()
          Font.draw("BALL COLORS", 8, 8)
          Font.draw("SEE [ERRS] IN", 8, 40)
          Font.draw("THE MOD MENU", 8, 56)
          Font.draw("B: EXIT", 8, 120)
        end)
        if not okFont then
          -- even the font is unavailable: a bar is still a visible signal
          G.rectangle("fill", 8, 40, 144, 8)
        end
        G.setColor(1, 1, 1, 1)
      end

      ensureVisible()
      return self
    end,
  })

  local function wantsEntry(where)
    local pick = mod.options:get("editor_entry") or "pc"
    return pick == where or pick == "both"
  end

  local function editorRow(game)
    return {
      id = EDITOR_PC_ROW, label = "BALL COLORS",
      onSelect = function(_menu, liveGame)
        openColorEditor(liveGame or game)
      end,
    }
  end

  -- ------------------------------------------------------------------
  -- The shared BALLS row on the PC (0.1.78; agreed with Pokeball Seals):
  -- one shared BALLS row on the PC that opens a small list
  -- COLORS / SEALS, so Bill's PC is back to 6 rows with Pokeball Seals on.
  --
  -- The whole interface is one field on a ui.pc.items row: `ballTools`, a
  -- list of { key = <mod id>, label = <short name>, open = fn(game) }.
  --   * Alone, a mod inserts its own row as before (BALL COLORS) and carries
  --     ballTools = { its entry }, so a second mod can find it.
  --   * A mod that finds a row with ballTools adds its entry to that row and
  --     turns it into the shared one: id "balls", label "BALLS", keepOpen, and
  --     onSelect = its own opener.  Either mod may run first.
  --   * The opener lists the entries sorted by label (COLORS, SEALS) and opens
  --     the one picked; with a single entry it opens it directly.
  -- Nothing here checks whether the other mod is installed.
  local BALLS_ROW_ID = "balls"
  local BALL_TOOL_KEY = "pokeball_colors"

  -- Gen 2: ScriptMenu, Gold's generic VerticalMenu (src/ui/gen2/
  -- ScriptMenu.lua at v0.4.8).  It does not pop itself, so onChoose does;
  -- it answers 0 for B.  STATICMENU_CURSOR (0x80) puts the labels at
  -- (left + 2, top + 2), two rows apart.  Gen 1: the generic Menu
  -- (src/ui/Menu.lua), which pops itself before a row runs (no keepOpen), so
  -- B from the editor lands back on the PC list either way.
  local BALLS_LIST_LEFT, BALLS_LIST_TOP = 11, 4
  local function openBallTools(game, row)
    local tools = {}
    for _, t in ipairs(row and row.ballTools or {}) do
      if type(t) == "table" and type(t.label) == "string"
         and type(t.open) == "function" then
        tools[#tools + 1] = t
      end
    end
    table.sort(tools, function(a, b) return a.label < b.label end)
    if #tools == 0 or not (game and game.stack) then return end
    if #tools == 1 then return tools[1].open(game) end
    local labels = {}
    for i, t in ipairs(tools) do labels[i] = t.label end
    if isGen2(game) then
      local okSM, ScriptMenu = pcall(require, "src.ui.gen2.ScriptMenu")
      if not (okSM and type(ScriptMenu) == "table"
              and type(ScriptMenu.new) == "function") then
        Runtime.reportError("pokeball_colors", "BALLS list: ScriptMenu missing")
        return tools[1].open(game)
      end
      local left, top = BALLS_LIST_LEFT, BALLS_LIST_TOP
      game.stack:push(ScriptMenu.new(game, {
        header = {
          left = left, top = top, right = 19, bottom = top + 2 * #tools + 1,
          items = labels, dataFlags = 0x80,
        },
        kind = "pc_balls",
        onChoose = function(index)
          game.stack:pop()
          local t = tools[index]
          if t then t.open(game) end
        end,
      }))
    else
      local okM, Menu = pcall(require, "src.ui.Menu")
      if not (okM and type(Menu) == "table" and type(Menu.new) == "function") then
        Runtime.reportError("pokeball_colors", "BALLS list: Menu missing")
        return tools[1].open(game)
      end
      local items = {}
      for i, t in ipairs(tools) do
        items[i] = { label = labels[i], onSelect = function() t.open(game) end }
      end
      game.stack:push(Menu.new(game, items,
        { tx = BALLS_LIST_LEFT, ty = BALLS_LIST_TOP, noSound = true }))
    end
  end

  mod.hooks:wrap("ui.pc.items", function(next_, game, rows)
    local out = next_(game, rows)
    if type(out) ~= "table" then return out end
    if not wantsEntry("pc") then return out end
    local mine = {
      key = BALL_TOOL_KEY, label = "COLORS",
      open = function(liveGame) openColorEditor(liveGame or game) end,
    }
    for _, row in ipairs(out) do
      if row.id == EDITOR_PC_ROW then return out end
      if type(row.ballTools) == "table" then
        for _, t in ipairs(row.ballTools) do
          if type(t) == "table" and t.key == BALL_TOOL_KEY then return out end
        end
        -- Another ball tool got here first: join its row.
        table.insert(row.ballTools, mine)
        row.id, row.label, row.keepOpen = BALLS_ROW_ID, "BALLS", true
        row.onSelect = function(_menu, liveGame)
          openBallTools(liveGame or game, row)
        end
        return out
      end
    end
    local at = #out + 1
    for i, row in ipairs(out) do
      if row.id == "decoration" or row.cancel or row.id == "cancel" then
        at = i
        break
      end
    end
    -- keepOpen: Gen 1's Menu pops the PC menu before
    -- running a row unless the row says keepOpen (engine src/ui/Menu.lua:107-110
    -- at v0.4.8), so B from the editor fell through to the overworld.  Kept
    -- open, the PC list is under the (opaque) editor and B lands back on it,
    -- as the vanilla rows' openSub does.  Gen 2's PC menus ignore the field.
    -- Alone, the row opens through the shared opener too: one entry opens
    -- the editor directly, and if a later mod joins without replacing
    -- onSelect the list still appears.
    local row = editorRow(game)
    row.keepOpen = true
    row.ballTools = { mine }
    row.onSelect = function(_menu, liveGame)
      openBallTools(liveGame or game, row)
    end
    table.insert(out, at, row)
    return out
  end)

  -- The START menu alternative.  Same row shape as the PC's, and the same
  -- guard against inserting twice if the hook runs more than once.
  --
  -- Placed directly above QUIT, the way out (found by id or label below;
  -- the old "above the last row" guess broke once other mods appended).
  local gen3EditorRow                -- set by installGen3, Gen 3 boots only
  mod.hooks:wrap("ui.start_menu.items", function(next_, game, items)
    local out = next_(game, items)
    if type(out) ~= "table" then return out end
    -- Gen 3 has no ui.pc.items hook at all (it is raised only from Gen 1/2
    -- PCs), so START is the only door there whatever the option says.
    if gen3EditorRow then
      for _, row in ipairs(out) do
        if row.id == EDITOR_PC_ROW then return out end
      end
      -- Above EXIT, matched by its stable id rather than position: FireRed
      -- rows are { id, label } (src/ui/game3/start_menu.lua:101).
      local at = #out + 1
      for i, row in ipairs(out) do
        if row.id == "exit" then at = i break end
      end
      table.insert(out, at, gen3EditorRow())
      return out
    end
    if not wantsEntry("start") then return out end
    for _, row in ipairs(out) do
      if row.id == EDITOR_PC_ROW then return out end
    end
    -- Above QUIT, found by identity: "above the last
    -- row" put BALL COLORS below QUIT whenever another mod (MARKET, CREDITS)
    -- had appended first.  Gen 2's QUIT carries id "quit"
    -- (src/ui/gen2/StartMenu.lua:71); Gen 1's has no id, only the label
    -- Strings("QUIT") (src/ui/StartMenu.lua:171), matched from the END so a
    -- trainer named QUIT (the name row comes first) cannot be taken for it.
    local at
    for i = #out, 1, -1 do
      if out[i].id == "quit" then at = i break end
    end
    if not at then
      local okS, Strings = pcall(require, "src.core.Strings")
      local okQ, quitLabel = false, nil
      if okS then okQ, quitLabel = pcall(Strings, "QUIT") end
      if okQ and type(quitLabel) == "string" then
        for i = #out, 1, -1 do
          if out[i].id == nil and out[i].label == quitLabel then at = i break end
        end
      end
    end
    -- Gold/Silver/Crystal's START box is 10 tiles with labels from column 12,
    -- so 7 letters fit and "BALL COLORS" was cut to "BALL COL".
    -- the GSC START row is named COLORS
    -- (the PC row keeps BALL COLORS).  Gen 1's menu widens itself instead.
    local row = editorRow(game)
    if isGen2(game) then row.label = "COLORS" end
    table.insert(out, at or math.max(1, #out), row)
    return out
  end)

  -- Gen 2's bedroom item-PC menu predates generic onSelect rows. The storage
  -- PC and every Gen 1 PC already call them directly, so this narrow adapter
  -- is needed only when that module exists.
  local okItemPc, Gen2ItemPc = pcall(require, "src.ui.gen2.ItemPcMenu")
  if okItemPc and type(Gen2ItemPc) == "table"
     and type(Gen2ItemPc.choose) == "function" then
    Gen2ItemPc._pbcEditorOriginals = Gen2ItemPc._pbcEditorOriginals
      or { choose = Gen2ItemPc.choose }
    local vanillaItemPcChoose = Gen2ItemPc._pbcEditorOriginals.choose
    Gen2ItemPc.choose = function(menu, ...)
      local row = menu.entries and menu.entries[menu.index]
      if row and (row.id == EDITOR_PC_ROW or row.id == BALLS_ROW_ID)
         and type(row.onSelect) == "function" then
        row.onSelect(menu, menu.game)
        return
      end
      return vanillaItemPcChoose(menu, ...)
    end
  end

  -- ------------------------------------------------------------------
  -- GEN 3 (0.1.74): FireRed, LeafGreen, Ruby, Sapphire, Emerald.
  --
  -- Gen 3 already draws all twelve of its balls in full colour, straight
  -- from the ROM (src/core/game3/battle/ui.lua Ui.ballSheet: 192x48, one
  -- 16px column per ball, rows closed / opening / open).  So with nothing
  -- saved this mod leaves every battle exactly as it was, and adds two
  -- things:
  --   * the Pokemon Center heal machine, which vanilla draws as one red
  --     ball in every slot (pokecenter_heal.lua draw_balls), shows each
  --     party member's own ball colour;
  --   * BALL COLORS on the START menu recolours a ball's battle art.
  -- The recoloured art is rebuilt at runtime from the player's own
  -- extracted cache; no ROM-derived pixels ship in this repo.
  --
  -- None of the Gen 1/2 renderers below this block run on Gen 3: they wrap
  -- modules a FireRed boot never instantiates, and BattleState is a Gen3Compat
  -- facade there (src/mods/Gen3Compat.lua buildBattleState).
  -- ------------------------------------------------------------------
  local function installGen3()
    local Ui = require("src.core.game3.battle.ui")
    local BallOpen = require("src.core.game3.battle.ball_open")
    local Heal = require("src.core.game3.pokecenter_heal")
    local Stack = require("src.ui.game3.stack")

    local g3Failed = {}
    local function g3Fail(fmt, ...)
      local msg = "gen3: " .. string.format(fmt, ...)
      if g3Failed[msg] then return end
      g3Failed[msg] = true
      mod.log:warn("%s", msg)
      Runtime.reportError("pokeball_colors", msg)
    end

    local function sameRgb(a, b)
      return a and b and a[1] == b[1] and a[2] == b[2] and a[3] == b[3]
    end

    -- The shared dark grey every ball is outlined in.  OUTLINE in the editor.
    local OUTLINE = { 66, 66, 66 }

    -- Sheet columns in order (pokefirered/src/battle_anim_special.c:702, the
    -- table at ball_open.lua:8 maps item -> column).  Each ball's own colours
    -- are split into a BODY ramp and an ACCENT ramp, dark to light, read off
    -- the extracted FireRed and Emerald sheets (identical in both).  All five
    -- games share them: pret's pokeruby, pokeemerald and pokefirered carry
    -- byte-identical palettes for all twelve balls, and one extractor
    -- (src/import/gba/ball_open_extract.lua) bakes every game's sheet, so
    -- Ruby, Sapphire and LeafGreen expand to these same values (checked
    -- 2026-10-24; Ultra's PIXELS differ slightly between versions, which a
    -- by-colour remap does not care about).  `bodyRef`/`accentRef` is the
    -- shade a picked colour replaces; the others keep their lightness
    -- relative to it.  `center` is the colour the heal machine shows; nil
    -- means the machine's own cap colour, read from the game at draw time.
    -- Colours not listed (white, the light grey, the outline) belong to every
    -- ball and are left alone, except the outline, which is OUTLINE.
    local G3_BALLS = {
      { id = "POKE_BALL", item = 4,
        body = { {132,0,0}, {173,0,0}, {214,41,41} }, bodyRef = {132,0,0},
        accent = { {255,156,123} }, accentRef = {255,156,123},
        -- no `center`: the machine's own red, so a plain Poke Ball is
        -- untouched on every game whatever that red is
      },
      { id = "GREAT_BALL", item = 3,
        body = { {99,140,181}, {123,156,222}, {148,181,222}, {181,206,230} },
        bodyRef = {99,140,181},
        accent = { {189,41,90}, {222,66,115}, {255,99,140} },
        accentRef = {222,66,115}, center = {123,156,222} },
      { id = "SAFARI_BALL", item = 5,
        body = { {148,173,16}, {165,197,33}, {181,222,49}, {197,247,66} },
        bodyRef = {148,173,16},
        accent = { {206,107,41}, {230,165,99}, {255,222,156} },
        accentRef = {230,165,99}, center = {165,197,33} },
      { id = "ULTRA_BALL", item = 2,
        body = { {181,140,16}, {206,173,33}, {230,206,49}, {255,239,66} },
        bodyRef = {181,140,16},
        accent = { {25,25,25} }, accentRef = {25,25,25},
        center = {206,173,33} },
      { id = "MASTER_BALL", item = 1,
        body = { {115,16,156}, {140,41,173}, {165,66,189}, {189,90,206} },
        bodyRef = {115,16,156},
        accent = { {255,99,140}, {255,148,173}, {255,197,214} },
        accentRef = {255,99,140}, center = {140,41,173} },
      { id = "NET_BALL", item = 6,
        body = { {0,156,107}, {49,189,123} }, bodyRef = {0,156,107},
        accent = { {99,222,148}, {156,255,173} }, accentRef = {99,222,148},
        center = {49,189,123} },
      { id = "DIVE_BALL", item = 7,
        body = { {0,90,156}, {25,107,173}, {58,123,197}, {90,140,222},
                 {115,165,230} }, bodyRef = {90,140,222},
        accent = { {148,197,239}, {181,230,255} }, accentRef = {148,197,239},
        center = {58,123,197} },
      { id = "NEST_BALL", item = 8,
        body = { {0,99,0}, {49,148,16}, {99,197,33}, {156,255,58} },
        bodyRef = {0,99,0},
        accent = { {255,123,99}, {255,173,132}, {255,222,173} },
        accentRef = {255,173,132}, center = {49,148,16} },
      { id = "REPEAT_BALL", item = 9,
        body = { {222,99,0}, {230,132,33}, {239,165,66}, {255,197,99} },
        bodyRef = {222,99,0},
        accent = { {206,156,8}, {255,255,8} }, accentRef = {255,255,8},
        center = {230,132,33} },
      { id = "TIMER_BALL", item = 10,
        body = { {173,0,0}, {197,49,41}, {222,99,82} }, bodyRef = {173,0,0},
        accent = { {255,156,123} }, accentRef = {255,156,123},
        center = {197,49,41} },
      { id = "LUXURY_BALL", item = 11,
        body = { {25,25,25}, {49,49,41}, {90,90,82}, {132,132,123},
                 {181,173,165} }, bodyRef = {49,49,41},
        accent = { {181,74,25}, {230,74,25}, {255,156,8}, {255,189,58},
                   {255,222,107} }, accentRef = {255,156,8},
        center = {49,49,41} },
      { id = "PREMIER_BALL", item = 12,
        -- Premier is white all over in vanilla, so its BODY is the white
        -- and light grey of its own column -- the whole sphere.
        body = { {148,148,148}, {255,255,255} }, bodyRef = {255,255,255},
        accent = { {132,0,0}, {173,0,0}, {214,41,41}, {255,156,123} },
        accentRef = {214,41,41}, center = {255,255,255} },
    }
    local BY_ID = {}
    for col, b in ipairs(G3_BALLS) do
      b.col = col - 1
      BY_ID[b.id] = b
    end
    -- Editor order: the bag's, by item number (Master first), as Gen 1/2's
    -- list sorts by item index.
    local EDIT_ORDER = {}
    for _, b in ipairs(G3_BALLS) do EDIT_ORDER[#EDIT_ORDER + 1] = b end
    table.sort(EDIT_ORDER, function(a, b) return a.item < b.item end)

    -- TOO MANY BALLS' GEN 3 BALLS (0.1.84).  Too Many Balls draws their
    -- throw frames and Bag pictures itself; this mod gives them what it
    -- gives the twelve: colour where Gen 3 shows none (heal machine, party,
    -- battle-start row, PokeNav Condition) and a place in the designer.
    -- Shared with Too Many Balls: gen3ColorMap here, gen3BallArt there.
    -- Shades are every colour of Too Many Balls' art, split into a body and
    -- an accent family; `bodyRef` is the main colour of the Bag picture's
    -- top, and is also the colour these balls show in the heal machine and
    -- party screen.  Colours not listed (outline, white, greys, Dusk's black
    -- lines, Heal's blue band, Moon's gold crescent) are left alone.  `item`
    -- is Too Many Balls' fixed item number; the item NAME is the fallback
    -- (Schemas.lua:1468-1469 files a mod item under QUICK_BALL etc.).
    local G3_MOD_BALLS = {
      { id = "QUICK_BALL", item = 1108,
        body = { {99,140,181}, {123,156,222}, {148,181,222}, {181,206,230}, {222,233,244} },
        bodyRef = {148,181,222},
        accent = { {181,140,16}, {206,156,8}, {206,173,33}, {230,206,49}, {255,239,66},
                   {255,255,8}, {255,255,144} }, accentRef = {255,255,8} },
      { id = "DUSK_BALL", item = 1124,
        body = { {0,99,0}, {49,148,16}, {99,197,33}, {156,255,58} }, bodyRef = {99,197,33},
        accent = { {132,0,0}, {214,41,41}, {255,156,123} }, accentRef = {214,41,41} },
      { id = "HEAL_BALL", item = 1140,
        body = { {222,66,115}, {214,99,140}, {255,99,140}, {255,148,173}, {255,197,214},
                 {255,230,240} }, bodyRef = {255,197,214},
        accent = { {206,107,41}, {230,165,99}, {255,222,156}, {255,240,210} },
        accentRef = {255,222,156} },
      { id = "DREAM_BALL", item = 1156,
        body = { {206,66,115}, {222,66,115}, {255,99,140}, {255,148,173}, {255,197,214},
                 {255,230,240} }, bodyRef = {255,148,173},
        accent = { {115,16,156}, {140,41,173}, {165,66,189} }, accentRef = {165,66,189} },
      { id = "CHERISH_BALL", item = 1172,
        body = { {99,0,0}, {132,0,0}, {173,0,0}, {214,41,41} }, bodyRef = {214,41,41},
        accent = { {255,156,123} }, accentRef = {255,156,123} },
      { id = "MOON_BALL", item = 1188,
        body = { {90,140,222}, {99,140,181}, {123,156,222}, {148,181,222}, {181,206,230},
                 {222,233,244} }, bodyRef = {123,156,222},
        accent = { {49,49,41}, {90,90,82}, {132,132,123} }, accentRef = {132,132,123} },
      { id = "FAST_BALL", item = 1204,
        body = { {181,140,16}, {206,156,8}, {255,189,58}, {255,222,107}, {255,255,8},
                 {255,255,144} }, bodyRef = {255,255,8},
        accent = { {222,99,0}, {230,132,33}, {239,165,66}, {255,197,99} },
        accentRef = {239,165,66} },
    }
    local MOD_BY_ID = {}
    for _, b in ipairs(G3_MOD_BALLS) do
      b.mod, b.col, b.center = true, b.id, b.bodyRef   -- col: a cache key only, no sheet column
      MOD_BY_ID[b.id] = b
    end

    -- item number -> mod ball, built once the items exist (mods load first).
    local modByItem
    local function modBallForItem(item)
      local n = tonumber(item)
      if not n or n <= 12 then return nil end
      if not modByItem then
        modByItem = {}
        local okI, ItemsData = pcall(require, "src.core.game3.items_data")
        for _, b in ipairs(G3_MOD_BALLS) do
          modByItem[b.item] = b
          local ok, num = pcall(function()
            return okI and ItemsData and ItemsData.toNumericId and ItemsData.toNumericId(b.id)
          end)
          if ok and tonumber(num) and tonumber(num) > 12 then
            b.liveItem = tonumber(num)
            modByItem[b.liveItem] = b
          end
        end
      end
      return modByItem[n]
    end

    -- The mod balls present in this game (Too Many Balls loaded), in order.
    local function presentModBalls()
      local out = {}
      local okI, ItemsData = pcall(require, "src.core.game3.items_data")
      modBallForItem(13)                        -- builds the map
      for _, b in ipairs(G3_MOD_BALLS) do
        local ok, info = pcall(function()
          return okI and ItemsData and ItemsData.info and ItemsData.info(b.liveItem or b.item)
        end)
        if ok and info then out[#out + 1] = b end
      end
      return out
    end

    local function ballForItem(item)
      local m = modBallForItem(item)
      if m then return m end
      local col = BallOpen.ballIdForItem(item)
      return G3_BALLS[(tonumber(col) or 0) + 1]
    end

    local function lum(c)
      return (c[1] * 299 + c[2] * 587 + c[3] * 114) / 1000
    end
    local function clamp8(v)
      v = math.floor(v + 0.5)
      if v < 0 then return 0 elseif v > 255 then return 255 end
      return v
    end
    -- `src` re-expressed against picked colour `t`: darker than the
    -- reference scales t down, lighter blends t toward white.
    local function shade(src, ref, t)
      local ls, lr = lum(src), lum(ref)
      if ls <= lr then
        local k = lr > 0 and ls / lr or 0
        return { clamp8(t[1] * k), clamp8(t[2] * k), clamp8(t[3] * k) }
      end
      local k = lr < 255 and (ls - lr) / (255 - lr) or 0
      return { clamp8(t[1] + (255 - t[1]) * k),
               clamp8(t[2] + (255 - t[2]) * k),
               clamp8(t[3] + (255 - t[3]) * k) }
    end
    local function rgbKey(r, g, b) return r * 65536 + g * 256 + b end

    -- colour -> replacement for one ball, or nil when nothing changes.  A
    -- role left at its own reference colour is left ALONE rather than
    -- re-derived, so ORIGINAL is byte-identical vanilla.
    local function remapFor(ball, entry)
      if not (ball and entry) then return nil end
      local map, any = {}, false
      local function paint(list, ref, t)
        if type(t) ~= "table" or sameRgb(t, ref) then return end
        for _, s in ipairs(list) do
          map[rgbKey(s[1], s[2], s[3])] = shade(s, ref, t)
        end
        any = true
      end
      paint(ball.body, ball.bodyRef, entry.body)
      paint(ball.accent, ball.accentRef, entry.accent)
      local third = entry.outline or entry.line or entry.third
      if type(third) == "table" and not sameRgb(third, OUTLINE) then
        map[rgbKey(OUTLINE[1], OUTLINE[2], OUTLINE[3])] = rgbCopy(third)
        any = true
      end
      return any and map or nil
    end

    -- The player's extracted sheet, read the way Ui.ballSheet reads it
    -- (battle/ui.lua:2709).
    local sheetBytes, sheetW, sheetH
    local function readSheet()
      if sheetBytes ~= nil then return sheetBytes or nil end
      sheetBytes = false
      local d = BallOpen.data()
      if not (d and d.ballSheet and d.ballSheetW and d.ballSheetH) then
        g3Fail("no ball sheet in the ball_open manifest; re-import the ROM")
        return nil
      end
      -- The engine's own cache root, never a copy of it: modkit refuses a
      -- mod that names the generated tree (MK301).
      local okE, Extract = pcall(require, "src.import.gba.extract_island1")
      if not (okE and Extract and Extract.CACHE_ROOT) then
        g3Fail("no GBA cache root (extract_island1.CACHE_ROOT)")
        return nil
      end
      local root = Extract.CACHE_ROOT .. "/" .. BallOpen.CACHE_SUB
      local okD, Dataset = pcall(require, "src.core.game3.dataset")
      local cache = okD and Dataset and Dataset.cache and Dataset.cache()
      local rgba = cache and cache.read and cache:read(root .. "/" .. d.ballSheet)
      if type(rgba) ~= "string" or #rgba < d.ballSheetW * d.ballSheetH * 4 then
        g3Fail("ball sheet %s unreadable", tostring(d.ballSheet))
        return nil
      end
      sheetBytes, sheetW, sheetH = rgba, d.ballSheetW, d.ballSheetH
      return sheetBytes
    end

    -- Recolour columns [x0, x0+w) of the sheet; maps[col] = remap or nil.
    local function bakeImage(x0, w, maps)
      local src = readSheet()
      if not src then return nil end
      local out, n = {}, 0
      for y = 0, sheetH - 1 do
        for x = x0, x0 + w - 1 do
          local o = (y * sheetW + x) * 4
          local r, g, b, a = src:byte(o + 1, o + 4)
          local map = maps[math.floor(x / 16)]
          local c = a > 0 and map and map[rgbKey(r, g, b)]
          if c then r, g, b = c[1], c[2], c[3] end
          n = n + 1
          out[n] = string.char(r, g, b, a)
        end
      end
      local okI, data = pcall(love.image.newImageData, w, sheetH, "rgba8",
        table.concat(out))
      if not okI then
        g3Fail("ball art: %s", tostring(data))
        return nil
      end
      local img = love.graphics.newImage(data)
      img:setFilter("nearest", "nearest")
      return img
    end

    local function savedFor(ball)
      return mod.options:get("enabled") and savedEntry(ball.id) or nil
    end

    -- gen3ColorMap (shared with Too Many Balls).  Too Many Balls bakes its throw frames and Bag picture through
    -- `fn`, re-baking only when `key` changes.  nil = nothing saved, or the
    -- mod is off: draw the art as it is.  The Bag picture's outline is
    -- (49,49,49) where the throw's is (66,66,66), so a saved outline maps both.
    local ICON_OUTLINE_RGB = { 49, 49, 49 }
    local colorMaps = {}                      -- id -> { from = entry, fn, key }
    mod.exports.gen3ColorMap = function(ballId)
      local ball = MOD_BY_ID[ballId]
      local e = ball and savedFor(ball)
      if not e then return nil end
      local hit = colorMaps[ballId]
      if hit and hit.from == e then return hit.fn, hit.key end
      local map = remapFor(ball, e) or {}
      local third = e.outline or e.line
      if type(third) == "table" and not sameRgb(third, OUTLINE) then
        map[rgbKey(ICON_OUTLINE_RGB[1], ICON_OUTLINE_RGB[2], ICON_OUTLINE_RGB[3])] = rgbCopy(third)
      end
      if next(map) == nil then
        colorMaps[ballId] = { from = e }
        return nil
      end
      local function rgbText(c)
        return type(c) == "table" and string.format("%d.%d.%d", c[1], c[2], c[3]) or "-"
      end
      local key = string.format("%s/%s/%s", rgbText(e.body), rgbText(e.accent), rgbText(third))
      local fn = function(r, g, b)
        local c = map[rgbKey(r, g, b)]
        if c then return c[1], c[2], c[3] end
        return r, g, b
      end
      colorMaps[ballId] = { from = e, fn = fn, key = key }
      return fn, key
    end

    -- BATTLE: Ui.ballQuad reads Ui.ballSheet() on every draw (ui.lua:2735),
    -- so swapping the image it returns recolours the throw, the shakes, the
    -- send-out and the resting ball at once.  Same 192x48 size, so the
    -- engine's cached quads stay valid.  Rebuilt only when a saved entry
    -- changes: savedEntry hands back the same table until invalidated.
    local bakedSheet, bakedFrom = nil, {}
    local function currentSheet()
      local changed, anySaved = false, false
      for _, b in ipairs(G3_BALLS) do
        local e = savedFor(b)
        if e then anySaved = true end
        if bakedFrom[b.col] ~= (e or false) then changed = true end
      end
      if not anySaved then return nil end
      if bakedSheet and not changed then return bakedSheet end
      local maps = {}
      for _, b in ipairs(G3_BALLS) do
        local e = savedFor(b)
        bakedFrom[b.col] = e or false
        maps[b.col] = remapFor(b, e)
      end
      readSheet()
      bakedSheet = sheetW and bakeImage(0, sheetW, maps) or nil
      return bakedSheet
    end

    Ui._pbcOriginals = Ui._pbcOriginals or { ballSheet = Ui.ballSheet }
    local vanillaBallSheet = Ui._pbcOriginals.ballSheet
    Ui.ballSheet = function(...)
      local img = currentSheet()
      if img then return img end
      return vanillaBallSheet(...)
    end

    -- CENTER.  draw_balls (pokecenter_heal.lua:466) draws one image in every
    -- slot.  The wrap lets the engine load its art and claim the frame with
    -- an empty slot list, then draws each slot itself from the same 8x8
    -- indexed ball with slots 5/6/7 (the red cap) recoloured, and the same
    -- glow pret runs over the palette while the machine flashes.
    local STATE_FLASH_A, STATE_FLASH_B, STATE_DUMMY = 2, 3, 5 -- pokecenter_heal.lua:42
    local GLOW_K = { 16, 12, 8, 0 }           -- pokefirered/src/field_effect.c:900
    local GLOW_INDICES = { 8, 6, 2, 5, 3 }    -- pokefirered/src/field_effect.c:949
    local GLOW_LEAD = { 3, 2, 1, 0, 0 }
    local function multiplyInverted(c8, k)    -- field_effect.c:640, as pokecenter_heal.lua:171
      local c5 = math.floor(c8 * 31 / 255 + 0.5)
      c5 = c5 + math.floor(((31 - c5) * k) / 16)
      if c5 > 31 then c5 = 31 end
      return math.floor(c5 * 255 / 31 + 0.5)
    end

    local function centerColor(ball, machineRed)
      local center = ball.center or machineRed
      local e = savedFor(ball)
      if e and type(e.body) == "table" and not sameRgb(e.body, ball.bodyRef) then
        return shade(center, ball.bodyRef, e.body)
      end
      return center
    end

    local healImgs = {}                       -- col -> { color, [key] = Image }
    local function healImage(ball, fx, plain)
      local idx, pal = Heal._ballIdx, Heal._ballPal
      if not (idx and pal and pal[6]) then return nil end
      local color = plain and pal[6] or centerColor(ball, pal[6])
      local slotKey = plain and "egg" or ball.col
      local slot = healImgs[slotKey]
      if not (slot and sameRgb(slot.color, color)) then
        slot = { color = color }
        healImgs[slotKey] = slot
      end
      local glowing = fx.state == STATE_FLASH_A or fx.state == STATE_FLASH_B
      local rolling = fx.state == STATE_FLASH_A
      local counter = (fx.counter or 0) % 4
      local key = glowing and ((rolling and "a" or "b") .. counter) or "n"
      if slot[key] then return slot[key] end

      local base = {}
      for i = 0, 15 do base[i] = pal[i] or { 0, 0, 0 } end
      if not sameRgb(color, pal[6]) then
        for _, i in ipairs({ 5, 6, 7 }) do base[i] = shade(pal[i], pal[6], color) end
      end
      local phases = {}
      if glowing then
        for i = 1, #GLOW_INDICES do
          phases[GLOW_INDICES[i]] = (counter + (rolling and GLOW_LEAD[i] or 0)) % 4
        end
      end
      local data = love.image.newImageData(8, 8)
      data:mapPixel(function(x, y)
        local v = idx[y * 8 + x + 1] or 0
        if v == 0 then return 0, 0, 0, 0 end
        local c = base[v]
        local p = phases[v]
        if p then
          local k = GLOW_K[p + 1] or 0
          c = { multiplyInverted(c[1], k), multiplyInverted(c[2], k), c[3] }
        end
        return c[1] / 255, c[2] / 255, c[3] / 255, 1
      end)
      local img = love.graphics.newImage(data)
      img:setFilter("nearest", "nearest")
      slot[key] = img
      return img
    end

    -- require, never package.loaded: a mod's `package` is the sandbox's
    -- stand-in (engine/src/mods/LegacyCompat.lua:835-892) and its `loaded` is
    -- always empty, so before 0.1.81 this found no party and every heal
    -- machine slot drew as a Poke Ball (found in a 0.1.80 code review).
    local function liveParty()
      local okR, R = pcall(require, "src.core.game3.runtime")
      local s = okR and type(R) == "table" and R.getSession and R.getSession()
      if not s then
        local okF, F = pcall(require, "src.core.game3.field")
        s = okF and type(F) == "table" and F._session
      end
      return s and type(s.party) == "table" and s.party or nil
    end

    local okPkHeal, PokemonHeal = pcall(require, "src.core.game3.pokemon")
    Heal._pbcOriginals = Heal._pbcOriginals or { drawBalls = Heal.drawBalls }
    local vanillaDrawBalls = Heal._pbcOriginals.drawBalls
    Heal.drawBalls = function(camX, camY, ...)
      local fx = Heal._fx
      if not (fx and type(fx.balls) == "table" and mod.options:get("enabled")
              and mod.options:get("center_balls")) then
        return vanillaDrawBalls(camX, camY, ...)
      end
      local balls = fx.balls
      fx.balls = {}
      local ok, err = pcall(vanillaDrawBalls, camX, camY, ...)
      fx.balls = balls
      if not ok then
        g3Fail("heal machine: %s", tostring(err))
        return
      end
      if fx.state >= STATE_DUMMY then return end
      local party = liveParty() or {}
      love.graphics.setColor(1, 1, 1, 1)
      for i, b in ipairs(balls) do
        local mon = party[i]
        local isEgg = type(mon) == "table" and okPkHeal and PokemonHeal
          and PokemonHeal.isEgg and PokemonHeal.isEgg(mon)
        local ball = ballForItem((not isEgg and mon and (mon.pokeball or mon.ball)) or 4)
        local img = ball and healImage(ball, fx, isEgg)
        if img then love.graphics.draw(img, b.x, b.y) end
      end
    end

    -- FOUR MORE PLACES (0.1.80): the Bag ball picture, the party screen
    -- balls, the battle-start ball row and the PokeNav Condition balls.
    -- Each recolours the game's OWN art by
    -- colour, read from the engine's cache like the throw sheet above, and
    -- every wrap falls back to the engine's draw.  The bag picture follows the
    -- player's saved colours only; the other three are a plain Poke Ball whose
    -- only coloured part is the top, so they show each Pokemon's own ball by
    -- its body colour (the heal machine's colour, `centerColor`).  Colours
    -- below were read off the FireRed and Emerald caches (identical except
    -- the battle-row highlight), engine v0.4.9, 2026-12-05.
    do
      local function enabled() return mod.options:get("enabled") end
      local okPk, Pokemon = pcall(require, "src.core.game3.pokemon")
      local BY_ITEM = {}
      for _, b in ipairs(G3_BALLS) do BY_ITEM[b.item] = b end

      -- Engine cache bytes, by the routes bag_chrome.lua read_bytes and
      -- scene_kit.lua Kit.rgbaImage use.
      local function cacheBytes(rel)
        local okD, Dataset = pcall(require, "src.core.game3.dataset")
        local cache = okD and Dataset and Dataset.cache and Dataset.cache()
        local d = cache and cache.read and cache:read(rel)
        if type(d) == "string" and #d > 0 then return d end
        local okC, CacheFs = pcall(require, "src.import.CacheFs")
        if okC and CacheFs then
          d = CacheFs.read and CacheFs.read(rel)
          if type(d) == "string" and #d > 0 then return d end
          d = CacheFs.readActive and CacheFs.readActive(rel)
          if type(d) == "string" and #d > 0 then return d end
        end
        return nil
      end
      -- The engine's own root, never a literal copy: modkit refuses a mod
      -- that names the generated tree (MK301).
      local function cacheRoot()
        local okE, Extract = pcall(require, "src.import.gba.extract_island1")
        return okE and Extract and Extract.CACHE_ROOT or nil
      end

      -- Rectangle (x0, y0, w, h) of an RGBA byte sheet `sw` wide, recoloured.
      local function bakeBytes(src, sw, x0, y0, w, h, map)
        if type(src) ~= "string" or #src < ((y0 + h - 1) * sw + x0 + w) * 4 then
          return nil
        end
        local out, n = {}, 0
        for y = y0, y0 + h - 1 do
          for x = x0, x0 + w - 1 do
            local o = (y * sw + x) * 4
            local r, g, b, a = src:byte(o + 1, o + 4)
            local c = a > 0 and map[rgbKey(r, g, b)]
            if c then r, g, b = c[1], c[2], c[3] end
            n = n + 1
            out[n] = string.char(r, g, b, a)
          end
        end
        local okI, data = pcall(love.image.newImageData, w, h, "rgba8",
          table.concat(out))
        if not okI then
          g3Fail("ball art: %s", tostring(data))
          return nil
        end
        local img = love.graphics.newImage(data)
        img:setFilter("nearest", "nearest")
        return img
      end

      -- The Pokemon's own ball, or nil to draw the game's.  Eggs stay vanilla.
      local function monBall(mon)
        if not (enabled() and type(mon) == "table") then return nil end
        if okPk and Pokemon and Pokemon.isEgg and Pokemon.isEgg(mon) then return nil end
        return ballForItem(mon.pokeball or mon.ball or 4)
      end

      -- Red-topped art: `top` are its red shades, `ref` the main one.  Each
      -- becomes the ball's body colour at the same relative lightness.  A
      -- Poke Ball at its own red keeps the game's art untouched.
      local POKE_MAIN = { 173, 0, 0 }         -- POKE_BALL body[2], the throw's red
      local function topImage(art, ball, cache, build)
        local t = centerColor(ball, POKE_MAIN)
        if ball.id == "POKE_BALL" and sameRgb(t, POKE_MAIN) then return nil end
        -- One image per ball, replaced when its colour changes, so the cache
        -- never holds more than the twelve balls (0.1.80 review).
        local key = rgbKey(t[1], t[2], t[3])
        local hit = cache[ball.col]
        if hit and hit.key == key then return hit.img or nil end
        local map = {}
        for _, s in ipairs(art.top) do
          map[rgbKey(s[1], s[2], s[3])] = shade(s, art.ref, t)
        end
        local img = build(map)
        cache[ball.col] = { key = key, img = img or false }
        return img
      end

      -- BAG PICTURE.  Item icons have their own palettes (not the throw
      -- sheet's), so each ball's icon shades are listed by role.  FireRed
      -- and Emerald carry identical icons (checked 2026-12-05).
      local ICON = {
        [1] = { body = { {181,58,247}, {115,49,206}, {107,49,197}, {206,66,255} },
                bodyRef = {181,58,247},
                accent = { {230,33,197}, {181,0,148}, {255,197,255} },
                accentRef = {230,33,197} },                              -- Master
        [2] = { body = { {255,214,58}, {214,173,16}, {255,247,90} }, bodyRef = {255,214,58},
                accent = { {115,132,148}, {82,99,107}, {58,74,90}, {165,181,197} },
                accentRef = {115,132,148} },                             -- Ultra
        [3] = { body = { {58,148,255}, {49,82,214}, {49,66,148}, {58,214,255} },
                bodyRef = {58,148,255},
                accent = { {189,49,49}, {247,74,74}, {255,173,173} },
                accentRef = {189,49,49} },                               -- Great
        [4] = { body = { {255,148,58}, {222,90,58}, {156,74,58} }, bodyRef = {255,148,58},
                accent = { {255,214,58} }, accentRef = {255,214,58} },  -- Poke
        [5] = { body = { {197,181,58}, {222,214,123}, {156,181,82}, {115,99,0},
                         {99,123,25}, {74,99,0} }, bodyRef = {197,181,58},
                accent = { {74,148,99}, {16,90,49}, {107,181,140} },
                accentRef = {74,148,99} },                               -- Safari
        [6] = { body = { {74,181,197}, {74,123,140}, {74,107,123} }, bodyRef = {74,181,197},
                accent = { {58,230,239} }, accentRef = {58,230,239} },  -- Net
        [7] = { body = { {90,165,255}, {41,115,214}, {140,206,255} }, bodyRef = {90,165,255},
                accent = { {148,239,247} }, accentRef = {148,239,247} }, -- Dive
        [8] = { body = { {123,197,58}, {99,148,66}, {82,123,58}, {181,247,58} },
                bodyRef = {123,197,58},
                accent = { {230,230,132}, {173,173,74}, {247,247,156} },
                accentRef = {230,230,132} },                             -- Nest
        [9] = { body = { {255,148,58}, {222,90,58}, {156,74,58} }, bodyRef = {255,148,58},
                accent = { {247,239,58}, {222,206,58}, {255,214,58}, {247,247,140},
                           {181,165,58} }, accentRef = {247,239,58} },   -- Repeat
        [10] = { body = { {222,90,58}, {156,74,58}, {255,148,58} }, bodyRef = {222,90,58},
                 accent = { {255,214,58} }, accentRef = {255,214,58} }, -- Timer
        [11] = { body = { {123,123,132} }, bodyRef = {123,123,132},
                 accent = { {214,156,49}, {255,239,82}, {230,181,107}, {255,255,148},
                            {255,214,58}, {255,148,58}, {222,90,58}, {181,82,58},
                            {156,74,58} }, accentRef = {214,156,49} },  -- Luxury
        [12] = { body = { {255,255,255}, {222,206,247}, {165,165,197} },
                 bodyRef = {255,255,255},
                 accent = { {156,74,58}, {222,90,58} }, accentRef = {156,74,58} }, -- Premier
      }
      local ICON_OUTLINE = rgbKey(49, 49, 49)

      local function iconMap(ball)
        local roles = ICON[ball.item]
        local e = roles and savedFor(ball)
        if not e then return nil end
        local map, any = {}, false
        local function paint(list, ref, t)
          for _, s in ipairs(list) do map[rgbKey(s[1], s[2], s[3])] = shade(s, ref, t) end
          any = true
        end
        if type(e.body) == "table" and not sameRgb(e.body, ball.bodyRef) then
          paint(roles.body, roles.bodyRef, centerColor(ball, POKE_MAIN))
        end
        if type(e.accent) == "table" and not sameRgb(e.accent, ball.accentRef) then
          paint(roles.accent, roles.accentRef, e.accent)
        end
        local third = e.outline or e.line
        if type(third) == "table" and not sameRgb(third, OUTLINE) then
          map[ICON_OUTLINE] = rgbCopy(third)
          any = true
        end
        return any and map or nil, e
      end

      -- itemId -> ball, or nil.  Item numbers are shared by all five games.
      local function ballItem(itemId)
        local okI, ItemsData = pcall(require, "src.core.game3.items_data")
        local id = okI and ItemsData and ItemsData.toNumericId
                   and ItemsData.toNumericId(itemId) or tonumber(itemId)
        return id and BY_ITEM[id]
      end

      local iconImgs = {}                     -- item -> { from = entry, img }
      local function iconFor(ball, bytesFn, sw, x0, y0)
        -- savedFor hands back the same table until the colours change, so a
        -- hit skips the map build (drawn every frame the ball is highlighted).
        local slot = iconImgs[ball.item]
        local cur = ICON[ball.item] and savedFor(ball) or nil
        if slot and slot.from == cur then return slot.img or nil end
        local map, e = iconMap(ball)
        if not map then
          iconImgs[ball.item] = { from = cur, img = false }
          return nil
        end
        local img = bakeBytes(bytesFn(), sw, x0, y0, 24, 24, map)
        iconImgs[ball.item] = { from = e, img = img or false }
        return img
      end

      -- FireRed / LeafGreen: one 24x24 file per item (bag_chrome.lua:381).
      -- iconImage feeds the bag, the item PC, the shop and the Berry Pouch.
      local okFB, FrBag = pcall(require, "src.ui.game3.bag_chrome")
      if okFB and type(FrBag) == "table" and FrBag.iconImage then
        FrBag._pbcOriginals = FrBag._pbcOriginals or { iconImage = FrBag.iconImage }
        local vanillaIconImage = FrBag._pbcOriginals.iconImage
        FrBag.iconImage = function(itemId, ...)
          local ok, img = pcall(function()
            local ball = ballItem(itemId)
            if not ball then return nil end
            local okX, BCE = pcall(require, "src.import.gba.bag_chrome_extract")
            local sub = okX and BCE and BCE.CACHE_SUB or "items/bag"
            local root = cacheRoot()
            if not root then return nil end
            return iconFor(ball, function()
              return cacheBytes(string.format("%s/%s/icons/%d.rgba", root, sub, ball.item))
            end, 24, 0, 0)
          end)
          if ok and img then return img end
          if not ok then g3Fail("bag picture: %s", tostring(img)) end
          return vanillaIconImage(itemId, ...)
        end
      end

      -- Ruby / Sapphire / Emerald: one 24-wide sheet, row = item number
      -- (rse/bag_chrome.lua:63).  Feeds the bag, the item PC and the shop.
      local okRB, RseBag = pcall(require, "src.ui.game3.rse.bag_chrome")
      if okRB and type(RseBag) == "table" and RseBag.drawItemIcon then
        RseBag._pbcOriginals = RseBag._pbcOriginals or { drawItemIcon = RseBag.drawItemIcon }
        local vanillaDrawItemIcon = RseBag._pbcOriginals.drawItemIcon
        local rseSheet                        -- bytes, or false once missing
        RseBag.drawItemIcon = function(index, x, y, rotation, ox, oy, ...)
          local ok, img = pcall(function()
            local ball = BY_ITEM[tonumber(index) or -1]
            if not ball then return nil end
            local m = RseBag.manifest and RseBag.manifest()
            local icons = m and m.icons
            if not (icons and icons.rgba and icons.w == 24) then return nil end
            return iconFor(ball, function()
              if rseSheet == nil then rseSheet = cacheBytes(icons.rgba) or false end
              return rseSheet or nil
            end, icons.w, 0, ball.item * 24)
          end)
          if ok and img then
            love.graphics.setColor(1, 1, 1, 1)
            love.graphics.draw(img, x, y, rotation or 0, 1, 1, ox or 0, oy or 0)
            return
          end
          if not ok then g3Fail("bag picture: %s", tostring(img)) end
          return vanillaDrawItemIcon(index, x, y, rotation, ox, oy, ...)
        end
      end

      -- PARTY SCREEN.  Every slot's ball is one OAM sprite sharing the
      -- engine's 32x64 sheet (party_menu.lua:963, set by sync_all_oam each
      -- frame).  drawSlot runs after that sync and before the sprites flush
      -- (party_menu.lua:3110-3121), so its wrap gives each sprite a sheet in
      -- that Pokemon's ball colour.  Ruby/Sapphire draw no party balls.
      local PARTY_ART = { ref = {181,66,0},
                          top = { {181,66,0}, {197,82,0}, {247,181,123} } }
      local okPC, PartyChrome = pcall(require, "src.ui.game3.party_chrome")
      local okO, Oam = pcall(require, "src.core.game3.oam")
      if okPC and type(PartyChrome) == "table" and PartyChrome.drawSlot and okO and Oam then
        local partyImgs, partyBytes = {}, nil
        local function partyImage(ball, entry)
          return topImage(PARTY_ART, ball, partyImgs, function(map)
            if partyBytes == nil then
              local root = cacheRoot()
              partyBytes = root and cacheBytes(root .. "/pokemon/party/status_balls.rgba") or false
            end
            local h = (entry.frameH or entry.h or 32) * (entry.frameCount or 2)
            return partyBytes and bakeBytes(partyBytes, entry.w or 32, 0, 0, entry.w or 32, h, map)
          end)
        end
        local function recolourParty()
          if PartyChrome._nativeDelegate then return end
          -- require (see liveParty): package.loaded is empty in the sandbox.
          local okPM, PM = pcall(require, "src.ui.game3.party_menu")
          if not (okPM and type(PM) == "table") then return end
          local oam, party = PM._oam, PM._party
          if not (oam and party) then return end
          local entry = PartyChrome.ballEntry()
          if not (entry and entry.image) then return end
          for i, slot in pairs(oam) do
            local s = slot.ball and Oam.get(slot.ball)
            if s then
              local ball = monBall(party[i])
              local img = ball and partyImage(ball, entry) or entry.image
              if s.image ~= img then Oam.setImage(slot.ball, img, s.quad) end
            end
          end
        end
        PartyChrome._pbcOriginals = PartyChrome._pbcOriginals or { drawSlot = PartyChrome.drawSlot }
        local vanillaDrawSlot = PartyChrome._pbcOriginals.drawSlot
        PartyChrome.drawSlot = function(...)
          vanillaDrawSlot(...)
          local ok, err = pcall(recolourParty)
          if not ok then g3Fail("party balls: %s", tostring(err)) end
        end
      end

      -- BATTLE-START ROW.  drawPartyBar draws slot i of the player's row
      -- from st.playerParty[i] (intro_seq.lua:371/555) through
      -- BattleChrome.drawPartyBall, looked up per call; the wrap swaps that
      -- for the call, as the Gen 2 ball row does.  Only "ok" balls are
      -- coloured: status, fainted and empty keep the game's grey circles.
      local BATTLE_ART = { ref = {222,107,90},
                           top = { {222,107,90}, {255,181,66}, {247,148,115} } }
      local okBC, BattleChrome = pcall(require, "src.ui.game3.battle_chrome")
      if okBC and type(BattleChrome) == "table" and BattleChrome.drawPartyBar then
        local battleImgs = {}
        local function battleImage(ball)
          return topImage(BATTLE_ART, ball, battleImgs, function(map)
            -- tile 66 (battle_chrome.lua:797) of the 320x24 sheet
            return bakeBytes(BattleChrome._elementsRaw, 320, (66 % 40) * 8,
              math.floor(66 / 40) * 8, 8, 8, map)
          end)
        end
        BattleChrome._pbcOriginals = BattleChrome._pbcOriginals
          or { drawPartyBar = BattleChrome.drawPartyBar }
        local vanillaPartyBar = BattleChrome._pbcOriginals.drawPartyBar
        BattleChrome.drawPartyBar = function(x, y, balls, ox, isOpponent, opts, ...)
          if isOpponent or not enabled() then
            return vanillaPartyBar(x, y, balls, ox, isOpponent, opts, ...)
          end
          local st = Ui._st
          local party = st and (st.playerParty or (st.player and { st.player.mon }))
          if type(party) ~= "table" then
            return vanillaPartyBar(x, y, balls, ox, isOpponent, opts, ...)
          end
          local hidden = type(opts) == "table" and opts.ballHidden or {}
          local order = {}
          for i = 1, 6 do if not hidden[i] then order[#order + 1] = i end end
          local k = 0
          local inner = BattleChrome.drawPartyBall
          BattleChrome.drawPartyBall = function(bx, by, kind, alpha, ...)
            k = k + 1
            local i = order[k]
            local ball = (kind or "ok") == "ok" and i and monBall(party[i])
            local img = ball and battleImage(ball)
            if not img then return inner(bx, by, kind, alpha, ...) end
            love.graphics.setColor(1, 1, 1, alpha or 1)
            love.graphics.draw(img, bx, by)
            love.graphics.setColor(1, 1, 1, 1)
          end
          local ok, err = pcall(vanillaPartyBar, x, y, balls, ox, isOpponent, opts, ...)
          BattleChrome.drawPartyBall = inner
          if not ok then g3Fail("battle ball row: %s", tostring(err)) end
        end
      end

      -- POKENAV CONDITION (Emerald).  drawBalls draws list row i's ball at
      -- y = i*20 from one 16x32 sheet, frame 0 lit and frame 1 pale
      -- (rse/pokenav/condition.lua:468); the wrap swaps Gfx.drawImage for
      -- the call and draws that row's Pokemon's ball instead.
      local COND_ART = { ref = {255,123,90},
                         top = { {255,123,90}, {247,115,82}, {255,197,140}, {247,189,132} } }
      local okCS, Cond = pcall(require, "src.ui.game3.rse.pokenav.condition")
      local okG, Gfx = pcall(require, "src.ui.game3.rse.pokenav.gfx")
      if okCS and type(Cond) == "table" and Cond.drawBalls and okG and type(Gfx) == "table" then
        local condImgs, condBytes, condW, condH = {}, nil, 0, 0
        local function condImage(ball, path)
          return topImage(COND_ART, ball, condImgs, function(map)
            if condBytes == nil then
              condBytes = false
              local okA, id = pcall(Assets.imageData, path)
              if not (okA and id) then okA, id = pcall(love.image.newImageData, path) end
              if okA and id then
                condBytes, condW, condH = id:getString(), id:getWidth(), id:getHeight()
              end
            end
            return condBytes and bakeBytes(condBytes, condW, 0, 0, condW, condH, map)
          end)
        end
        Cond._pbcOriginals = Cond._pbcOriginals or { drawBalls = Cond.drawBalls }
        local vanillaCondBalls = Cond._pbcOriginals.drawBalls
        Cond.drawBalls = function(self, ...)
          local sp = enabled() and type(self) == "table" and self.man and self.man.sprites
          local ballsPath = sp and sp.balls and sp.balls.png
          if not ballsPath then return vanillaCondBalls(self, ...) end
          local inner = Gfx.drawImage
          Gfx.drawImage = function(entry, qx, qy, w, h, dx, dy, alpha, ...)
            if entry == ballsPath then
              local okM, mon = pcall(self.mon, self, math.floor((dy or 0) / 20))
              local ball = okM and monBall(mon)
              local img = ball and condImage(ball, ballsPath)
              if img then
                Gfx.tint(alpha)
                love.graphics.draw(img, Gfx.quad(img, qx, qy, w, h), dx, dy)
                love.graphics.setColor(1, 1, 1, 1)
                return
              end
            end
            return inner(entry, qx, qy, w, h, dx, dy, alpha, ...)
          end
          local ok, err = pcall(vanillaCondBalls, self, ...)
          Gfx.drawImage = inner
          if not ok then g3Fail("condition balls: %s", tostring(err)) end
        end
      end
    end

    -- EDITOR.  A layer on the FireRed UI stack (src/ui/game3/stack.lua):
    -- the HUD hands it input (hud.lua update_top_menu) and the UI pass draws
    -- it (ui_pass.lua), both as plain module calls.  Same flow as Gen 1/2's
    -- editor -- list, then PRESET / BODY / ACCENT / OUTLINE / RESTORE /
    -- DONE, then RGB -- with no STYLE row: Gen 3's third colour is only
    -- ever the outline.
    local LAYER = "pokeball_colors_editor"
    local VISIBLE = 9
    local EDIT_ROWS = { "PRESET", "BODY", "ACCENT", "OUTLINE", "RESTORE", "DONE" }
    local PART = { BODY = "body", ACCENT = "accent", OUTLINE = "third" }
    local Editor = { isMenu = true }
    local ed

    local function se(id)
      pcall(function()
        require("src.core.game3.audio").playSe(
          require("src.core.game3.se_ids").resolve(id))
      end)
    end

    local function originalOf(ball)
      return { body = rgbCopy(ball.bodyRef), accent = rgbCopy(ball.accentRef),
               third = rgbCopy(OUTLINE) }
    end

    local function presetsFor(ball)
      local rows = BALL_PRESETS[ball.id] or TMB_PRESETS[ball.id]
      local list = {}
      if rows then
        for i, row in ipairs(rows) do
          list[i] = { name = row[1], body = row[2], accent = row[3], third = row[4] }
        end
      else
        for i, g in ipairs(GENERIC_PRESETS) do list[i] = g end
      end
      for _, p in ipairs(MOD_PRESETS[ball.id] or {}) do list[#list + 1] = p end
      -- These colourways were written for the Game Boy, where a black third
      -- colour is simply "the normal rim".  Gen 3's normal rim is OUTLINE,
      -- so black keeps the ball's own outline instead of drawing a heavier
      -- one (seen on the first Lua render, 2026-10-24).
      local out = {}
      for i, p in ipairs(list) do
        out[i] = { name = p.name, body = p.body, accent = p.accent,
                   third = sameRgb(p.third, BLACK) and rgbCopy(OUTLINE) or p.third }
      end
      local own = originalOf(ball)
      own.name = "ORIGINAL"
      out[#out + 1] = own
      return out
    end

    local function workingFor(ball)
      local e = savedEntry(ball.id)
      if not e then return originalOf(ball) end
      return { body = rgbCopy(e.body), accent = rgbCopy(e.accent),
               third = rgbCopy(e.outline or e.line or OUTLINE) }
    end

    local function matching(w, list)
      for i, p in ipairs(list) do
        if sameRgb(p.body, w.body) and sameRgb(p.accent, w.accent)
           and sameRgb(p.third, w.third) then
          return i
        end
      end
      return 0
    end

    local function persist()
      saveEntry(ed.ball.id, { body = ed.w.body, accent = ed.w.accent,
                              outline = ed.w.third }, "outline")
      ed.preview = nil
    end

    local function nameOf(ball)
      local ok, D = pcall(require, "src.core.game3.items_data")
      local name = ok and D and D.displayName and D.displayName(ball.liveItem or ball.item)
      return type(name) == "string" and name ~= "" and name
        or (ball.id:gsub("_", " "))
    end

    -- A Too Many Balls ball's preview: its own throw frames, unrecoloured,
    -- from kanto_balls.exports.gen3BallArt (same contract), recoloured here.
    -- nil when Too Many Balls has no art to give (an older build).
    local function modPreview(ball, w)
      local tmb = mod.find("kanto_balls")
      local artFn = tmb and tmb.exports and tmb.exports.gen3BallArt
      if type(artFn) ~= "function" then return nil end
      local okA, art = pcall(artFn, ball.id)
      local src = okA and type(art) == "table" and art.throw
      if type(src) ~= "string" or #src < 16 * 48 * 4 then return nil end
      local map = remapFor(ball, w) or {}
      local third = w.outline or w.third
      if type(third) == "table" and not sameRgb(third, OUTLINE) then
        map[rgbKey(OUTLINE[1], OUTLINE[2], OUTLINE[3])] = rgbCopy(third)
      end
      local out, n = {}, 0
      for o = 0, 16 * 48 - 1 do
        local r, g, b, a = src:byte(o * 4 + 1, o * 4 + 4)
        local c = a > 0 and map[rgbKey(r, g, b)]
        if c then r, g, b = c[1], c[2], c[3] end
        n = n + 1
        out[n] = string.char(r, g, b, a)
      end
      local okI, data = pcall(love.image.newImageData, 16, 48, "rgba8", table.concat(out))
      if not okI then
        g3Fail("designer preview: %s", tostring(data))
        return nil
      end
      local img = love.graphics.newImage(data)
      img:setFilter("nearest", "nearest")
      return img
    end

    local function previewImage()
      if ed.preview ~= nil then return ed.preview or nil end
      if ed.listBall.mod then
        ed.preview = modPreview(ed.listBall, ed.w) or false
        return ed.preview or nil
      end
      readSheet()
      if not sheetW then return nil end
      local maps = { [ed.listBall.col] = remapFor(ed.listBall, ed.w) }
      -- bakeImage keys maps by absolute column; one column wide from x0.
      ed.preview = bakeImage(ed.listBall.col * 16, 16, maps)
      return ed.preview
    end

    local function selectBall(i)
      ed.selected = i
      if i <= ed.scroll then ed.scroll = i - 1 end
      if i > ed.scroll + VISIBLE then ed.scroll = i - VISIBLE end
      local ball = EDIT_ORDER[i]
      if ball then
        ed.listBall = ball
        ed.w = workingFor(ball)
        ed.preview = nil
      end
    end

    local function close()
      Stack.pop(LAYER)
      ed = nil
      se("SE_SELECT")
    end

    function Editor.handleInput(input)
      if not (ed and input) then return end
      local pressed = function(k) return input:wasPressed(k) end
      if ed.mode == "list" then
        local last = #EDIT_ORDER + 1             -- RESTORE ALL
        if pressed("up") then
          ed.restoredAll = false
          selectBall(ed.selected > 1 and ed.selected - 1 or last)
          se("SE_SELECT")
        elseif pressed("down") then
          ed.restoredAll = false
          selectBall(ed.selected < last and ed.selected + 1 or 1)
          se("SE_SELECT")
        elseif pressed("a") then
          se("SE_SELECT")
          if ed.selected > #EDIT_ORDER then
            for _, b in ipairs(G3_BALLS) do clearSavedEntry(b.id) end
            for _, b in ipairs(G3_MOD_BALLS) do clearSavedEntry(b.id) end
            ed.restoredAll = true
          else
            ed.ball = ed.listBall
            ed.w = workingFor(ed.ball)
            ed.presets = presetsFor(ed.ball)
            ed.presetIndex = matching(ed.w, ed.presets)
            ed.mode, ed.row = "edit", 1
          end
        elseif pressed("b") then
          close()
        end
        return
      end

      if ed.mode == "rgb" then
        local part = ed.w[ed.part]
        if pressed("up") then
          ed.channel = ed.channel > 1 and ed.channel - 1 or 3
          se("SE_SELECT")
        elseif pressed("down") then
          ed.channel = ed.channel < 3 and ed.channel + 1 or 1
          se("SE_SELECT")
        elseif pressed("left") or pressed("right") then
          local d = pressed("right") and ed.step or -ed.step
          part[ed.channel] = math.max(0, math.min(255, part[ed.channel] + d))
          persist()
        elseif pressed("a") then
          ed.step = ed.step == 1 and 8 or (ed.step == 8 and 32 or 1)
          se("SE_SELECT")
        elseif pressed("b") then
          ed.presetIndex = matching(ed.w, ed.presets)
          ed.mode = "edit"
          se("SE_SELECT")
        end
        return
      end

      local kind = EDIT_ROWS[ed.row]
      local function stepPreset(dir)
        local n = #ed.presets
        if n == 0 then return end
        if ed.presetIndex == 0 then
          ed.presetIndex = dir > 0 and 1 or n
        else
          ed.presetIndex = ((ed.presetIndex - 1 + dir) % n) + 1
        end
        local p = ed.presets[ed.presetIndex]
        ed.w = { body = rgbCopy(p.body), accent = rgbCopy(p.accent),
                 third = rgbCopy(p.third) }
        persist()
      end
      if pressed("up") then
        ed.row = ed.row > 1 and ed.row - 1 or #EDIT_ROWS
        se("SE_SELECT")
      elseif pressed("down") then
        ed.row = ed.row < #EDIT_ROWS and ed.row + 1 or 1
        se("SE_SELECT")
      elseif (pressed("left") or pressed("right")) and kind == "PRESET" then
        stepPreset(pressed("right") and 1 or -1)
        se("SE_SELECT")
      elseif pressed("a") then
        se("SE_SELECT")
        if kind == "PRESET" then
          stepPreset(1)
        elseif PART[kind] then
          ed.part, ed.channel, ed.mode = PART[kind], 1, "rgb"
        elseif kind == "RESTORE" then
          clearSavedEntry(ed.ball.id)
          ed.w = workingFor(ed.ball)
          ed.presetIndex = matching(ed.w, ed.presets)
          ed.preview = nil
        elseif kind == "DONE" then
          ed.mode = "list"
        end
      elseif pressed("b") then
        ed.mode = "list"
        se("SE_SELECT")
      end
    end

    local function swatch(c, x, y)
      local G = love.graphics
      G.setColor(0.25, 0.25, 0.25, 1)
      G.rectangle("fill", x, y, 14, 10)
      G.setColor(c[1] / 255, c[2] / 255, c[3] / 255, 1)
      G.rectangle("fill", x + 1, y + 1, 12, 8)
      G.setColor(1, 1, 1, 1)
    end

    local previewQuad                          -- every preview is 16x48
    local function drawEditor()
      local Window = require("src.ui.game3.window")
      local G = love.graphics
      G.setColor(0.94, 0.95, 0.97, 1)
      G.rectangle("fill", 0, 0, 240, 160)
      G.setColor(1, 1, 1, 1)
      -- Left: the ball list, or the edit rows.  Content px x 8..112, y 8..152.
      Window.stdFrame(Window.template(1, 1, 13, 18))
      -- Right top: name + the real ball.  px x 128..232, y 8..72.
      Window.stdFrame(Window.template(16, 1, 13, 8))
      -- Right bottom: what A does, the preset, or the RGB values.
      Window.stdFrame(Window.template(16, 11, 13, 8))

      local rowY = function(r) return 8 + (r - 1) * 15 end
      if ed.mode == "list" then
        for r = 1, VISIBLE do
          local i = ed.scroll + r
          local label
          if i <= #EDIT_ORDER then label = nameOf(EDIT_ORDER[i])
          elseif i == #EDIT_ORDER + 1 then label = "RESTORE ALL"
          end
          if not label then break end
          if i == ed.selected then Window.cursorPx(8, rowY(r)) end
          Window.printPx(label, 16, rowY(r))
          local b = EDIT_ORDER[i]
          if b and savedEntry(b.id) then
            swatch(savedEntry(b.id).body, 96, rowY(r) + 3)
          end
        end
      else
        for r, label in ipairs(EDIT_ROWS) do
          if r == ed.row then Window.cursorPx(8, rowY(r)) end
          Window.printPx(label, 16, rowY(r))
          local part = PART[label]
          if part then swatch(ed.w[part], 96, rowY(r) + 3) end
        end
      end

      local ball = ed.mode == "list" and ed.listBall or ed.ball
      if ball and ed.selected <= #EDIT_ORDER or ed.mode ~= "list" then
        Window.printPx(nameOf(ball), 128, 8)
        local img = previewImage()
        if img then
          G.setColor(1, 1, 1, 1)
          -- closed frame at 3x, centred in the 104px-wide panel
          previewQuad = previewQuad or G.newQuad(0, 0, 16, 16, img:getDimensions())
          G.draw(img, previewQuad, 156, 24, 0, 3, 3)
        end
      end

      local lines
      if ed.mode == "list" then
        if ed.selected > #EDIT_ORDER then
          lines = ed.restoredAll and { "ALL RESTORED" } or { "A: RESTORE ALL", "B: EXIT" }
        else
          lines = { "A: EDIT", "B: EXIT" }
        end
      elseif ed.mode == "edit" then
        local kind = EDIT_ROWS[ed.row]
        if kind == "PRESET" then
          local p = ed.presets[ed.presetIndex]
          -- The panel is 96px of text; LEFT and RIGHT step it too.
          lines = { p and p.name or "CUSTOM", "A: NEXT" }
        elseif PART[kind] then
          lines = { "A: SET COLOR" }
        elseif kind == "RESTORE" then
          lines = { "A: USE ITS OWN", "COLORS" }
        else
          lines = { "A: BACK" }
        end
      end
      if lines then
        for i, s in ipairs(lines) do Window.printPx(s, 136, 88 + (i - 1) * 15) end
      else
        local part = ed.w[ed.part]
        for i, ch in ipairs({ "R", "G", "B" }) do
          if i == ed.channel then Window.cursorPx(128, 88 + (i - 1) * 15) end
          Window.printPx(ch .. " " .. tostring(part[i]), 136, 88 + (i - 1) * 15)
        end
        Window.printPx("A: STEP " .. tostring(ed.step), 136, 133)
      end
    end

    function Editor.draw()
      if not ed then return end
      local ok, err = pcall(drawEditor)
      love.graphics.setColor(1, 1, 1, 1)
      if not ok then g3Fail("editor draw: %s", tostring(err)) end
    end

    local function openEditor()
      -- The twelve, then Too Many Balls' balls that exist in this game.
      for i = #EDIT_ORDER, 1, -1 do EDIT_ORDER[i] = nil end
      for _, b in ipairs(G3_BALLS) do EDIT_ORDER[#EDIT_ORDER + 1] = b end
      table.sort(EDIT_ORDER, function(a, b) return a.item < b.item end)
      local okM, present = pcall(presentModBalls)
      if okM then
        for _, b in ipairs(present) do EDIT_ORDER[#EDIT_ORDER + 1] = b end
      else
        g3Fail("designer list: %s", tostring(present))
      end
      ed = { mode = "list", selected = 1, scroll = 0, row = 1,
             channel = 1, step = 8, presets = {}, presetIndex = 0 }
      selectBall(1)
      Stack.push(LAYER, Editor, { hideBelow = true, fullscreen = true,
                                  isMenu = true })
    end

    -- COLORS (0.1.79): the START window is 7 tiles wide (src/ui/game3/
    -- start_menu.lua:483-494 at v0.4.8), so "BALL COLORS" ran off it.
    -- So the row is named COLORS here too,
    -- matching Gold/Silver/Crystal.
    gen3EditorRow = function()
      return { id = EDITOR_PC_ROW, label = "COLORS",
               onSelect = function() openEditor() end }
    end

    -- Gen 3 raises game.ready at boot, BEFORE the save is read
    -- (src/core/Game3.lua:255 vs :541), so the override cache is dropped
    -- again once the save that owns it is in.
    local function freshSave()
      invalidateOverrides()
      bakedSheet, bakedFrom, healImgs = nil, {}, {}
      sheetBytes, sheetW, sheetH = nil, nil, nil
    end
    mod.events:on("game.ready", freshSave)
    mod.events:on("save.loaded", freshSave)
    mod.events:on("save.created", freshSave)
  end

  if GEN3 then
    installGen3()
    mod.log:info("pokeball_colors %s loaded (Gen 3)", VERSION)
    return
  end

  -- One warning per unknown ball id actually seen on screen, so a mod
  -- author whose ball renders in vanilla colors gets a reason instead of
  -- silence.  Seen-set, so this never spams per frame.
  local warnedMissing = {}
  local function warnMissingColor(ball)
    if ball and not warnedMissing[ball] then
      warnedMissing[ball] = true
      mod.log:warn("no color registered for ball %s -- it renders in "
        .. "vanilla colors. Its mod can call "
        .. "mod.find(\"pokeball_colors\").exports.registerColors{...}",
        tostring(ball))
    end
  end

  -- SNAG_BALL is deliberately absent above.  Snag Quest (>= 0.11.x) owns
  -- the whole SNAG_BALL record -- tossAnim, flicker AND its color -- and
  -- registers that color into this table on game.ready, only when the key
  -- is absent.  Since exports.colors IS this table and the wrap below
  -- reads it at draw time, their entry applies with no work here.
  --
  -- DO NOT re-add a SNAG_BALL entry and DO NOT patch that ball's record:
  -- check mod.find("snag_quest").exports.owns before touching any field
  -- on it.  Two mods writing one registry field is a silent
  -- last-writer-wins conflict (registry ops FOLD -- src/mods/Registry.lua)
  -- that only shows up as a player noticing the wrong animation.

  -- anims that are part of a ball chain but don't carry the ball id
  -- themselves; the ballChain tracker supplies it for these
  local BALL_MOVES = {
    TOSS_ANIM = true, GREATTOSS_ANIM = true, ULTRATOSS_ANIM = true,
    SHAKE_ANIM = true,
  }

  local function norm(c)
    return { c[1] / 255, c[2] / 255, c[3] / 255 }
  end

  -- ------------------------------------------------------------------
  -- tracker 1: what the AnimPlayer is playing right now (toss rows
  -- carry opts.ball; every start overwrites both fields, so nothing
  -- goes stale between rows)
  -- ------------------------------------------------------------------
  AnimPlayer._pbcOriginals = AnimPlayer._pbcOriginals
    or { start = AnimPlayer.start }
  local vanillaStart = AnimPlayer._pbcOriginals.start
  AnimPlayer.start = function(self, moveId, attackerIsPlayer, opts)
    self._pbcMove = moveId
    self._pbcBall = opts and opts.ball or nil
    return vanillaStart(self, moveId, attackerIsPlayer, opts)
  end

  -- ------------------------------------------------------------------
  -- tracker 2: the ball of the current toss chain (covers the SHAKE
  -- rows and the resting lockedBall, which never see opts.ball)
  -- ------------------------------------------------------------------
  BattleState._pbcOriginals = BattleState._pbcOriginals or {
    ballChain = BattleState.ballChain,
    animSpriteColors = BattleState.animSpriteColors,
  }
  local vanillaBallChain = BattleState._pbcOriginals.ballChain
  -- (activeBattle is forward-declared at the top; see the note there)
  BattleState.ballChain = function(self, tossAnim, caught, shakes, ball)
    self._pbcBall = ball
    activeBattle = self
    -- verdict on the chain that just finished: we had a colour for that
    -- ball and our palette never reached it, so something else is drawing
    -- the ball animation
    if chainWanted and not bandColorRan and not conflictDetected then
      conflictDetected = true
      mod.log:warn("another mod is drawing the ball animation without this "
        .. "mod's palette; deferring to its art unless the player has asked "
        .. "to override")
      Runtime.reportError("pokeball_colors", "another mod owns ball art")
    end
    throwCache = {}          -- a new throw re-asks every resolver exactly once
    bandColorRan = false
    chainWanted = ball ~= nil and mod.options:get("enabled")
      and PaletteFX.mode == "redpp"
      and resolveEntry(ball, { ball = ball, surface = "battle",
                               battle = self, game = gameRef }) ~= nil
    return vanillaBallChain(self, tossAnim, caught, shakes, ball)
  end

  -- ------------------------------------------------------------------
  -- The re-indexed ball tilesheet (see the third-color note at the top).
  --
  -- Built at runtime from the player's OWN extracted sheet rather than
  -- shipped as a file: this art is ROM-derived, and the whole engine is
  -- built so Nintendo's graphics come out of the player's cartridge dump
  -- and are never redistributed.  A mod has no business being the one
  -- exception.  What ships here is only the pixel-role table below --
  -- which pixels of six 8x8 tiles play which part -- and the image is
  -- reproduced from the player's file every session.
  --
  -- BAND_TILES: tile id -> the pixels whose DMG color index changes, in
  -- tile-local coordinates.  `body` are the perimeter outline pixels
  -- (index 3 -> 2, so they join the body); `line` are the seam pixels
  -- (index 2 -> 3, so they become the band).  Everything else is copied
  -- untouched, so with a { accent, body, body } palette the result is
  -- pixel-identical to vanilla.
  --
  -- Tiles 2/18 are the upright ball (TOSS/GREATTOSS/ULTRATOSS, mirrored
  -- for the right half, which is why their band data is symmetric) and
  -- 6/7/22/23 the tilted one (SHAKE).  Derived from the 0.1.75 extraction
  -- of Red and Yellow, whose move_anim_0.png are byte-identical.
  -- ------------------------------------------------------------------
  local BAND_TILES = {
    [2]  = { body = { {6,4}, {7,4}, {4,5}, {5,5}, {3,6}, {3,7} },
             line = {} },
    [6]  = { body = { {5,4}, {6,4}, {7,4}, {3,5}, {4,5}, {2,6}, {2,7} },
             line = {} },
    [7]  = { body = { {0,4}, {1,5}, {2,5}, {3,6}, {3,7} },
             line = {} },
    [18] = { body = { {2,0}, {2,1}, {2,2}, {2,3}, {3,4}, {3,5}, {4,6},
                      {5,6}, {6,7}, {7,7} },
             line = { {3,1}, {4,1}, {5,1}, {5,2}, {6,2}, {7,2} } },
    [22] = { body = { {1,0}, {1,1}, {1,2}, {1,3}, {2,4}, {2,5}, {3,6},
                      {4,6}, {5,7}, {6,7}, {7,7} },
             line = { {6,2}, {7,2}, {2,3}, {3,3}, {4,3}, {5,3}, {6,3} } },
    [23] = { body = { {4,0}, {4,1}, {4,2}, {4,3}, {3,4}, {3,5}, {1,6},
                      {2,6}, {0,7} },
             line = { {2,0}, {3,0}, {1,1}, {2,1}, {0,2}, {1,2} } },
  }

  -- ------------------------------------------------------------------
  -- THE REAL BALL, for the editor preview.
  --
  -- The upright resting ball is two 8x8 tiles stacked, with the right half
  -- an X-mirror of the left.  The art is byte-identical on both
  -- generations -- verified against imported red/ and
  -- gold/ caches on 2026-08-29 -- so one builder serves both; only the
  -- sheet lookup differs:
  --
  --   Gen 1  battle_anims.tilesheets[0], tiles 2 (top) and 18 (bottom),
  --          which is what the BAND_TILES note above calls the upright ball.
  --   Gen 2  battle_anims.gfx.BATTLE_ANIM_GFX_POKE_BALL, tiles 0 and 1.
  --          That is BATTLE_ANIM_OAMSET_0A (x -8/0, y -8/0, attr 32 =
  --          X-flip), which FRAMESET_POKE_BALL_4 plays as its single
  --          resting frame.
  --
  -- Only the tile INDICES are in this repo.  The pixels are read from the
  -- player's own imported cache every session, exactly as bandSheet does,
  -- so no ROM-derived art enters the repo or the zip.
  --
  -- Colours are BAKED into a 16x16 image rather than sent through a
  -- palette shader.  The preview is drawn with the shader deliberately
  -- cleared (see drawBallPreview), and baking is the one form that
  -- survives both generations' very different present passes unchanged.
  --
  -- Which region the third colour paints is decided HERE, from the same
  -- inputs the throw uses, so the swatch cannot disagree with the ball:
  --   * Gen 2 has no re-indexed art -- slot 3 is the outline, always.
  --   * Gen 1 with the band option ON and a `line` colour: the seam
  --     becomes the third colour and the outline joins the body, which is
  --     exactly what the BAND_TILES re-index does.
  --   * Gen 1 with an `outline` colour: slot 3 is the outline.
  --   * Band option OFF: slot 3 falls back to the body, matching
  --     thirdColor returning nil.
  -- ------------------------------------------------------------------
  local BALL_ART_W, BALL_ART_H = 16, 16
  -- ball pixels occupy x 2..13, y 4..15 of that 16x16 once mirrored
  local BALL_ART_BOX = { x = 2, y = 4, w = 12, h = 12 }

  -- Failures here report to [ERRS], not just mod.log: on
  -- iOS there is no console, and a failed art load looks exactly like
  -- "the update did nothing" -- which is precisely how 0.1.44's wrong data
  -- key survived a device round trip.  Same reasoning as bandFail below.
  local artFailed = false
  local function artFail(fmt, ...)
    if artFailed then return end             -- once, not per frame
    artFailed = true                         -- cleared on the next game.ready
    local msg = string.format(fmt, ...)
    mod.log:warn("%s", msg)
    Runtime.reportError("pokeball_colors", msg)
  end

  local ballSrc      -- { top = grid, bottom = grid } | false
  local ballArtCache -- key -> Image
  local ballArtCount = 0
  -- Each entry is a GPU texture, and the RGB screen mints a fresh key per
  -- step -- holding LEFT across one channel at STEP 1 is 256 of them.  So
  -- the cache is bounded and the images are released rather than left for
  -- the collector, which for a LOVE Image only frees the Lua handle.
  local BALL_ART_CACHE_MAX = 24

  local function releaseBallArt()
    for _, img in pairs(ballArtCache or {}) do
      if type(img) == "table" or type(img) == "userdata" then
        pcall(function() if img.release then img:release() end end)
      end
    end
    ballArtCache, ballArtCount = nil, 0
  end

  -- A new boot is a new imported cache and possibly a different generation,
  -- so nothing derived from the old one may survive it -- and a failure on
  -- the previous boot must not still be latched.
  local function resetBallArt()
    releaseBallArt()
    ballSrc = nil
  end

  -- grey value -> DMG index.  255 is index 0, which the OAM layer draws as
  -- transparent, so it stays transparent here too.
  local function shadeIndex(v)
    if v > 212 then return 0 end
    if v > 127 then return 1 end
    if v > 42  then return 2 end
    return 3
  end

  local function ballSource(game)
    if ballSrc ~= nil then return ballSrc or nil end
    -- The two generations file this table under DIFFERENT keys, which is
    -- the whole reason 0.1.44's preview silently fell back to primitives on
    -- Gold: Gen 1 is game.data.battle_anims (BattleState.lua:670 hands it
    -- straight to AnimPlayer.new), Gen 2 is game.data.gen2BattleAnims
    -- (Game2.lua:939, read as self.anims at gen2/BattleState.lua:293).
    local data = game and game.data
    local anims = data and (data.gen2BattleAnims or data.battle_anims)
    if not (anims and love and love.image) then
      -- Deliberately NOT latched: "the table is not there yet" is a timing
      -- answer, not a verdict.  Latching it meant one early open of the
      -- editor disabled the real preview for the whole session, with the
      -- one-shot artFail suppressing any further explanation.
      artFail("ball preview: no battle_anims table on this boot")
      return nil
    end
    ballSrc = false                          -- a read was genuinely attempted
    local ok, res = pcall(function()
      local path, topTile, botTile
      local gfx = anims.gfx and anims.gfx.BATTLE_ANIM_GFX_POKE_BALL
      if gfx and gfx.image then
        path, topTile, botTile = gfx.image, 0, 1
      else
        local sheet = anims.tilesheets and anims.tilesheets[0]
        path, topTile, botTile = sheet and sheet.path, 2, 18
      end
      if not path then return nil end
      -- Assets.resolve turns the Gen 2 cache's relative asset path into a
      -- real one; the Gen 1 tilesheet path is already absolute and passes
      -- through.  Falls back to a raw read if resolution ever fails.
      local okData, id = pcall(Assets.imageData, path)
      if not okData or not id then id = love.image.newImageData(path) end
      local cols = math.floor(id:getWidth() / 8)
      local function grid(tile)
        local tx, ty = (tile % cols) * 8, math.floor(tile / cols) * 8
        local out = {}
        for y = 0, 7 do
          for x = 0, 7 do
            local r = id:getPixel(tx + x, ty + y)
            out[y * 8 + x + 1] = shadeIndex(math.floor(r * 255 + 0.5))
          end
        end
        return out
      end
      return { top = grid(topTile), bottom = grid(botTile) }
    end)
    if not (ok and res) then
      artFail("ball preview: art read failed (%s)", tostring(res))
      return nil
    end
    ballSrc = res
    return res
  end

  -- tile-local seam pixels, taken from the one table that already knows
  -- them rather than restated here
  local function seamSet(tile)
    local out = {}
    for _, pix in ipairs(BAND_TILES[tile] and BAND_TILES[tile].line or {}) do
      out[pix[2] * 8 + pix[1] + 1] = true
    end
    return out
  end

  previewBallArt = function(game, entry, bandOn, gen2)
    local src = ballSource(game)
    if not (src and entry and entry.body and entry.accent) then return nil end
    local third = entry.third or entry.line or entry.outline
    -- which region slot 3 paints, and whether the seam is repainted
    local seamIsThird = (not gen2) and bandOn and entry.style ~= "outline"
    local outlineColor
    if seamIsThird then
      outlineColor = entry.body                     -- outline joins the body
    elseif gen2 or bandOn then
      outlineColor = third or entry.body
    else
      outlineColor = entry.body                     -- thirdColor returns nil
    end
    local seamColor = seamIsThird and third or nil

    local key = table.concat({
      tostring(entry.body[1]), entry.body[2], entry.body[3],
      entry.accent[1], entry.accent[2], entry.accent[3],
      third and third[1] or "-", third and third[2] or "-",
      third and third[3] or "-",
      seamIsThird and "S" or "O", gen2 and "2" or "1", bandOn and "B" or "n",
    }, ",")
    ballArtCache = ballArtCache or {}
    if ballArtCache[key] then return ballArtCache[key] end

    local seamTop = seamSet((gen2 and 0) or 2)
    local seamBot = seamSet((gen2 and 1) or 18)
    local ok, image = pcall(function()
      local id = love.image.newImageData(BALL_ART_W, BALL_ART_H)
      local function put(x, y, c)
        if not c then return end
        id:setPixel(x, y, c[1] / 255, c[2] / 255, c[3] / 255, 1)
      end
      for half = 0, 1 do
        for row = 0, 1 do
          local grid = row == 0 and src.top or src.bottom
          local seam = row == 0 and seamTop or seamBot
          for y = 0, 7 do
            for x = 0, 7 do
              local i = grid[y * 8 + x + 1]
              local c
              if i == 1 then c = entry.accent
              elseif i == 2 then c = (seam[y * 8 + x + 1] and seamColor)
                                     or entry.body
              elseif i == 3 then c = outlineColor end
              -- half 1 is the X-mirror the OAM set draws with attr 32
              local dx = half == 0 and x or (BALL_ART_W - 1 - x)
              put(dx, row * 8 + y, c)
            end
          end
        end
      end
      return love.graphics.newImage(id)
    end)
    if not (ok and image) then
      artFail("ball preview: bake failed (%s)", tostring(image))
      return nil
    end
    if ballArtCount >= BALL_ART_CACHE_MAX then releaseBallArt() end
    ballArtCache = ballArtCache or {}
    ballArtCache[key] = image
    ballArtCount = ballArtCount + 1
    return image
  end

  -- the generated sheets are GB grays: index 1 = 170, 2 = 85, 3 = 0
  -- (tools/extract/gfx.py GB_SHADES).  LOVE 11 takes 0-1 floats.
  local SHADE_BODY, SHADE_LINE = 85 / 255, 0

  -- Built once, lazily: a graphics context exists at draw time but not
  -- necessarily at load, and a headless run must not fault here.  Any
  -- failure warns once and falls back to the vanilla sheet, which renders
  -- the ball two-tone -- never a crash, never a missing sprite.
  --
  -- Failures here report through Runtime.reportError, not just mod.log:
  -- on iOS there is no console, and the whole
  -- symptom of a failed rebuild is "the band just isn't there" -- which
  -- is indistinguishable from the option being off or the ball having no
  -- `line`.  The mod manager's [ERRS] screen is the only channel that
  -- tells those apart on device.
  local function bandFail(fmt, ...)
    local msg = string.format(fmt, ...)
    mod.log:warn("%s", msg)
    Runtime.reportError("pokeball_colors", msg)
  end

  local bandImage           -- love Image, or false once a build has failed
  local function bandSheet(ap)
    if bandImage ~= nil then return bandImage or nil end
    bandImage = false                       -- never retry per frame
    local sheet = ap and ap.data and ap.data.tilesheets
                  and ap.data.tilesheets[0]
    if not (sheet and sheet.path and love and love.image
            and love.image.newImageData and love.graphics
            and love.graphics.newImage) then
      bandFail("no band: tilesheet 0 or graphics unavailable")
      return nil
    end
    local ok, img = pcall(function()
      local id = love.image.newImageData(sheet.path)
      local cols = math.floor(id:getWidth() / 8)
      local function paint(list, v)
        for i = 1, #list do
          local p = list[i]
          id:setPixel(p[1], p[2], v, v, v, 1)
        end
      end
      for tile, spec in pairs(BAND_TILES) do
        local tx, ty = (tile % cols) * 8, math.floor(tile / cols) * 8
        local function at(list) local out = {}
          for i = 1, #list do out[i] = { tx + list[i][1], ty + list[i][2] } end
          return out
        end
        paint(at(spec.body), SHADE_BODY)
        paint(at(spec.line), SHADE_LINE)
      end
      return love.graphics.newImage(id)
    end)
    if not (ok and img) then
      bandFail("no band: sheet rebuild failed (%s)", tostring(img))
      return nil
    end
    bandImage = img
    return img
  end

  -- ------------------------------------------------------------------
  -- Taking the ball back, when the player asks for it.
  --
  -- The shader route is closed here by construction: the other mod passes
  -- `colorFn = nil`, so nothing repaints the tiles whatever we return.  So
  -- do not fight for the shader -- bake the colours into the pixels and
  -- hand over an image that needs no palette at all.
  --
  -- Built from the ENGINE's own generated sheet, never from whatever that
  -- mod is serving, so the shape is always the vanilla ball and the result
  -- is deterministic.  Classified by grey value rather than by the
  -- BAND_TILES coordinate table, because here every ball pixel needs a
  -- colour, not just the ones that move index.
  --
  -- What this loses, and it is worth knowing: a baked ball cannot follow
  -- the zone palette and cannot strobe, so the MASTER/ULTRA toss flicker
  -- goes flat.  That is the honest cost of another mod owning the draw,
  -- and it only applies when the player has asked us to override.
  -- ------------------------------------------------------------------
  local bakedCache = {}
  local function bakedSheet(ap, ball)
    local entry = resolveEntry(ball, { ball = ball, surface = "battle",
                                       battle = activeBattle, game = gameRef })
    if not entry then return nil end
    -- The key carries BOTH third-colour flavours and which one is set.  It
    -- used to carry `line` only, so two balls sharing a body and accent but
    -- differing in `outline` collided and the second was served the first's
    -- bake.
    local key = table.concat(entry.body, ",") .. "/"
      .. table.concat(entry.accent, ",") .. "/"
      .. (entry.line and ("L" .. table.concat(entry.line, ",")) or "")
      .. (entry.outline and ("O" .. table.concat(entry.outline, ",")) or "")
    local hit = bakedCache[key]
    if hit ~= nil then return hit or nil end
    bakedCache[key] = false

    local sheet = ap and ap.data and ap.data.tilesheets
                  and ap.data.tilesheets[0]
    if not (sheet and sheet.path and love and love.image
            and love.image.newImageData and love.graphics
            and love.graphics.newImage) then
      return nil
    end
    local ok, img = pcall(function()
      local id = love.image.newImageData(sheet.path)
      local cols = math.floor(id:getWidth() / 8)
      -- The bake reads the VANILLA sheet, where DMG index 3 is the perimeter
      -- RING -- there is no index for the seam.  So a `line` ball used to
      -- have its third colour land on the rim and the STYLE row said BAND
      -- while an outline came out, with nothing reporting the difference.
      --
      -- Doing the re-index and the bake in ONE pass fixes that: BAND_TILES
      -- already names, per tile, which pixels are the seam (`line`) and which
      -- are the ring (`body`), which is exactly what bandSheet re-indexes.
      -- Here those two sets are simply painted directly -- seam takes the
      -- third colour, ring joins the body -- and everything else still maps
      -- by grey.  Same result as re-indexing then baking, one pass.
      --
      -- Still the vanilla SHAPE: this reads the engine's own sheet by design,
      -- so a ball mod's artwork is not carried through a takeover.  Putting
      -- our band on someone else's art would mean deriving the seam from the
      -- sheet they serve, which is a different job.
      local banded = entry.line ~= nil
      local slot = { entry.accent, entry.body,
                     banded and entry.body
                       or (entry.outline or entry.line or entry.body) }
      for tile, spec in pairs(BAND_TILES) do
        local tx, ty = (tile % cols) * 8, math.floor(tile / cols) * 8
        local seam, ring = nil, nil
        if banded then
          seam, ring = {}, {}
          for _, q in ipairs(spec.line) do seam[q[2] * 8 + q[1]] = true end
          for _, q in ipairs(spec.body) do ring[q[2] * 8 + q[1]] = true end
        end
        for y = 0, 7 do
          for x = 0, 7 do
            local r, _, _, a = id:getPixel(tx + x, ty + y)
            if a > 0 then
              local at = y * 8 + x
              local c
              if seam and seam[at] then c = entry.line
              elseif ring and ring[at] then c = entry.body
              else
                -- 170 / 85 / 0 are DMG indices 1 / 2 / 3 (gfx.py GB_SHADES)
                local index = (r > 0.66 and 1) or (r > 0.16 and 2) or 3
                c = slot[index]
              end
              id:setPixel(tx + x, ty + y,
                          c[1] / 255, c[2] / 255, c[3] / 255, 1)
            end
          end
        end
      end
      return love.graphics.newImage(id)
    end)
    if not (ok and img) then
      bandFail("no ball takeover: could not bake the sheet (%s)",
               tostring(img))
      return nil
    end
    bakedCache[key] = img
    return img
  end

  -- The ball a given AnimPlayer is drawing right now.  Toss rows carry
  -- opts.ball; SHAKE_ANIM rows and the resting lockedBall do not, so the
  -- chain's ball covers those.
  local function ballOf(ap)
    if not ap then return nil end
    return ap._pbcBall
      or (ap._pbcMove and BALL_MOVES[ap._pbcMove]
          and activeBattle and activeBattle._pbcBall)
      or nil
  end

  -- Does this ball render with a band right now?  Every gate the color
  -- wrap applies, so the art and the palette can never disagree.
  -- ------------------------------------------------------------------
  -- The third colour comes in two flavours, because the vanilla art and
  -- the re-indexed art put different REGIONS on DMG index 3:
  --
  --   `outline` -- the perimeter ring, which is what index 3 already is on
  --                the untouched sheet.  No art swap, so it composes with
  --                everything and costs nothing.
  --   `line`    -- the seam band between the two halves.  Those pixels are
  --                index 2 on the vanilla sheet, so this one needs the
  --                re-indexed art (see BAND_TILES) and is the only reason
  --                that sheet exists.
  --
  -- Both land in slot 3; they differ only in which sheet is served.  A ball
  -- may set either.  If it sets both, `line` wins -- the band is the more
  -- specific request, and the outline then keeps the body colour as it did
  -- before either key existed.
  -- ------------------------------------------------------------------
  local function thirdColor(ball)
    if not ball then return nil end
    if PaletteFX.mode ~= "redpp" then return nil end
    if not mod.options:get("enabled") then return nil end
    local c = resolveEntry(ball, { ball = ball, surface = "battle",
                                   battle = activeBattle, game = gameRef })
    if not c then return nil end
    return c.line or c.outline
  end

  -- Does this ball need the RE-INDEXED sheet?  Only a `line` does.
  local function bandColor(ball)
    if not ball then return nil end
    if conflictDetected then return nil end
    -- never serve the re-indexed sheet before our palette is known to land
    -- on it; blitted raw it is grey with a black band
    if not colorPassEverRan then return nil end
    if PaletteFX.mode ~= "redpp" then return nil end
    if not mod.options:get("enabled") then return nil end
    local c = resolveEntry(ball, { ball = ball, surface = "battle",
                                   battle = activeBattle, game = gameRef })
    return c and c.line or nil
  end

  -- The ULTRA BALL looks like it turns upside down during the toss and
  -- settles at the wobbles.  That is not this feature and not a bug: the
  -- Master/Ultra toss flickers on hardware.  BattleState:ballFlicker
  -- returns `false` for a ball without flicker and its caller writes
  -- `item.ball and self:ballFlicker(item.ball) or nil`, which collapses
  -- false to nil, so AnimPlayer falls through to its own hardcoded
  -- `ball == MASTER_BALL or ULTRA_BALL` test (AnimPlayer.lua:447-455).
  -- Those frames arrive tagged "f0x" and the wrap below swaps the pair on
  -- f0x deliberately, to keep the strobe in the ball's own colors; under
  -- ULTRA's near-black accent that reads as inversion, and it stops at the
  -- shake because SHAKE_ANIM never flickers.  Do not "fix" it.

  -- ------------------------------------------------------------------
  -- tilesheet substitution.  Only tileset 0, only while a ball anim is
  -- playing, only for a ball that has a `line`: every other animation
  -- drawing from this sheet (BLOCKBALL_ANIM, SOFTBOILED, the spiral-ball
  -- emitters) and every other color mode keeps the vanilla art.
  --
  -- Deliberately does NOT write self.images -- that is the AnimPlayer's
  -- own cache of the vanilla sheets and must not be poisoned with ours.
  -- ------------------------------------------------------------------
  AnimPlayer._pbcOriginals.sheetImage = AnimPlayer._pbcOriginals.sheetImage
    or AnimPlayer.sheetImage
  local vanillaSheetImage = AnimPlayer._pbcOriginals.sheetImage
  -- 0.1.32: the takeover no longer waits to DETECT anything.  "My ball
  -- colors over other mods" means what it says -- every ball we have a
  -- colour for is painted by us, from the first throw, whether or not
  -- another mod is installed and whichever balls it happens to replace.
  --
  -- 0.1.30 and 0.1.31 both hung the takeover off conflict detection, and
  -- both shipped a hole in it: first every bandless ball (PREMIER), then
  -- the balls that mod ships dedicated art for (POKE, GREAT, ULTRA,
  -- MASTER).  A switch the player has already thrown should not be
  -- conditional on us inferring anything.
  --
  -- Detection still runs, but only for the OFF case, where the question is
  -- "should we stand aside" rather than "may we act".
  -- ------------------------------------------------------------------
  -- THE WIDE BATTLE LAYOUT NEEDS THE BAKED SHEET.
  --
  -- WideBattle draws the OAM anim layer as `battle:drawAnimLayer(false)`
  -- (WideBattle.lua:346 at engine 0.2.55), and drawAnimLayer only builds a
  -- colorFn when that flag is true -- so animSpriteColors, and with it this
  -- mod's whole palette path, is never called in a wide battle.  The ball
  -- draws in the sheet's raw greys.
  --
  -- That is not an engine oversight to wrap around: the wide surface
  -- resolves its own colours and takes the trueColor opt-out over the whole
  -- composition (WideBattle.zones), so it is a TRUE-COLOUR surface by
  -- design.  Forcing colorized=true would fight that.  Baked pixels are
  -- exactly what such a surface wants, and we already build them.
  --
  -- Found because coloured balls showed in a wide battle on PC
  -- and grey ones on the phone with the same engine and the same mod --
  -- MY BALL COLORS OVER OTHER MODS happened to be on for one and off for
  -- the other, and that option is the only thing that was reaching the
  -- baked path.  So the fix is to reach it for the layout as well.
  --
  -- Read from the save rather than from a battle handle: this is asked
  -- during the anim draw, and isWideBattleLayout is itself only this test
  -- (BattleState.lua:72).
  local function wideBattleActive()
    local opts = gameRef and gameRef.save and gameRef.save.options
    return (opts and opts.battleLayout == "wide") or false
  end

  AnimPlayer.sheetImage = function(self, ts)
    if ts == 0 and self._pbcMove and BALL_MOVES[self._pbcMove]
       and mod.options:get("enabled") and PaletteFX.mode == "redpp" then
      local ball = ballOf(self)
      if ball then
        -- Baked first, and for EITHER reason: the player asked to win over
        -- another mod, or the layout gives us no palette pass to win with.
        if mod.options:get("ball_art_takeover") or wideBattleActive() then
          local img = bakedSheet(self, ball)
          if img then return img end
        end
        -- Falls through when the bake is unavailable, so a wide battle still
        -- gets the band sheet rather than nothing.
        if not conflictDetected and bandColor(ball) then
          local img = bandSheet(self)
          if img then return img end
        end
      end
    end
    return vanillaSheetImage(self, ts)
  end

  -- ------------------------------------------------------------------
  -- the wrap: recolor ball sprites, pass everything else through
  -- ------------------------------------------------------------------
  local vanillaColors = BattleState._pbcOriginals.animSpriteColors
  BattleState.animSpriteColors = function(self, s, px, py)
    local out = vanillaColors(self, s, px, py)
    if not out then return out end                    -- mono modes / no zone
    if PaletteFX.mode ~= "redpp" then return out end  -- ADVANCED only
    if not mod.options:get("enabled") then return out end
    -- ball toss/shake tiles run under rOBP0 ("f0"/"f0x"); leave rOBP1
    -- and ambient-e4 sprites (move anims, emitters) alone
    if s.obp ~= "f0" and s.obp ~= "f0x" then return out end

    local ap = self.animPlayer
    local ball
    if self.animPlaying and ap then
      ball = ap._pbcBall
        or (ap._pbcMove and BALL_MOVES[ap._pbcMove] and self._pbcBall)
        or nil
    elseif ap and self.lockedBall then
      -- the resting closed ball through the caught text
      ball = self._pbcBall
    end

    local c = ball and resolveEntry(ball, { ball = ball, surface = "battle",
                                            battle = self, game = gameRef })
    if not c then
      if ball then warnMissingColor(ball) end
      return out
    end

    local accent, body = norm(c.accent), norm(c.body)
    if s.obp == "f0x" then
      -- DoBallTossSpecialEffects has rOBP0 complemented this block:
      -- keep the flicker, in the ball's own colors
      accent, body = body, accent
    end
    -- Slots are DMG color indices 1/2/3.  Slot 3 is the outline ring on
    -- vanilla art and the seam band on the re-indexed sheet; either way
    -- painting it `body` is the pre-0.1.15 two-tone ball, which is the
    -- fallback whenever this ball has no `line` or the band is off.
    --
    -- The band does NOT take part in the flicker: vanilla's f0x map is
    -- { 3, 0, 3 }, which swaps indices 1 and 2 and leaves index 3 on the
    -- dark shade, so a band that held still through the Master/Ultra
    -- flash is what the hardware does.
    -- Whenever the sheet ALREADY carries our colours as real pixels, a
    -- palette pass would remap them through the shader's red-channel buckets
    -- and wreck them -- a baked red body reads as the transparent slot.
    -- Returning nil is what tells drawSprites to blit as-is.
    --
    -- The condition MUST match sheetImage's exactly, and since 0.1.70 that is
    -- takeover OR the wide layout.  Wide normally never reaches here at all
    -- (drawAnimLayer(false) builds no colorFn), but Pokeball Colorfix wraps
    -- drawAnimLayer to force colorized=true in wide -- so with that mod
    -- installed this IS reached while a baked sheet is being served, and
    -- suppressing on takeover alone would double-apply and wreck the ball.
    if mod.options:get("ball_art_takeover") or wideBattleActive() then
      bandColorRan = true
      return nil
    end

    local third = thirdColor(ball)
    bandColorRan, colorPassEverRan = true, true
    return { accent, body, third and norm(third) or body }
  end

  -- ------------------------------------------------------------------
  -- DEV: every ball sold in marts (default OFF).
  --
  -- Testing what this mod does means throwing every ball, and some are
  -- hard to come by in a normal save -- the MASTER BALL most of all.  With
  -- the toggle on, every mart stocks every ball the game knows about,
  -- including balls added by other mods, so one shop trip covers the whole
  -- test matrix.
  --
  -- A cosmetics mod selling items is a real intrusion on a save, which is
  -- why it is off by default, prefixed DEV: in the menu, and reversible:
  -- the entry is COPIED before the append, so the underlying data table is
  -- never mutated and turning the toggle back off restores the vanilla
  -- shelf with nothing left behind.  Balls already bought stay in the bag,
  -- as any bought item would.
  --
  -- Mechanism (the pattern snag_quest proved, and for the same reason):
  -- mart stock is static data, so `text_pointers:patch(... { mart = {
  -- __append = ids } })` cannot be conditioned on an option.  Wrapping
  -- Data:textEntry -- the single lookup both mart-opening paths call
  -- (OverworldController.lua ~2670, Commands.open_mart ~854) -- can be.
  --
  -- ItemEffects.BALLS is the authoritative ball set, not `def.ball`: the
  -- ROM-extracted item records carry no `ball` field, so the five natives
  -- would be missed.  Mods register into BALLS to make their ball throwable
  -- at all, so this picks them up for free.
  -- ------------------------------------------------------------------
  local Data = require("src.core.Data")
  local ItemEffects = require("src.inventory.ItemEffects")

  Data._pbcOriginals = Data._pbcOriginals or { textEntry = Data.textEntry }
  local vanillaTextEntry = Data._pbcOriginals.textEntry
  Data.textEntry = function(self, mapLabel, textConst)
    local entry = vanillaTextEntry(self, mapLabel, textConst)
    if not (entry and entry.mart) then return entry end
    if not mod.options:get("dev_all_balls_in_marts") then return entry end

    local stock, have = {}, {}
    for i, id in ipairs(entry.mart) do
      stock[i] = id
      have[id] = true
    end
    -- sorted, so the shelf is in the same order every time it opens
    -- rather than in pairs() order, which is not stable across runs
    local add = {}
    for id in pairs(ItemEffects.BALLS or {}) do
      if not have[id] and self.items and self.items[id] then
        add[#add + 1] = id
      end
    end
    table.sort(add)
    for _, id in ipairs(add) do stock[#stock + 1] = id end

    local copy = {}
    for k, v in pairs(entry) do copy[k] = v end
    copy.mart = stock
    return copy
  end

  -- Log who owns what, so "which mod colored this ball" is answerable
  -- from the load log instead of by experiment.
  local snag = mod.find("snag_quest")
  if snag then
    local owns = snag.exports and snag.exports.owns
    mod.log:info("pokeball_colors: snag_quest %s present; owns=%s",
      tostring(snag.version),
      owns and "declared (SNAG_BALL deferred to it)" or "not declared")
  end

  -- ------------------------------------------------------------------
  -- Pokemon Center heal machine: each lit ball in the machine renders
  -- in the colors of the ball that mon was actually caught in.
  --
  -- The engine does not record a mon's caught ball anywhere (grepped
  -- 0.1.75), so we do: pokemon.caught fires with the live mon table and
  -- the ball id (BattleState.lua:4470), and arbitrary mon fields
  -- persist through save/load (SaveSerializer is a generic recursive
  -- dump; precedent: snag_quest's mon.snagged).  Mons caught before
  -- this version installed have no field and default to POKE_BALL --
  -- canon enough, and self-corrects as the party turns over.
  -- ------------------------------------------------------------------
  --
  -- A ball with a RESOLVER has no fixed colour, so the ball id alone is not
  -- enough to redraw it later: "what colour was this caught in" has to be
  -- answered now, while the context that decided it still exists.  A
  -- KECLEON BALL caught against a forest is a forest colour forever, and
  -- the Center is a room with nothing to camouflage against.
  --
  -- So the resolved answer is snapshotted onto the mon beside the ball id,
  -- on both generations:
  --   mon.caughtBallColor   -- Gen 1: the {body,accent,line} entry
  --   mon.caughtBallPalette -- Gold:  the PAL_BATTLE_OB_* name
  -- Only written for balls that actually have a resolver / a Gold palette,
  -- so a normal ball adds no bytes to the save.
  --
  -- The resolver is asked once more here rather than reusing the throw
  -- cache, because the catch may resolve after the chain cleared it.  That
  -- assumes a resolver is stable within one battle -- true for anything
  -- keyed on the opponent or the terrain, which is what "camouflage" means.
  mod.events:on("pokemon.caught", function(p)
    if not (p and p.mon and p.ball) then return end
    if p.mon.caughtBall == nil then p.mon.caughtBall = p.ball end
    -- Pin ONLY for a resolver.  0.1.42 and earlier also pinned when the ball
    -- had a saved player override, which froze that colour onto the mon: the
    -- player then edited POKE BALL in the editor and every mon already caught
    -- in one kept the old colour in the Center, while the starter (never
    -- caught, so never pinned) tracked the edit and looked like the odd one
    -- out.  A static override needs no pin -- resolveEntry consults
    -- savedEntry first, so a live lookup already returns it, and it stays
    -- live when the player edits it again.
    if p.mon.caughtBallColor == nil and RESOLVERS[p.ball] then
      local entry = resolveEntry(p.ball, { ball = p.ball, surface = "catch",
                                           battle = p.battle, mon = p.mon,
                                           game = p.game or gameRef })
      if entry then
        -- a copy, not the resolver's table: it is theirs and may be reused
        p.mon.caughtBallColor = entryCopy(entry)
      end
    end
    -- Same rule on Gold: a saved override resolves live through the wrapped
    -- ballPalette, so pinning it only makes a later edit invisible.
    if p.mon.caughtBallPalette == nil and p.mon.caughtBallPaletteRow == nil
       and goldPinFor then
      local name, row = goldPinFor(p.ball, p.mon, p.battle)
      -- a SYMBOLIC name (PAL_BATTLE_OB_ENEMY) means "whatever is in front of
      -- you", which is meaningless once the battle is over -- pin the
      -- resolved colours instead.  A plain name pins as a name: smaller, and
      -- it keeps following its mod if that mod retunes the palette later.
      if row then p.mon.caughtBallPaletteRow = row
      elseif name then p.mon.caughtBallPalette = name end
    end
  end)

  mod.events:on("game.ready", function(p)
    gameRef = p and p.game
    -- A different save and possibly a different generation: the override
    -- cache, the ball art and the one-shot failure latch are all derived
    -- from the boot that just ended and none of them may outlive it.
    invalidateOverrides()
    resetBallArt()
    artFailed = false
    seedFailed = {}
  end)

  for _, ev in ipairs({ "save.loaded", "save.created" }) do
    mod.events:on(ev, function()
      invalidateOverrides()
    end)
  end

  -- ------------------------------------------------------------------
  -- The draw seam.  fxHeal is a LOCAL closure inside
  -- OverworldState:drawWorld (OverworldController.lua:4522), so it
  -- cannot be wrapped, and drawWorld push/pops transforms internally so
  -- drawing after it returns lands in the wrong space.  Instead: wrap
  -- drawWorld, and ONLY while self.healAnim exists, temporarily shim
  -- love.graphics.draw.  The shim recognizes the ball draws exactly --
  -- image == self.healMachineImg AND quad == self.healMachineQuads[2]
  -- (the ball quad; [1] is the monitor) -- counts them, and the i-th
  -- ball is party slot i (stepHealAnim lights balls in party order).
  -- Around just those draws it applies a PaletteFX palette built from
  -- our color table, exactly the mechanism the machine's own jingle
  -- flash uses (fxHeal sends permuted GRAYS through the same shader).
  --
  -- The shim exists only for the few seconds the heal anim runs, and is
  -- restored via pcall even if vanilla throws.
  --
  -- Shade-slot mapping (TODO/CONFIRM on first screenshot): assumed
  -- shade0 = white highlight (kept), shade1 = accent, shade2 = body,
  -- shade3 = dark outline (body darkened).  If balls come out inverted,
  -- swap accent/body here -- same fix as battle 0.1.0 -> 0.1.1.
  -- ------------------------------------------------------------------
  local OverworldState = require("src.world.OverworldController")

  -- copy of the machine's flash beat map (a local in OverworldController:
  -- FlashSprite8Times swaps the two middle shades in place)
  local HEAL_FLASH_MAP = { [0] = 0, [1] = 2, [2] = 1, [3] = 3 }

  local function ballPalette(c, flashed)
    -- TODO/CONFIRM: `line` is deliberately NOT used here yet.  The obvious
    -- move is to feed it into this darkest slot so the machine and the
    -- toss agree, but the machine draws a DIFFERENT sprite (the heal
    -- machine sheet's ball quad, not the anim tilesheet), and this path's
    -- whole shade-slot mapping is still unconfirmed on device -- so what
    -- shade 3 actually covers there is a guess, and a band and an outline
    -- are not the same region.  Confirm the mapping from a screenshot
    -- first, then decide.  Until then the machine keeps the darkened body
    -- it has always used and nothing about it changes in 0.1.15.
    local dark = { math.floor(c.body[1] * 0.35),
                   math.floor(c.body[2] * 0.35),
                   math.floor(c.body[3] * 0.35) }
    local pal = { PaletteFX.GRAYS[1], c.accent, c.body, dark }
    if flashed then pal = PaletteFX.permute(pal, HEAL_FLASH_MAP) end
    return pal
  end

  -- Capability gate, not a version check: on a Gen 2 boot this require
  -- resolves to the adapter facade, where drawWorld has no backing and
  -- reads nil (gen2check MK404).  Installing over it would write a wrapper
  -- nothing calls and stash a nil "original", so skip it entirely and
  -- leave the Center alone there.  Gold's heal machine is a different
  -- screen with its own seam, which the Gold block at the bottom of this
  -- file wraps instead.
  --
  -- gen2check STILL reports MK404 on the two lines inside this `if`, and
  -- the finding is a false positive: the branch genuinely does not run on
  -- Gold.  MEASURED on v0.1.79, so the next audit does not have to re-run
  -- it -- this is not "we think it cannot be fixed", it is tested:
  --
  --   * guard detection is PER-LINE syntax, not block-level
  --     (tools/modkit.py:2652): the member must be immediately followed by
  --     and/or/then/)/~=/== , or immediately preceded by if/and/or/not.
  --   * spelling the READ as `... = OverworldState.drawWorld or nil` DOES
  --     satisfy it and drops that line to a warning.
  --   * the WRITE cannot be satisfied at all.  `X.y = ...` matches neither
  --     shape, and there is no legal spelling of "wrap this function" that
  --     does.  Aliasing does not help either: the scanner follows the
  --     module through locals and bracket indexes.
  --   * so the best reachable result is 1 error instead of 2, still FAIL.
  --     Not worth redundant `or nil` noise inside a block that has already
  --     type-checked the member.
  --
  -- Which leaves it a tooling gap, not a defect here.  Do NOT rewrite this
  -- into a dynamic index to silence it: that turns the finding into an
  -- `unresolved:` note and hides the next REAL one at this site.
  --
  -- There is also no alternative seam.  fxHeal is a local closure inside
  -- drawWorld, and no world/heal hook exists on either generation
  -- (grepped Runtime.call across src/ at 0.1.79), so wrapping drawWorld is
  -- the only Gen 1 route.  Gold has its own seam, wrapped at the bottom of
  -- this file.
  if type(OverworldState.drawWorld) == "function" then
  OverworldState._pbcOriginals = OverworldState._pbcOriginals
    or { drawWorld = OverworldState.drawWorld }
  local vanillaDrawWorld = OverworldState._pbcOriginals.drawWorld
  OverworldState.drawWorld = function(self, ...)
    local ha = self.healAnim
    if not (ha and PaletteFX.mode == "redpp"
            and mod.options:get("enabled")
            and mod.options:get("center_balls")) then
      return vanillaDrawWorld(self, ...)
    end

    local lg = love.graphics
    local vanillaDraw = lg.draw
    local ballIndex = 0
    lg.draw = function(img, quad, ...)
      if img ~= nil and img == self.healMachineImg
         and self.healMachineQuads and quad == self.healMachineQuads[2] then
        ballIndex = ballIndex + 1
        local party = gameRef and gameRef.save and gameRef.save.party
        local mon = party and party[ballIndex]
        local ball = (mon and mon.caughtBall) or "POKE_BALL"
        -- A player override is LIVE and outranks the snapshot, so editing a
        -- ball repaints every mon already caught in one -- including mons
        -- carrying a stale pin written by 0.1.42 or earlier.  Below it, the
        -- snapshot: a dynamic ball's colour was decided at catch.
        -- The pin is trusted only for a ball that actually HAS a resolver.
        -- 0.1.42 and earlier also pinned static overrides, so a save can carry
        -- a frozen colour for an ordinary ball; honouring it would make the
        -- old colour reappear the moment the player pressed RESTORE DEFAULT.
        local c = savedEntry(ball)
          or (RESOLVERS[ball] and mon and mon.caughtBallColor)
          or resolveEntry(ball, { ball = ball, surface = "center",
                                  mon = mon, game = gameRef })
        if not c then warnMissingColor(ball) end
        if c then
          local sh = PaletteFX.shader()
          if sh then
            local prev = lg.getShader()
            PaletteFX.sendColors(sh, ballPalette(c, not ha.visible))
            lg.setShader(sh)
            vanillaDraw(img, quad, ...)
            lg.setShader(prev)
            return
          end
        end
      end
      return vanillaDraw(img, quad, ...)
    end

    local ok, err = pcall(vanillaDrawWorld, self, ...)
    lg.draw = vanillaDraw
    if not ok then error(err) end
  end
  end -- drawWorld capability gate

  -- ------------------------------------------------------------------
  -- GOLD: the heal machine (0.1.22)
  --
  -- Gold normally colours a ball THROW itself from the cart's own
  -- ball_colors.asm (src/ui/gen2/BattleState.lua:2672). The editor now
  -- supplies a private palette row only when the player saved an override.
  -- The Pokemon Center remains the other gap: World:drawHealAnim paints
  -- every ball through ONE palette
  -- (src/world/gen2/World.lua:6288-6327), so a party of six lands six
  -- identical lights whatever caught them.
  --
  -- Three things make this cheap, all verified rather than assumed:
  --   * `pokemon.caught` fires on Gold with the SAME name and the same
  --     payload keys, `ball` included -- the engine says so in as many
  --     words at src/ui/gen2/BattleState.lua:2283-2295 ("one subscription
  --     covers both games").  So the mon.caughtBall handler above already
  --     works there, unchanged, with no branch.
  --   * Gen 2 saves through the same generic SaveSerializer
  --     (src/core/gen2/Save.lua:11), so the field persists as it does on
  --     Red.
  --   * The balls are drawn one per party member in party order, through a
  --     stable quad identity -- the same shape the Gen 1 shim above keys
  --     off, so the technique carries over.
  --
  -- The colour comes from the ENGINE, not from the COLORS table above:
  -- ballPalette(id) names a palette and gen2Palettes.battleObjects holds
  -- it.  That is deliberate and it is the whole reason this is cheap --
  -- the Center then matches what the throw actually looked like, for
  -- native balls AND for any mod ball whose own mod registered a palette
  -- (Too Many Balls, mod id kanto_balls, 0.4.2+ -- it owns that wrap,
  -- declares exports.owns.ballPalettesGen2 and exposes
  -- registerBallPalette).  One
  -- source of truth, no second colour table to drift, and no coordination
  -- between the two mods.  A ball nobody registered throws grey and lights
  -- grey, which is correct: the fix is to register it, and that fixes
  -- both at once.
  -- ------------------------------------------------------------------
  local function installGoldCenter(game)
    local okGP, GbcPalette = pcall(require, "src.render.GbcPalette")
    local okW, World = pcall(require, "src.world.gen2.World")
    local okBS, BS2 = pcall(require, "src.ui.gen2.BattleState")
    if not (okGP and okW and okBS
            and type(World) == "table"
            and type(World.drawHealAnim) == "function"
            and type(BS2) == "table"
            and type(BS2.ballPalette) == "function") then
      Runtime.reportError("pokeball_colors",
        "Gold Center: seam missing, balls stay uncoloured")
      return
    end

    -- ballPalette is written as a method but reads nothing off self
    -- (src/ui/gen2/BattleState.lua:2101).  kanto_balls wraps it, and we
    -- WANT its answer, so call through rather than reimplementing the
    -- table -- with a dummy self, and in pcall, because that wrap is
    -- another mod's code and may not share the assumption.
    local okPal, Palettes = pcall(require, "src.world.gen2.Palettes")

    -- `self` matters: Too Many Balls' KECLEON BALL answers
    -- "PAL_BATTLE_OB_ENEMY" when `self.battle.enemy` exists, and its own
    -- green otherwise.  Passing a bare {} asks the question with the
    -- context removed, which is how 0.1.25 pinned every Kecleon catch as
    -- green.  Hand it something shaped like the screen instead.
    local function nameFor(ballId, battle)
      local okName, name = pcall(BS2.ballPalette, { battle = battle }, ballId)
      if okName and type(name) == "string" then return name end
      return nil
    end

    local function rowForName(name)
      local set = game.data and game.data.gen2Palettes
        and game.data.gen2Palettes.battleObjects
      local row = name and set and set[name]
      if type(row) == "table" and #row > 0 then return row end
      return nil
    end

    -- A player override becomes a private battle-object palette row. Returning
    -- its name from the existing ballPalette seam makes native and mod-added
    -- balls use the same saved scheme without changing either ball record.
    local CUSTOM_GOLD_PREFIX = "PBC_CUSTOM_"
    local function customGoldPalette(ballId)
      local entry = savedEntry(ballId)
      -- 0.1.52: with nothing saved, the cart's OWN balls take this mod's
      -- colourway rather than the cart's.  That is the point of the mod and
      -- it is what the option name promises; before this it only ever
      -- decorated the Center and left every Gold throw alone.  Scoped to
      -- BALL_PRESETS -- the thirteen cart balls -- so a ball another mod
      -- added keeps its author's registered palette.  Too Many Balls
      -- declares exports.owns.ballPalettesGen2; overriding it unasked would
      -- cross that line.
      if not entry and assertsGoldDefault(ballId) then
        entry = entryFromPreset(cartDefaultPreset(ballId))
      end
      if not entry then return nil end
      local third = entry.line or entry.outline or entry.body
      local name = CUSTOM_GOLD_PREFIX .. tostring(ballId)
      local set = game.data and game.data.gen2Palettes
        and game.data.gen2Palettes.battleObjects
      if not set then return nil end
      -- Write only on a real change.  drawHealAnim asks nameFor once per ball
      -- per frame and reaches this, so an unconditional assignment rewrote
      -- shared engine palette data at frame rate -- and made a question
      -- ("what colour is this ball?") mutate the thing being asked about,
      -- which goldSeed and the editor both call expecting only an answer.
      local want = {
        { 255, 255, 255 }, rgbCopy(entry.accent),
        rgbCopy(entry.body), rgbCopy(third),
      }
      local have = set[name]
      local same = type(have) == "table" and #have == #want
      if same then
        for i = 1, #want do
          local a, b = have[i], want[i]
          if type(a) ~= "table" or a[1] ~= b[1] or a[2] ~= b[2]
             or a[3] ~= b[3] then
            same = false
            break
          end
        end
      end
      if not same then set[name] = want end
      return name
    end

    BS2._pbcEditorOriginals = BS2._pbcEditorOriginals
      or { ballPalette = BS2.ballPalette }
    local vanillaGoldBallPalette = BS2._pbcEditorOriginals.ballPalette
    -- goldSeed reads ORIGINAL through this, never through the live member
    goldBallPaletteBase = vanillaGoldBallPalette
    local bypassCustom = false
    BS2.ballPalette = function(self, ballId)
      return (not bypassCustom and customGoldPalette(ballId))
        or vanillaGoldBallPalette(self, ballId)
    end

    -- What to remember about a ball at the moment it catches something.
    --
    -- Two shapes come back from ballPalette.  A plain name indexes
    -- battleObjects and is pinned as-is.  The SYMBOLIC ones the engine
    -- special-cases -- PAL_BATTLE_OB_ENEMY / _PLAYER -- are not in that
    -- table at all; objPalette resolves them against the LIVE battle
    -- (BattleAnimView.lua:95-103).  A Pokemon Center has no battle, so a
    -- pinned symbolic name would draw unpaletted.  Resolve it here, while
    -- the answer still exists -- and the thing it refers to is precisely
    -- the mon being caught, which is why this reads so naturally: a
    -- KECLEON BALL that caught a PIKACHU is Pikachu-coloured forever.
    goldPinFor = function(ballId, mon, battle)
      local hadOverride = savedEntry(ballId) ~= nil
      bypassCustom = true
      local name = nameFor(ballId, battle)
      bypassCustom = false
      if not name then return nil, nil end
      -- NEVER pin a row this mod owns.  0.1.38 snapshotted it, reasoning that
      -- a custom row is mutable while the player edits it -- but that predates
      -- the rule 0.1.43 settled on and 0.1.53 finished: a colour this mod
      -- controls is LIVE, and only a resolver's answer is pinned.
      --
      -- Since 0.1.52 the name can be PBC_CUSTOM_ with NOTHING saved, because
      -- gen2_recolor asserts the cart balls' default. The catch handler lets
      -- goldPinFor run in that case (savedEntry is nil), so the asserted
      -- colour was frozen onto the mon as a row. Pressing RESTORE then made
      -- savedEntry nil again while the frozen row still outranked the live
      -- lookup, and that Pokemon's heal-machine ball kept a colour nothing
      -- else in the game was using.
      if name:sub(1, #CUSTOM_GOLD_PREFIX) == CUSTOM_GOLD_PREFIX then
        return nil, nil
      end
      if rowForName(name) then
        if hadOverride then return nil, nil end
        return name, nil
      end
      if okPal and Palettes and Palettes.monColors and mon and mon.species then
        local row = Palettes.monColors(game.data and game.data.gen2Palettes,
                                       mon.species, mon.shiny)
        if type(row) == "table" and #row > 0 then return nil, row end
      end
      if hadOverride then return nil, nil end
      return name, nil
    end

    World._pbcOriginals = World._pbcOriginals or {}
    World._pbcOriginals.drawHealAnim = World._pbcOriginals.drawHealAnim
      or World.drawHealAnim
    local vanillaDrawHeal = World._pbcOriginals.drawHealAnim
    World.drawHealAnim = function(self, ...)
      local ha = self.healAnim
      if not (ha and mod.options:get("enabled")
              and mod.options:get("center_balls")) then
        return vanillaDrawHeal(self, ...)
      end

      -- the machine's own flash: eight rotations of the OBJ palette, which
      -- the engine folds in as an rBGP-style byte.  Rebuilt here from the
      -- same rotation so a recoloured ball flashes with the rest instead
      -- of sitting still through the jingle (World.lua:6309-6312).
      local byte = 0
      for i = 0, 3 do byte = byte + ((i + ha.rotation) % 4) * (4 ^ i) end

      local lg = love.graphics
      local vanillaDraw = lg.draw
      local ballIndex = 0
      lg.draw = function(img, quad, ...)
        local quads = self.healMachineQuads
        if img ~= nil and img == self.healMachineImage
           and quads and quad == quads.ball then
          ballIndex = ballIndex + 1
          local party = game.save and game.save.party
          local mon = party and party[ballIndex]
          -- A player override is LIVE and outranks the pin (same rule as the
          -- Gen 1 Center above), so an edit reaches mons already caught and
          -- heals a stale pin left by 0.1.42 or earlier.  Then the pinned
          -- name, then a live lookup for older catches.
          local ballId = (mon and mon.caughtBall) or "POKE_BALL"
          -- A pinned NAME beginning with the custom prefix is a static
          -- override frozen by 0.1.42 or earlier, not a dynamic ball's
          -- answer; drop it so RESTORE DEFAULT cannot bring it back.  A
          -- pinned ROW is only ever written for a symbolic palette, which
          -- genuinely is "the colour it was caught with".
          local pinnedName = mon and mon.caughtBallPalette
          if pinnedName
             and pinnedName:sub(1, #CUSTOM_GOLD_PREFIX) == CUSTOM_GOLD_PREFIX then
            pinnedName = nil
          end
          local row = (savedEntry(ballId) and rowForName(nameFor(ballId, nil)))
            or (mon and mon.caughtBallPaletteRow)
            or rowForName(pinnedName or nameFor(ballId, nil))
          if row and GbcPalette.available() then
            local prev = lg.getShader()
            GbcPalette.useRaw(
              GbcPalette.remap(GbcPalette.resolve(row), byte))
            vanillaDraw(img, quad, ...)
            lg.setShader(prev)
            return
          end
        end
        return vanillaDraw(img, quad, ...)
      end

      local ok, err = pcall(vanillaDrawHeal, self, ...)
      lg.draw = vanillaDraw
      if not ok then error(err) end
    end

    -- Elm's three starter balls share SPRITE_POKE_BALL. Their stable native
    -- object-event indices distinguish them: 3 Cyndaquil, 4 Totodile, 5
    -- Chikorita. Bake a native OBJ palette without mutating map data.
    local elmBallPalette = {
      [3] = "PAL_OW_RED",
      [4] = "PAL_OW_BLUE",
      [5] = "PAL_OW_GREEN",
    }
    if okPal and Palettes
       and type(World.applySpritePalette) == "function" then
      World._pbcOriginals.applySpritePalette =
        World._pbcOriginals.applySpritePalette or World.applySpritePalette
      local vanillaApplySpritePalette = World._pbcOriginals.applySpritePalette
      World.applySpritePalette = function(self, entity)
        local map = self.map
        local def = entity and entity.def
        local paletteName = map and map.id == "ELMS_LAB"
          and def and def.sprite == "SPRITE_POKE_BALL"
          and elmBallPalette[def.index]
        if mod.options:get("enabled") and paletteName
           and self.palettes and entity.sprite then
          local daytime = self.daytime or "DAY"
          local set = Palettes.objectSet(self.palettes, daytime)
          local slot = Palettes.OW_PALETTE_ID[paletteName]
          local colors = set and slot and set[slot]
          if colors then
            entity.sprite:setObjPalette(colors,
              ("pbc:elm:%s:%s"):format(daytime, paletteName))
            return
          end
        end
        return vanillaApplySpritePalette(self, entity)
      end
    else
      Runtime.reportError("pokeball_colors",
        "Gold starters: overworld palette seam missing")
    end

    -- Vanilla `_CGB_Pokepic` deliberately uses the map's grey ramp. Give
    -- every Gold pokepic its species' native palette instead. This keeps
    -- mod-authored starter selectors (Trainer Journey is the first) from
    -- needing a hard-coded species list or a dependency on this mod.
    if okPal and Palettes and type(Palettes.monColors) == "function"
       and type(World.showPokePic) == "function" then
      World._pbcOriginals.showPokePic = World._pbcOriginals.showPokePic
        or World.showPokePic
      local vanillaShowPokePic = World._pbcOriginals.showPokePic
      World.showPokePic = function(self, speciesIndex)
        vanillaShowPokePic(self, speciesIndex)
        local id = self.pokePicName
        if mod.options:get("enabled") and id then
          self.pokePicColors = Palettes.monColors(self.palettes, id, false)
            or self.pokePicColors
        end
      end
    else
      Runtime.reportError("pokeball_colors",
        "Gold starters: preview palette seam missing")
    end

    -- ----------------------------------------------------------------
    -- 0.1.78: three more places show a ball's own colours 
    -- : the party balls at the start
    -- of a battle, the caught ball on the summary's third page, and the
    -- picture in the Pack's BALLS pocket.  Display only; nothing is saved.
    -- ----------------------------------------------------------------

    -- A party member's battle-object palette row: the Center's own order
    -- (live override, then the catch-time pin, then a live lookup), so all
    -- four places agree on what colour a given Pokemon's ball is.
    local function rowForMon(mon)
      local ballId = (mon and mon.caughtBall) or "POKE_BALL"
      local pinnedName = mon and mon.caughtBallPalette
      if pinnedName
         and pinnedName:sub(1, #CUSTOM_GOLD_PREFIX) == CUSTOM_GOLD_PREFIX then
        pinnedName = nil
      end
      return (savedEntry(ballId) and rowForName(nameFor(ballId, nil)))
        or (mon and mon.caughtBallPaletteRow)
        or rowForName(pinnedName or nameFor(ballId, nil))
    end

    -- The thrown ball's own 16x16 art in a colour entry, drawn true-colour
    -- the way the editor's preview is (shader cleared; Gen 2 has no replay).
    local function drawBallArt(entry, x, y, scale)
      local art = entry and previewBallArt
        and previewBallArt(game, entry, true, true)
      if not art then return false end
      local G = love.graphics
      local prev = G.getShader()
      G.setShader()
      G.setColor(1, 1, 1, 1)
      art:setFilter("nearest", "nearest")
      G.draw(art, x, y, 0, scale or 1, scale or 1)
      G.setShader(prev)
      return true
    end

    -- The goldSeed mapping: battle-object rows hold accent, body, outline in
    -- colours 2..4.
    local function entryForRow(row)
      if type(row) ~= "table" or not (row[2] and row[3] and row[4]) then
        return nil
      end
      return { accent = row[2], body = row[3], third = row[4] }
    end

    local drawFailed = {}
    local function drawFail(where, err)
      if drawFailed[where] then return end
      drawFailed[where] = true
      Runtime.reportError("pokeball_colors",
        where .. ": " .. tostring(err))
    end

    -- (1) Party balls.  BattleHud:drawBallRow (src/ui/gen2/BattleHud.lua:368
    -- at v0.4.8) draws six tiles through self:drawTile with ONE palette,
    -- PAL_BATTLE_OB_YELLOW.  The tile choice (normal / statused / fainted /
    -- empty) is a local we cannot reach, so the row runs as vanilla with
    -- drawTile swapped for the call: each "balls" tile gets its Pokemon's
    -- row.  Only the player's row (step > 0, BattleState.lua:4820); the
    -- foe's (step -1) stays yellow, and so do eggs and empty slots.
    local okHud, BattleHud = pcall(require, "src.ui.gen2.BattleHud")
    if okHud and type(BattleHud) == "table"
       and type(BattleHud.drawBallRow) == "function" then
      BattleHud._pbcOriginals = BattleHud._pbcOriginals
        or { drawBallRow = BattleHud.drawBallRow }
      local vanillaBallRow = BattleHud._pbcOriginals.drawBallRow
      BattleHud.drawBallRow = function(self, party, tx, ty, step)
        if not (mod.options:get("enabled") and type(party) == "table"
                and (tonumber(step) or 0) > 0
                and type(self.drawTile) == "function") then
          return vanillaBallRow(self, party, tx, ty, step)
        end
        local own = rawget(self, "drawTile")
        local drawTile = self.drawTile
        local slot = 0
        self.drawTile = function(hud, key, first, tile, x, y, colors, mirror)
          if key == "balls" then
            slot = slot + 1
            local mon = party[slot]
            if type(mon) == "table" and mon.isEgg ~= true then
              local okRow, row = pcall(rowForMon, mon)
              if okRow and row then colors = row end
            end
          end
          return drawTile(hud, key, first, tile, x, y, colors, mirror)
        end
        local ok, res = pcall(vanillaBallRow, self, party, tx, ty, step)
        rawset(self, "drawTile", own)
        if not ok then error(res, 0) end
        return res
      end
    else
      Runtime.reportError("pokeball_colors",
        "party balls: BattleHud seam missing")
    end

    -- (2) The summary's blue (stats) page: the caught ball.
    -- drawBluePage is the page body (SummaryMenu.lua:1296-1297), never
    -- reached for an egg (drawPanel takes drawEggPage first).
    -- 0.1.83: the ball moved from beside OT/ (tile 4,12) to the top panel,
    -- left of the page squares.  UI Theme lifts OT/ and puts ABILITY/ on
    -- row 11 whenever Modern Battles names an ability (UI-Theme/main.lua:
    -- 771-795), so the old spot covered the ability.  The top panel is clear
    -- of the stat text of every mod tested with it.
    -- Ball pixels land at x 82-93, y 44-55 (the 16x16 art sits at +2,+4).
    local SUMMARY_BALL_X, SUMMARY_BALL_Y = 80, 40
    local okSum, Summary = pcall(require, "src.ui.gen2.SummaryMenu")
    if okSum and type(Summary) == "table"
       and type(Summary.drawBluePage) == "function" then
      Summary._pbcOriginals = Summary._pbcOriginals
        or { drawBluePage = Summary.drawBluePage }
      local vanillaBlue = Summary._pbcOriginals.drawBluePage
      Summary.drawBluePage = function(self, ...)
        local res = vanillaBlue(self, ...)
        local mon = self.mon
        -- _mbView: Modern Battles' SELECT views (IVs/EVs, DVs/STAT EXP,
        -- Modern-Battles/lib/rules/stat_judge.lua:123-146) replace the page
        -- body; the ball was stamped over their stat rows.
        if mod.options:get("enabled") and type(mon) == "table"
           and mon.isEgg ~= true and self._mbView == nil then
          local ok, err = pcall(function()
            drawBallArt(entryForRow(rowForMon(mon)), SUMMARY_BALL_X,
              SUMMARY_BALL_Y, 1)
          end)
          if not ok then drawFail("summary ball", err) end
        end
        return res
      end
    else
      Runtime.reportError("pokeball_colors",
        "summary ball: SummaryMenu seam missing")
    end

    -- (3) The Pack's BALLS pocket: the bag picture (5x3 tiles at (0,3),
    -- PackGfx.lua:129-138) shows the highlighted ball instead, in the colours
    -- the editor shows for it.  The picture's cells are first repainted with
    -- the left column's own pattern tile in the column's palette (the bag's
    -- cells carry the green bag palette, :14-17), then the ball goes on top
    -- at 2x, which fills the picture's 24-pixel height.  CANCEL keeps the bag.
    local okPack, PackMenu = pcall(require, "src.ui.gen2.PackMenu")
    if okPack and type(PackMenu) == "table"
       and type(PackMenu.drawPanel) == "function" then
      PackMenu._pbcOriginals = PackMenu._pbcOriginals
        or { drawPanel = PackMenu.drawPanel }
      local vanillaPackPanel = PackMenu._pbcOriginals.drawPanel
      PackMenu.drawPanel = function(self, ...)
        local res = vanillaPackPanel(self, ...)
        if not mod.options:get("enabled") then return res end
        local ok, err = pcall(function()
          local pocket = self.pocket and self:pocket()
          if not (pocket and pocket.id == "BALL") then return end
          if self.isCancel and self:isCancel() then return end
          local entry = self.rows and self.rows[self.index]
          local itemId = entry and entry.id
          if not itemId then return end
          local ballEntry = editableEntry(itemId)
          local art = ballEntry and previewBallArt
            and previewBallArt(game, ballEntry, true, true)
          if not art then return end
          local pg = self.gfx
          local meta = pg and pg.gfx
          local menuImage = pg and pg.image and pg:image("menu")
          if not (meta and menuImage) then return end
          local wide = meta.menuTilesWide or 16
          local quad = pg:quad(menuImage, wide, meta.backgroundTile or 0x24)
          local colors = pg:colorsAt(0, 1)
          local G = love.graphics
          local function cover()
            for ty = 3, 5 do
              for tx = 0, 4 do G.draw(menuImage, quad, tx * 8, ty * 8) end
            end
          end
          G.setColor(1, 1, 1, 1)
          if colors and GbcPalette.available() then
            GbcPalette.with(colors, cover)
          else
            cover()
          end
          -- The art's ball is x 2..13, y 4..15 of its 16x16 frame; at 2x that
          -- is 24x24, centred in the 40x24 picture at (8, 24).
          drawBallArt(ballEntry, 8 - 4, 24 - 8, 2)
          -- Gold/Silver put the item submenu at column 0 over the bag
          -- picture (PackMenu.lua:1159-1178); vanilla already drew its
          -- overlays, so draw them again on top of the ball. drawOverlays
          -- guards submenu/quantity/yes-no itself (PackMenu.lua:1195).
          if self.drawOverlays then self:drawOverlays() end
        end)
        if not ok then drawFail("pack ball", err) end
        return res
      end
    else
      Runtime.reportError("pokeball_colors",
        "pack ball: PackMenu seam missing")
    end

    -- Bug-Catching Contest catches branch to contestCatch before
    -- pokemon.caught (BattleState.lua:3738) and collectCaughtMon hands the
    -- kept mon to party or box (BugContest.lua:737). Stamp PARK_BALL before
    -- collectCaughtMon so boxed catches keep it too.
    local okBug, BugContest = pcall(require, "src.core.gen2.BugContest")
    if okBug and type(BugContest) == "table"
       and type(BugContest.collectCaughtMon) == "function" then
      BugContest._pbcOriginals = BugContest._pbcOriginals
        or { collectCaughtMon = BugContest.collectCaughtMon }
      local vanillaCollect = BugContest._pbcOriginals.collectCaughtMon
      BugContest.collectCaughtMon = function(save, ...)
        local mon = BugContest.caughtMon and BugContest.caughtMon(save)
        if type(mon) == "table" and mon.caughtBall == nil then
          mon.caughtBall = "PARK_BALL"
        end
        return vanillaCollect(save, ...)
      end
    end

    mod.log:info("pokeball_colors: Gold colouring installed")
  end

  -- Capability, not a version name: gen2Palettes existing IS the Gen 2
  -- boot, and it is the very table the colours are read out of.  game.ready
  -- is the first point game.data is populated.
  mod.events:on("game.ready", function(p)
    local game = p and p.game
    if game and game.data and game.data.gen2Palettes then
      installGoldCenter(game)
    end
  end)

  mod.log:info("pokeball_colors %s loaded", VERSION)
end
