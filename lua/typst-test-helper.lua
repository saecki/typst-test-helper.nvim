---@class Test
---@field line_idx integer
---@field line_len integer
---@field name string
---@field bundle boolean?
---@field eval boolean?
---@field paged boolean?
---@field html boolean?
---@field pdf boolean?
---@field pdftags boolean?
---@field errors Error[]

---@class Error
---@field msg string
---@field start_col integer
---@field end_col integer

---@class Config
---@field on_attach fun(buf: integer)
---@field programs table<string,string[]>

local M = {}

local cfg = {
    default_program = "identity",
    programs = {
        identity = { "flatpak", "run", "--file-forwarding", "org.gnome.gitlab.YaLTeR.Identity", "@@" },
    }
}


local ns = vim.api.nvim_create_namespace("typst-test-helper")
local diag_ns = vim.api.nvim_create_namespace("typst-test-helper.diagnostic")

---@type table<integer,Test[]>
local cache = {}
---@type integer?
local term_win = nil
---@type integer?
local split_win = nil
---@type string[]
local last_test_args = nil

---@param ... string
local function run_testit(...)
    last_test_args = { ... }

    local cmd = { "cargo", "test", "--workspace", "--test=tests", "--", ... }

    if term_win and vim.api.nvim_win_is_valid(term_win) then
        vim.api.nvim_set_current_win(term_win)
    else
        vim.cmd.split()
        term_win = vim.api.nvim_get_current_win()
    end
    vim.cmd.term(cmd)
    -- Keep scrolling with the command output.
    vim.cmd.normal("G")
end

-- Read the `hashes.txt` of the `format` and get path to old live output.
---@param root_path string
---@param format string
---@param name string
---@param extension string?
---@return string?
local function hash_ref_path(root_path, format, name, extension)
    local hashes_path = vim.fs.joinpath(root_path, string.format("tests/ref/%s/hashes.txt", format))
    for line in io.lines(hashes_path) do
        local n = string.sub(line, 34)
        if name == n then
            local hash = string.sub(line, 1, 32)
            local path = string.format("tests/store/by-hash/%s_%s.%s", hash, name, extension or format)
            return vim.fs.joinpath(root_dir, path)
        end
    end
end

---@param name string
---@return string
---@return string
local function png_paths(name)
    local root_dir = vim.fs.root(0, ".git")
    local ref_path = vim.fs.joinpath(root_dir, string.format("tests/ref/render/%s.png", name))
    local live_path = vim.fs.joinpath(root_dir, string.format("tests/store/render/%s.png", name))
    return ref_path, live_path
end

---@param name string
---@return string?
---@return string
local function svg_paths(name)
    local root_dir = vim.fs.root(0, ".git")
    local ref_path = hash_ref_path(root_dir, "svg", name)
    local live_path = vim.fs.joinpath(root_dir, string.format("tests/store/svg/%s.svg", name))
    return ref_path, live_path
end

---@param name string
---@return string?
---@return string
local function pdf_paths(name)
    local root_dir = vim.fs.root(0, ".git")
    local ref_path = hash_ref_path(root_dir, "pdf", name)
    local live_path = vim.fs.joinpath(root_dir, string.format("tests/store/pdf/%s.pdf", name))
    return ref_path, live_path
end

---@param name string
---@return string?
---@return string
local function pdftags_paths(name)
    local root_dir = vim.fs.root(0, ".git")
    local ref_path = hash_ref_path(root_dir, "pdftags", name, "yml")
    local live_path = vim.fs.joinpath(root_dir, string.format("tests/store/pdftags/%s.yml", name))
    return ref_path, live_path
end

---@param name string
---@return string?
---@return string
local function html_paths(name)
    local root_dir = vim.fs.root(0, ".git")
    local ref_path = hash_ref_path(root_dir, "html", name)
    local live_path = vim.fs.joinpath(root_dir, string.format("tests/store/html/%s.html", name))
    return ref_path, live_path
end

---@param buf integer
local function update(buf)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, true)

    ---@type Test[]
    local tests = {}
    for line_nr, line in ipairs(lines) do
        local test_name, attrs_col, attrs = line:match("^%-%-%- ([%d%w-]+)()([%d%w%s-%(%)]-) %-%-%-$")
        if not test_name then
            goto continue
        end

        ---@type Test
        local test = {
            line_idx = line_nr - 1,
            line_len = #line,
            name = test_name,
            errors = {},
        }

        -- parse test attributes
        local col = attrs_col - 1
        while attrs ~= "" do
            local attr, end_pos = attrs:match("^ ([%d%w-]+)()")
            if not attr then
                break
            end

            -- 1-based things...
            local end_col = col + end_pos - 1

            if attr == "bundle" then
                test.bundle = true
            elseif attr == "eval" then
                test.eval = true
            elseif attr == "paged" then
                test.paged = true
            elseif attr == "html" then
                test.html = true
            elseif attr == "pdf" then
                test.pdf = true
            elseif attr == "pdftags" then
                test.pdftags = true
            elseif attr == "pdfstandard" then
                -- ignored for now
            elseif attr == "large" then
                -- ignored for now
            elseif attr == "empty" then
                -- ignored for now
            elseif attr == "features" then
                -- ignored for now
            else
                table.insert(test.errors, {
                    msg = string.format("unknown attribute `%s`", attr),
                    start_col = col + 1,
                    end_col = end_col,
                })
            end
            attrs = string.sub(attrs, end_pos)
            col = end_col

            end_pos = attrs:match("^%(.*%)()")
            if end_pos then
                -- 1-based things...
                end_col = col + end_pos - 1
                attrs = string.sub(attrs, end_pos)
                col = end_col
            end
        end

        table.insert(tests, test)

        ::continue::
    end

    cache[buf] = tests

    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)

    local diagnostics = {}
    for _, test in ipairs(tests) do
        local msg = "test"
        if test.paged then
            msg = msg .. "  "
        end
        if test.html then
            msg = msg .. "  "
        end
        if test.pdftags then
            msg = msg .. "  "
        end

        vim.api.nvim_buf_set_extmark(buf, ns, test.line_idx, 0, {
            end_col = test.line_len,
            hl_group = "PreProc",
            sign_text = "",
            sign_hl_group = "PreProc",
            virt_text = {
                { msg, "PreProc" }
            },
            virt_text_pos = "eol",
            -- Make sure the virtual text isn't shifted by diagnostics
            priority = 101,
        })

        for _, error in ipairs(test.errors) do
            table.insert(diagnostics, {
                bufnr = buf,
                lnum = test.line_idx,
                col = error.start_col,
                end_col = error.end_col,
                severity = vim.diagnostic.severity.ERROR,
                message = error.msg,
            })
        end
    end

    vim.api.nvim_buf_clear_namespace(buf, diag_ns, 0, -1)
    vim.diagnostic.set(diag_ns, buf, diagnostics, {})
end

---@return Test?
local function get_test_at_cursor()
    local buf = vim.api.nvim_get_current_buf()
    local cursor = vim.api.nvim_win_get_cursor(0)
    local line_idx = cursor[1] - 1

    local tests = cache[buf]
    if not tests then
        return nil
    end

    for i, test in ipairs(tests) do
        if line_idx < test.line_idx then
            goto continue
        end
        local next_test = tests[i + 1]
        if not next_test or next_test.line_idx > line_idx then
            return test
        end

        ::continue::
    end
end

---@return Test?
local function require_test_at_cursor()
    local test = get_test_at_cursor()
    if test then
        return test
    end
    vim.notify("no typst test found at cursor location")
end

---@param path string
local function open_split(path)
    if split_win and vim.api.nvim_win_is_valid(split_win) then
        vim.api.nvim_set_current_win(split_win)
        vim.cmd.edit(path)
    else
        vim.cmd.vsplit(path)
        split_win = vim.api.nvim_get_current_win()
    end
end

---@param ref_path string?
---@param live_path string
local function open_diff(ref_path, live_path)
    if not ref_path then
        return open_split(live_path)
    end

    vim.cmd.diffoff({ bang = true })

    local cur_win = vim.api.nvim_get_current_win()
    vim.cmd.edit(ref_path)
    vim.cmd.diffthis()

    open_split(live_path)
    vim.cmd.diffthis()
    vim.api.nvim_set_current_win(cur_win)
end

---@param prg string?
---@param ref_path string?
---@param live_path string
function open_image_diff(prg, ref_path, live_path)
    if not prg then
        prg = cfg.default_program
    end

    local cmd = vim.deepcopy(cfg.programs[prg])
    if not cmd then
        print(string.format("invalid program `%s`", prg))
        return
    end

    if ref_path then
        table.insert(cmd, ref_path)
    end
    table.insert(cmd, live_path)
    vim.system(cmd, { detach = true })
end

---@param prg string?
function M.open_render(prg)
    local test = require_test_at_cursor()
    if not test then return end

    local ref_path, live_path = png_paths(test.name)
    open_image_diff(prg, ref_path, live_path)
end

---@param cmd string?
function M.map_open_render(cmd)
    return function()
        M.open_render(cmd)
    end
end

function M.open_html()
    local test = require_test_at_cursor()
    if not test then return end

    local ref_path, live_path = html_paths(test.name)
    if ref_path then
        vim.ui.open(ref_path)
    end
    vim.ui.open(live_path)
end

function M.read_html()
    local test = require_test_at_cursor()
    if not test then return end

    local ref_path, live_path = html_paths(test.name)
    open_diff(ref_path, live_path)
end

function M.open_pdf()
    local test = require_test_at_cursor()
    if not test then return end

    local ref_path, live_path = pdf_paths(test.name)
    if ref_path then
        vim.ui.open(ref_path)
    end
    vim.ui.open(live_path)
end

function M.read_pdf()
    local test = require_test_at_cursor()
    if not test then return end

    local ref_path, live_path = pdf_paths(test.name)
    open_diff(ref_path, live_path)
end

function M.read_pdftags()
    local test = require_test_at_cursor()
    if not test then return end

    local ref_path, live_path = pdftags_paths(test.name)
    open_diff(ref_path, live_path)
end

function M.read_svg()
    local test = require_test_at_cursor()
    if not test then return end

    local ref_path, live_path = svg_paths(test.name)
    open_diff(ref_path, live_path)
end

---@param prg string?
function M.open_svg(prg)
    local test = require_test_at_cursor()
    if not test then return end

    local ref_path, live_path = svg_paths(test.name)
    open_image_diff(prg, ref_path, live_path)
end

---@param name string
---@param format "html"|"png"|"svg"|"pdf"|"pdftags"
---@param kind "ref"|"live"|nil
function M.path_of(name, format, kind)
    if name == nil then
        vim.notify("missing argument `name`")
        return
    end
    if format == nil then
        vim.notify("missing argument `format`")
        return
    end
    kind = kind or "live"

    local get = {
        html = html_paths,
        png = png_paths,
        svg = svg_paths,
        pdf = pdf_paths,
        pdftags = pdftags_paths,
    }

    local ref_path, live_path = get[format](name)
    return kind == "live" and live_path or ref_path
end

---@param format "html"|"png"|"svg"|"pdf"|"pdftags"
---@param kind "ref"|"live"|nil
function M.path_of_this(format, kind)
    local test = require_test_at_cursor()
    if not test then return end

    return M.path_of(test.name, format, kind)
end

---@param args string[]?
function M.run(args)
    run_testit(unpack(args or {}))
end

---@param args string[]?
function M.run_this(args)
    local test = require_test_at_cursor()
    if not test then return end

    run_testit("--exact", test.name, unpack(args or {}))
end

function M.run_last()
    if not last_test_args then
        vim.notify("no last test")
        return
    end
    run_testit(unpack(last_test_args))
end

---@param args string[]?
---@return fun()
function M.map_run_this(args)
    return function()
        M.run_this(args)
    end
end

function M.clean()
    run_testit("clean")
end

function M.undangle()
    run_testit("undangle")
end

local formats = {
    "html",
    "png",
    "svg",
    "pdf",
    "pdftags",
}
local kinds = {
    "ref",
    "live",
}
local cli_args = {
    "--update",
    "--scale=",
    "--extended",
    "--pdf",
    "--svg",
    "--syntax",
    "--compact",
    "--verbose",
    "--parser-compare=",
}

---@param arglead string
---@param line string
---@return string[]
local function complete_command(arglead, line)
    local words = vim.iter(vim.split(line, "%s+"))
    words:next()

    local cmd = words:next()
    if cmd == nil then
        return {}
    end

    local function prefix(arg)
        return vim.startswith(arg, arglead)
    end

    local args = words:totable()
    if #args == 0 then
        local cmds = {
            "run",
            "run-this",
            "run-last",
            "clean",
            "undangle",
            "open-report",

            "open-png",
            "open-svg",
            "read-svg",
            "open-pdf",
            "read-pdf",
            "read-pdftags",
            "open-html",
            "read-html",

            "path-of",
            "path-of-this",
        }
        return vim.iter(cmds)
            :filter(prefix)
            :totable()
    end

    if cmd == "run" then
        return vim.iter(cli_args)
            :filter(prefix)
            :filter(function(arg) return not vim.tbl_contains(args, arg) end)
            :totable()
    elseif cmd == "run-this" then
        return vim.iter(cli_args)
            :filter(prefix)
            :filter(function(arg) return not vim.tbl_contains(args, arg) end)
            :totable()
    elseif cmd == "run-last" then
        return {}
    elseif cmd == "open-png" then
        if #args == 1 then
            return vim.iter()
                :map(function(prg, _) return prg end)
                :filter(prefix)
                :totable()
        end
    elseif cmd == "path-of" or cmd == "path-of-this" then
        local n = #args
        if cmd == "path-of" then
            n = n - 1
        end
        if n == 1 then
            return vim.iter(formats)
                :filter(prefix)
                :totable()
        elseif n == 2 then
            return vim.iter(kinds)
                :filter(prefix)
                :totable()
        end
    end

    return {}
end

---@param params table<string,any>
local function exec_command(params)
    local words = vim.iter(vim.split(params.args, "%s+"))

    local cmd = words:next()
    if cmd == nil then
        print(string.format("missing sub command"))
        return
    end

    if cmd == "run" then
        local args = words:totable()
        M.run(args)
    elseif cmd == "run-this" then
        local args = words:totable()
        M.run_this(args)
    elseif cmd == "run-last" then
        M.run_last()
    elseif cmd == "clean" then
        M.clean()
    elseif cmd == "undangle" then
        M.undangle()
    elseif cmd == "open-report" then
        vim.ui.open("tests/store/report.html")
    elseif cmd == "open-png" then
        M.open_png(words:next())
    elseif cmd == "open-svg" then
        M.open_svg(words:next())
    elseif cmd == "read-svg" then
        M.read_svg()
    elseif cmd == "open-pdf" then
        M.open_pdf()
    elseif cmd == "read-pdf" then
        M.read_pdf()
    elseif cmd == "read-pdftags" then
        M.read_pdftags()
    elseif cmd == "open-html" then
        M.open_html()
    elseif cmd == "read-html" then
        M.read_html()
    elseif cmd == "path-of" then
        local args = words:totable()
        print(M.path_of(unpack(args)))
    elseif cmd == "path-of-this" then
        local args = words:totable()
        print(M.path_of_this(unpack(args)))
    else
        print(string.format("unknown sub command `%s`", cmd))
    end
end

function M.register()
end

function M.setup(user_cfg)
    cfg = vim.tbl_deep_extend('force', cfg, user_cfg)

    local group = vim.api.nvim_create_augroup("typst-test-helper", {})
    vim.api.nvim_create_autocmd("BufRead", {
        group = group,
        pattern = "tests/**/*.typ",
        callback = function(ev)
            if cfg and cfg.on_attach then
                cfg.on_attach(ev.buf)
            end
        end,
    })
    vim.api.nvim_create_autocmd("BufEnter", {
        group = group,
        pattern = "tests/**/*.typ",
        callback = function(ev)
            update(ev.buf)
        end,
    })
    vim.api.nvim_create_autocmd("BufLeave", {
        group = group,
        pattern = "tests/**/*.typ",
        callback = function(ev)
            vim.api.nvim_buf_clear_namespace(ev.buf, diag_ns, 0, -1)
            vim.diagnostic.set(diag_ns, ev.buf, {}, {})
        end,
    })
    vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
        group = group,
        pattern = "tests/**/*.typ",
        callback = function(ev)
            update(ev.buf)
        end,
    })

    vim.api.nvim_create_user_command("TypstTest", exec_command, {
        nargs = 1,
        range = true,
        complete = complete_command,
    })
end

return M
