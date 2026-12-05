local host = rawget(_G, "vim")
local adapter = require(host and "libtmux.runtime.nvim" or "libtmux.runtime.luv")
local mode = assert(os.getenv("LIBTMUX_SETTINGS_CASE"))

local function must(value, err)
    if err then
        error(tostring(err) .. " [" .. (err.code or "unknown") .. "]", 2)
    end
    return value
end

local function rejected(request, code)
    local value, err = request:await()
    assert(value == nil and err and err.code == code, tostring(err))
    assert(err.effect == "not_sent")
end

local function find(records, name)
    for _, record in ipairs(records) do
        if record.name == name then
            return record
        end
    end
    error("missing listing entry: " .. name)
end

local function array_keys(session)
    local name = "status-format"
    local hook = "session-renamed"
    local version = assert(os.getenv("TMUX_DAEMON_VERSION"))
    if version ~= "3.8" and version ~= "next-3.9" then
        rejected(session:get_option(name, { index = "qa" }), "invalid_index")
        rejected(session:set_option(name, "value", { index = "qa" }), "invalid_index")
        rejected(session:unset_option(name, { index = "qa" }), "invalid_index")
        assert(must(session:get_option(name, { index = 0 }):await()).entries[1].index == 0)
        return
    end

    local record = must(session:get_option(name, { index = 0 }):await())
    assert(record.inherited and record.entries[1].value == "first")
    record = must(session:get_option(name):await())
    assert(record.present and record.inherited and #record.entries == 3)
    assert(record.entries[1].index == 0 and record.entries[2].index == "qa")
    assert(record.entries[3].index == "qa label" and record.entries[3].value == "spaced")
    record = find(must(session:list_options():await()), name)
    assert(record.entries[3].index == "qa label")
    record = must(session:get_option(name, { index = "qa label" }):await())
    assert(record.present and #record.entries == 1 and record.entries[1].value == "spaced")
    record = must(session:get_option(name, { index = "absent" }):await())
    assert(not record.present and #record.entries == 0)

    local mixed = {
        entries = {
            { index = "qa label", value = "local" },
            { index = 3, value = "third" },
            { index = "qa", value = "" },
        },
    }
    must(session:set_option(name, mixed):await())
    must(session:set_option(name, " value", { index = "qa label", append = true }):await())
    record = must(session:get_option(name):await())
    assert(not record.inherited and #record.entries == 3 and record.entries[1].index == 3)
    assert(record.entries[2].index == "qa" and record.entries[2].value == "")
    assert(record.entries[3].index == "qa label" and record.entries[3].value == "local value")
    rejected(
        session:set_option(name, { entries = { mixed.entries[1], mixed.entries[1] } }),
        "invalid_index"
    )
    rejected(session:unset_option(name, { index = "03" }), "invalid_index")
    rejected(session:set_option(name, "value", { index = "bad]" }), "invalid_index")
    must(session:unset_option(name, { index = "qa label" }):await())
    record = must(session:get_option(name):await())
    assert(#record.entries == 2 and record.entries[2].index == "qa")

    for _, index in ipairs({ "qa\tlabel", "qa #{session_name}", "qa ##[tag", 4294967295 }) do
        must(session:set_option(name, "literal", { index = index }):await())
        record = must(session:get_option(name, { index = index }):await())
        assert(record.present and record.entries[1].index == index)
        assert(record.entries[1].value == "literal")
        must(session:unset_option(name, { index = index }):await())
        assert(not must(session:get_option(name, { index = index }):await()).present)
    end

    record = must(session:get_hook(hook, { index = "qa label" }):await())
    assert(record.present and record.inherited)
    assert(record.entries[1].source == "display-message -p inherited")
    must(
        session
            :set_hook(hook, { source = "display-message -p local" }, { index = "qa label" })
            :await()
    )
    record = find(must(session:list_hooks():await()), hook)
    assert(#record.entries == 1 and record.entries[1].index == "qa label")
    assert(record.entries[1].source == "display-message -p local")
    must(session:unset_hook(hook, { index = "qa label" }):await())
    record = must(session:get_hook(hook, { index = "qa label" }):await())
    assert(not record.present and #record.entries == 0)
end

local function work(runtime)
    local server = must(runtime
        :connect({
            binary = assert(os.getenv("TMUX_BIN")),
            socket_path = assert(os.getenv("TMUX_SOCKET")),
            config_path = "/dev/null",
        })
        :await())
    local created =
        must(server:new_session({ name = "settings-fixture", argv = { "/bin/cat" } }):await())
    local session, window, pane = created.session, created.window, created.pane
    local sid = session:reference().id
    local global = { scope = "global_session" }
    local bytes = {}
    for byte = 1, 255 do
        bytes[#bytes + 1] = string.char(byte)
    end
    local literal = table.concat(bytes) .. " $TOKEN \\$TOKEN λ雪 %end 1 2 3\n"
    if mode == "scalar_bytes" then
        must(session:set_option("@literal", literal):await())
        local record = must(session:get_option("@literal"):await())
        assert(record.present and not record.inherited and record.value == literal)
        assert(record.scope == "session" and record.target.id == sid)
        record.value, record.target.id = "changed", "$999"
        assert(must(session:get_option("@literal"):await()).value == literal)
        must(session:set_option("@empty", ""):await())
        record = must(session:get_option("@empty"):await())
        assert(record.present and record.value == "")
        must(session:unset_option("@empty"):await())
        record = must(session:get_option("@empty", { inherit = false }):await())
        assert(not record.present and not record.inherited and record.value == nil)
        must(server:set_option("buffer-limit", 23):await())
        assert(must(server:get_option("buffer-limit"):await()).value == 23)
        local listed = must(session:list_options():await())
        assert(find(listed, "@literal").value == literal)
    elseif mode == "colours" then
        must(session:set_option("status-bg", "colour42"):await())
        local palette = must(session:get_option("status-bg"):await())
        assert(palette.present and palette.type == "colour" and palette.value == "colour42")
        local version = os.getenv("TMUX_DAEMON_VERSION")
        if version == "3.8" or version == "next-3.9" then
            local colour = "#{?#{==:a b,a b},red,green}"
            must(window:set_option("cursor-colour", colour):await())
            local record = must(pane:get_option("cursor-colour"):await())
            assert(record.present and record.inherited and record.type == "colour")
            assert(
                record.value == colour,
                ("inherited colour was %q"):format(tostring(record.value))
            )
            local listed = find(must(window:list_options():await()), "cursor-colour")
            assert(listed.present and not listed.inherited and listed.value == colour)
            must(pane:set_option("cursor-colour", ""):await())
            record = must(pane:get_option("cursor-colour", { inherit = false }):await())
            assert(record.present and not record.inherited and record.value == "")
            rejected(pane:set_option("cursor-colour", "red", { append = true }), "invalid_options")
            must(pane:unset_option("cursor-colour"):await())
            assert(must(pane:get_option("cursor-colour"):await()).value == colour)
            must(server:set_option("dark-theme-red", colour):await())
            record = must(server:get_option("dark-theme-red"):await())
            assert(record.present and record.type == "colour" and record.value == colour)
        end
    elseif mode == "scalar_scopes" then
        must(server:set_option("mouse", false, global):await())
        local record = must(session:get_option("mouse"):await())
        assert(record.present and record.inherited and record.value == false)
        must(session:set_option("mouse", true):await())
        assert(must(session:get_option("mouse"):await()).value == true)
        must(session:unset_option("mouse"):await())
        record = must(session:get_option("mouse", { inherit = false }):await())
        assert(not record.present)
        rejected(pane:set_option("mouse", true), "invalid_scope")
        rejected(session:set_option("mouse", true, global), "invalid_scope")
        rejected(server:set_option("mouse", true), "invalid_scope")
        assert(must(server:get_option("mouse", global):await()).value == false)
        must(window:set_option("@level", "window"):await())
        must(pane:set_option("@level", "pane"):await())
        assert(must(window:get_option("@level"):await()).value == "window")
        assert(must(pane:get_option("@level"):await()).value == "pane")
        local listed = must(session:list_options():await())
        assert(find(listed, "mouse").value == false)
    elseif mode == "arrays" then
        local input =
            { entries = { { index = 9, value = literal }, { index = 2, value = "left" } } }
        local request = session:set_option("status-format", input)
        input.entries[1].value = "changed"
        must(request:await())
        local record = must(session:get_option("status-format"):await())
        assert(record.present and not record.inherited and #record.entries == 2)
        assert(record.entries[1].index == 2 and record.entries[1].value == "left")
        assert(record.entries[2].index == 9 and record.entries[2].value == literal)
        must(session:set_option("status-format", ":suffix", { index = 2, append = true }):await())
        record = must(session:get_option("status-format", { index = 2 }):await())
        assert(record.present and #record.entries == 1 and record.entries[1].value == "left:suffix")
        record = must(session:get_option("status-format", { index = 3 }):await())
        assert(not record.present and #record.entries == 0)
        must(session:unset_option("status-format", { index = 2 }):await())
        record = must(session:get_option("status-format"):await())
        assert(#record.entries == 1 and record.entries[1].index == 9)
        must(session:set_option("status-format", { entries = {} }):await())
        record = must(session:get_option("status-format"):await())
        assert(record.present and not record.inherited and #record.entries == 0)
        must(session:unset_option("status-format"):await())
        record = must(session:get_option("status-format", { inherit = false }):await())
        assert(not record.present and record.entries == nil)
        record = must(session:get_option("status-format"):await())
        assert(record.present and record.inherited and #record.entries > 0)
        local original =
            must(server:get_option("window-status-format", { scope = "global_window" }):await())
        must(
            server
                :set_option("window-status-format", "literal", { scope = "global_window" })
                :await()
        )
        assert(must(window:get_option("window-status-format"):await()).value == "literal")
        must(
            server
                :set_option("window-status-format", original.value, { scope = "global_window" })
                :await()
        )
    elseif mode == "array_keys" then
        array_keys(session)
    else
        local input = { commands = { { "set-option", "-t", sid, "@hook_value", literal } } }
        local request = session:set_hook("session-renamed", input, { index = 4 })
        input.commands[1][5] = "changed"
        must(request:await())
        must(session
            :set_hook("session-renamed", {
                commands = { { "set-option", "-t", sid, "@hook_appended", "yes" } },
            }, { append = true })
            :await())
        if mode == "hook_storage" then
            local record = must(session:get_hook("session-renamed"):await())
            assert(record.present and not record.inherited and #record.entries == 2)
            assert(record.entries[1].index == 0 and record.entries[2].index == 4)
            assert(record.entries[2].source:find("set-option", 1, true))
            local canonical = record.entries[2].source
            record.entries[2].source = "changed"
            record = must(session:get_hook("session-renamed", { index = 4 }):await())
            assert(#record.entries == 1 and record.entries[1].source == canonical)
            rejected(
                pane:set_hook("session-renamed", { source = "display-message bad" }),
                "invalid_scope"
            )
            assert(#find(must(session:list_hooks():await()), "session-renamed").entries == 2)
            must(session:unset_hook("session-renamed", { index = 0 }):await())
            record = must(session:get_hook("session-renamed"):await())
            assert(#record.entries == 1 and record.entries[1].index == 4)
            must(
                server
                    :set_hook(
                        "session-renamed",
                        { source = "display-message -p inherited" },
                        global
                    )
                    :await()
            )
            local inherited = must(server:get_hook("session-renamed", global):await())
            assert(inherited.present and not inherited.inherited and #inherited.entries == 1)
            must(session:unset_hook("session-renamed"):await())
            assert(
                not must(session:get_hook("session-renamed", { inherit = false }):await()).present
            )
            record = must(session:get_hook("session-renamed"):await())
            assert(record.present and record.inherited and #record.entries == 1)
            assert(record.entries[1].source == inherited.entries[1].source)
        else
            assert(mode == "hook_execution")
            rejected(
                session:run_hook("session-renamed", { scope = "global_session" }),
                "invalid_options"
            )
            must(session:run_hook("session-renamed"):await())
            assert(must(session:get_option("@hook_value"):await()).value == literal)
            assert(must(session:get_option("@hook_appended"):await()).value == "yes")
            must(session
                :set_hook("@custom_hook", {
                    commands = { { "set-option", "-t", sid, "@custom_value", "custom" } },
                })
                :await())
            local record = must(session:get_hook("@custom_hook"):await())
            assert(record.present and type(record.source) == "string")
            must(session:run_hook("@custom_hook"):await())
            assert(must(session:get_option("@custom_value"):await()).value == "custom")
            must(session:unset_hook("@custom_hook"):await())
            assert(not must(session:get_hook("@custom_hook", { inherit = false }):await()).present)
        end
    end
    must(server:close():await())
    return "public settings " .. mode .. " PASS"
end

if host then
    adapter.start(work, function(value, err)
        if err then
            io.stderr:write(tostring(err), "\n")
            host.cmd("cquit 1")
        else
            io.stdout:write(value, "\n")
            host.cmd("qa!")
        end
    end, { max_active = 1 })
else
    print(must(adapter.run(work, { max_active = 1 })))
end
