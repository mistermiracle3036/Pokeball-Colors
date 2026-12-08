-- REQUESTS 2311: Gen 1 BALLS list (COLORS / SEALS, contract "Shared BALLS row
-- on the PC") must pass noSound = true to Menu.new so it stays silent inside
-- Bill's PC, matching engine src/ui/BoxMenu.lua and pokeball_seals 0.6.19.
-- Run from the repo root: luajit tests/balls_list_sound_test.lua
local function stub()
  return setmetatable({}, { __index = function(t, k)
    local v = function() return stub() end
    rawset(t, k, v)
    return v
  end, __call = function() return stub() end })
end

local menuOpts
table.insert(package.loaders, 2, function(name)
  if name == "src.core.GameVersion" then
    return function() return { generation = function() return 1 end,
      get = function() return "red" end, isGold = function() return false end } end
  end
  if name == "src.ui.Menu" then
    return function() return { new = function(_, _, opts)
      menuOpts = opts
      return {}
    end } end
  end
  if name:match("^src%.") then return function() return {} end end
end)

local hooks = {}
local mod = stub()
mod.id = "pokeball_colors"
mod.exports = {}
mod.find = function() return nil end
mod.options = {
  define = function() end,
  get = function(_, k)
    if k == "editor_entry" then return "pc" end
    return true
  end,
}
mod.save = { get = function() return nil end, set = function() end }
mod.hooks = { wrap = function(_, name, fn) hooks[name] = fn end }
mod.content = setmetatable({}, { __index = function()
  return { register = function() end, patch = function() end }
end })
mod.events = { on = function() end }
mod.world = {}
mod.log = { info = function() end }
mod.ui = { insertBefore = function(items, _, item) items[#items + 1] = item return items end }

assert(loadfile("main.lua"))()(mod)
local wrap = assert(hooks["ui.pc.items"], "no ui.pc.items wrap")

local fails, checks = 0, 0
local function check(cond, what)
  checks = checks + 1
  if not cond then fails = fails + 1; print("  FAIL " .. what) end
end

local seals = { key = "pokeball_seals", label = "SEALS", open = function() end }
local out = wrap(function(_, rows) return rows end, {},
  { { id = "balls", label = "BALL SEALS", ballTools = { seals } } })
local row = out[1]
check(#row.ballTools == 2, "Colors joined the row")
local pushed = 0
local game = { stack = { push = function() pushed = pushed + 1 end } }
row.onSelect(nil, game)
check(pushed == 1 and menuOpts ~= nil, "the BALLS list opened")
check(menuOpts and menuOpts.noSound == true, "the BALLS list is silent (noSound = true)")

print(string.format("%d checks, %d failures", checks, fails))
os.exit(fails == 0 and 0 or 1)
