local source = assert((...), "give the checker one Lua source file")
local chunk = loadfile(source)
print("done")
os.exit(chunk and 0 or 23)
