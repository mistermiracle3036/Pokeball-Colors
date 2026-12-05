-- Fails when main.lua reads package.loaded / package.preload in code.
-- A mod's `package` is the sandbox's stand-in (engine/src/mods/LegacyCompat.lua
-- packageShim) whose tables are always empty, so such a lookup silently finds
-- nothing on the phone.  0.1.74-0.1.80 shipped two (the Gen 3 heal machine and
-- party screen); the 0.1.80 ChatGPT review caught it.  Use pcall(require, ...).
--
-- Run from the repo root:  luajit tests/no_package_loaded.lua [file]
local path = arg[1] or "main.lua"
local f = assert(io.open(path, "rb"))
local src = f:read("*a")
f:close()

local bad, n = {}, 0
for line in (src .. "\n"):gmatch("(.-)\r?\n") do
  n = n + 1
  local code = line:gsub("%-%-.*$", "")           -- drop the comment part
  if code:find("package%s*%.%s*loaded") or code:find("package%s*%.%s*preload")
     or code:find("package%s*%[") then
    bad[#bad + 1] = ("%s:%d: %s"):format(path, n, line:match("^%s*(.-)%s*$"))
  end
end

if #bad > 0 then
  print("FAIL package.loaded is empty inside the mod sandbox; use pcall(require, name):")
  for _, b in ipairs(bad) do print("  " .. b) end
  os.exit(1)
end
print("PASS no package.loaded lookups in " .. path)
