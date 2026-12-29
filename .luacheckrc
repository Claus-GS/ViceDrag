-- luacheck config: `luacheck .` from this folder
std = "lua54"
max_line_length = 120
exclude_files = {"tools/*", "dist/*", "build/*"}
files["mod/**/*.lua"] = {read_globals = {"vh"}}
files["mod/main.lua"] = {globals = {"vh"}}
files["tests/**/*.lua"] = {globals = {"fake", "vh"}, read_globals = {"test", "eq", "ok", "fails"}, max_line_length = false}
