#!/usr/bin/env luajit
-- vim: set fileencoding=utf-8 :

local author  = "Aaron Zauner"
local license = "MIT"

local function shell_quote(value)
    return "'"  .. value:gsub("'", "'\\''") .. "'"
end

local function hyperlink(value, url)
    return "\27]8;;" .. url .. "\27\\" .. value .. "\27]8;;\27\\"
end

local function repository_web_url()
    local pipe = io.popen("git remote get-url origin 2>/dev/null", "r")
    if not pipe then
        return nil
    end

    local remote = pipe:read("*l")
    pipe:close()
    if not remote then
        return nil
    end

    local host, path = remote:match("^git@([^:]+):(.+)$")
    if not host then
        host, path = remote:match("^ssh://git@([^/]+)/(.+)$")
    end
    if not host then
        host, path = remote:match("^https?://([^/]+)/(.+)$")
    end
    if not host or not path then
        return nil
    end

    path = path:gsub("%.git$", ""):gsub("/$", "")
    return "https://" .. host .. "/" .. path
end

local function show_manpage()
    local source    = debug.getinfo(1, "S").source:gsub("^@", "")
    local directory = source:match("^(.*)/[^/]+$") or "."
    local manpage   = directory .. "/git-author-report.1"
    os.execute("man " .. shell_quote(manpage))
end

if arg[1] == "-m" or arg[1] == "--manpage" or arg[1] == "--man" then
    show_manpage()
    os.exit(0)
end

local no_color = os.getenv("NO_COLOR") ~= nil
local reset    = "\27[0m"
local palette  = {
    base02          = "\27[38;2;131;148;150m",
    subdued         = "\27[38;2;88;110;117m",
    yellow          = "\27[38;2;215;189;84m",
    bright_yellow   = "\27[38;2;239;213;112m",
    violet          = "\27[38;2;108;113;196m",
    cyan            = "\27[38;2;42;161;152m",
    green           = "\27[38;2;133;153;0m",
}

local function colorize(value, color)
    if no_color then
        return value
    end
    return color .. value .. reset
end

local rule = string.rep("· ", 19) .. "·  " .. string.rep("· ", 19) .. "·"
if arg[1] == "-h" or arg[1] == "--help" then
    print(colorize(rule, palette.subdued))
    print([[Usage: git-author-report.lua [OPTION] [AUTHOR_EMAIL|COMMIT_HASH]
       git-author-report.lua --fzf [COMMIT_HASH]
Print this month's Git commits by author, with terminal colors and links.
AUTHOR_EMAIL filters by author email. COMMIT_HASH accepts short or full hashes.
Use --fzf [COMMIT_HASH] to browse all commits interactively.

Options:
  -h, --help       Show this help and exit
  -m, --manpage,
      --man        Open the manual page in the terminal pager
      --fzf [HASH] Browse all commits in fzf with a QR-code preview]])
    print(colorize(rule, palette.subdued))
    os.exit(0)
end

local repo_url      = repository_web_url()
local author_filter = author
local commit_hash
local fzf_mode      = arg[1] == "--fzf"
local preview_mode  = arg[1] == "--preview"

if fzf_mode or preview_mode then
    commit_hash = arg[2]
    if not commit_hash or arg[3] then
        error("--fzf and --preview require exactly one commit hash")
    end
elseif arg[2] then
    error("expected at most one AUTHOR_EMAIL or COMMIT_HASH argument; use --help")
end

if arg[1] and not fzf_mode and not preview_mode then
    if arg[1]:match("^[^%s@]+@[^%s@]+$") then
        author_filter = arg[1]
    elseif #arg[1] >= 4 and arg[1]:match("^[%da-fA-F]+$") then
        commit_hash = arg[1]
    else
        error("expected an author email or a short/full hexadecimal commit hash; use --help")
    end
end

local function repository_commit_url(full_hash)
    if not repo_url then
        return nil
    elseif repo_url:match("github%.com$") then
        return repo_url .. "/commit/" .. full_hash
    elseif repo_url:match("gitlab%.com$") then
        return repo_url .. "/-/commit/" .. full_hash
    elseif repo_url:match("bitbucket%.org$") then
        return repo_url .. "/commits/" .. full_hash
    end
    return repo_url .. "/commit/" .. full_hash
end

local function utf8_length(value)
    local count = 0
    for i = 1, #value do
        local byte = value:byte(i)
        if byte < 128 or byte >= 192 then
            count = count + 1
        end
    end
    return count
end

local function utf8_prefix(value, limit)
    local count   = 0
    local end_pos = 0
    for i = 1, #value do
        local byte = value:byte(i)
        if byte < 128 or byte >= 192 then
            if count == limit then
                break
            end
            count = count + 1
        end
        end_pos = i
    end
    return value:sub(1, end_pos), count
end

local function truncate_subject(value, limit)
    if utf8_length(value) <= limit then
        return value
    end
    local prefix = utf8_prefix(value, limit - 1)
    return prefix .. "…"
end

local function align_end(value, width)
    return string.rep(" ", math.max(0, width - utf8_length(value))) .. value
end

local function capture(command)
    local pipe = io.popen(command .. " 2>/dev/null", "r")
    if not pipe then
        return ""
    end
    local value = pipe:read("*a") or ""
    pipe:close()
    return value:gsub("\n+$", "")
end

local function split_lines(value)
    local lines = {}
    for line in (value .. "\n"):gmatch("(.-)\n") do
        if line ~= "" then
            lines[#lines + 1] = line
        end
    end
    return lines
end

local function commit_detail_lines(full_hash)
    local quoted_hash       = shell_quote(full_hash)
    local metadata          = capture("git show --show-signature --format=fuller --no-patch " .. quoted_hash)
    local author_date       = capture("git show -s --format=%aI " .. quoted_hash)
    local branches          = capture("git branch --all --contains " .. quoted_hash .. " --format='%(refname:short)'")
    local signoff_format    = shell_quote("%(trailers:key=Signed-off-by)")
    local signoff           = capture("git show -s --format=" .. signoff_format .. " " .. quoted_hash)
    local files             = capture("git diff-tree --root --no-commit-id --name-status -r " .. quoted_hash)

    local lines = {"Commit details", "Author date: " .. author_date,
        "Branches: " .. (branches ~= "" and branches:gsub("\n", ", ") or "(none)"),
        "Sign-off: " .. (signoff ~= "" and signoff:gsub("\n", ", ") or "(none)"), "Changed files:"}
    for _, line in ipairs(split_lines(files)) do
        lines[#lines + 1] = line
    end
    for _, line in ipairs(split_lines(metadata)) do
        lines[#lines + 1] = line
    end
    local signature = capture("git show -s --format=%G?%x1f%GS " .. quoted_hash)
    lines[#lines + 1] = "Signature: " .. (signature ~= "" and signature:gsub(string.char(31), " ") or "N")
    return lines
end

local function print_commit_box(full_hash)
    local lines = commit_detail_lines(full_hash)
    local width = 76
    print("    " .. colorize("↪", palette.yellow)
        .. " " .. colorize("┌" .. string.rep("─", width) .. "┐", palette.subdued))
    for _, line in ipairs(lines) do
        local remaining = line
        repeat
            local text = utf8_prefix(remaining, width)
            print("       " .. colorize("│", palette.subdued) .. " " .. text
                .. string.rep(" ", math.max(0, width - utf8_length(text)))
                .. " " .. colorize("│", palette.subdued))
            remaining = remaining:sub(#text + 1)
        until remaining == ""
    end
    print("       " .. colorize("└" .. string.rep("─", width) .. "┘", palette.subdued))
end

local function qr_code_text(url)
    local ffi = require("ffi")
    local bit = require("bit")
    ffi.cdef[[
        typedef struct { int version; int width; unsigned char *data; } QRcode;
        QRcode *QRcode_encodeString(const char *, int, int, int, int);
        void QRcode_free(QRcode *);
    ]]

    local qrencode  = ffi.load("qrencode")
    local qr        = qrencode.QRcode_encodeString(url, 0, 0, 3, 1)
    if qr == nil then
        return "QR encoding failed"
    end

    local width         = tonumber(qr.width)
    local quiet         = 2
    local dark_full     = "\27[38;2;0;43;54;48;2;253;246;227m█\27[0m"
    local light_bg      = "\27[48;2;253;246;227m \27[0m"
    local dark_upper    = "\27[38;2;0;43;54;48;2;253;246;227m▀\27[0m"
    local dark_lower    = "\27[38;2;0;43;54;48;2;253;246;227m▄\27[0m"
    local rows          = {}
    local columns       = width + quiet * 2
    local preview_width = tonumber(os.getenv("FZF_PREVIEW_COLUMNS")) or columns
    local left_padding  = math.max(0, math.floor((preview_width - columns) / 2) - 1)

    local function is_dark(row, column)
        if row < 0 or column < 0 or row >= width or column >= width then
            return false
        end
        return bit.band(tonumber(qr.data[row * width + column]), 1) == 1
    end

    for row = -quiet, width + quiet - 1, 2 do
        local cells = {}
        for column = -quiet, width + quiet - 1 do
            local upper = is_dark(row, column)
            local lower = is_dark(row + 1, column)
            if upper and lower then
                cells[#cells + 1] = dark_full
            elseif upper then
                cells[#cells + 1] = dark_upper
            elseif lower then
                cells[#cells + 1] = dark_lower
            else
                cells[#cells + 1] = light_bg
            end
        end
        rows[#rows + 1] = string.rep(" ", left_padding) .. table.concat(cells)
    end

    qrencode.QRcode_free(qr)
    return table.concat(rows, "\n")
end

local function show_preview(full_hash)
    local commit_url = repository_commit_url(full_hash) or ""
    if commit_url ~= "" then
        local ok, qr = pcall(qr_code_text, commit_url)
        print(ok and qr or "QR preview unavailable: " .. tostring(qr))
        local preview_width = tonumber(os.getenv("FZF_PREVIEW_COLUMNS")) or utf8_length(commit_url)
        local left_padding = math.max(0, math.floor((preview_width - utf8_length(commit_url)) / 2) - 1)
        print(string.rep(" ", left_padding) .. hyperlink(commit_url, commit_url))
    end
    print_commit_box(full_hash)
end

local function run_fzf(selected_hash)
    local format    = "%H%x1f%h%x1f%ad%x1f%s%x1f%an%x1f%ae"
    local output    = capture("git log --all --date=short --format=" .. shell_quote(format))
    local rows      = {}
    local selected
    for line in (output .. "\n"):gmatch("(.-)\n") do
        if line ~= "" then
            local fields       = {}
            local start        = 1
            for i = 1, 5 do
                local position = line:find(string.char(31), start, true)
                if not position then
                    break
                end
                fields[i]   = line:sub(start, position - 1)
                start = position + 1
            end
            fields[6]       = line:sub(start)
            if fields[6] then
                local row    = table.concat(fields, "\t")
                if selected_hash and (fields[1] == selected_hash or fields[2] == selected_hash) then
                    selected = row
                else
                    rows[#rows + 1] = row
                end
            end
        end
    end

    if selected then
        table.insert(rows, 1, selected)
    end
    if #rows == 0 then
        error("no commits found for fzf")
    end

    local input_path  = os.tmpname()
    local output_path = os.tmpname()
    local input       = assert(io.open(input_path, "w"))
    for _, row in ipairs(rows) do
        input:write(row, "\n")
    end
    input:close()

    local source = debug.getinfo(1, "S").source:gsub("^@", "")
    local preview = "luajit " .. shell_quote(source) .. " --preview {1}"
    local command = "fzf --no-sort --delimiter " .. shell_quote("\t")
        .. " --with-nth=2.. --preview=" .. shell_quote(preview)
        .. " --preview-window=right:60% < " .. shell_quote(input_path)
        .. " > " .. shell_quote(output_path)
    os.execute(command)

    os.remove(input_path)
    os.remove(output_path)
end

if preview_mode then
    show_preview(commit_hash)
    os.exit(0)
elseif fzf_mode then
    run_fzf(commit_hash)
    os.exit(0)
end

local now       = os.date("*t")
local first_day = os.time({
          year  = now.year,
          month = now.month,
          day   = 1,
          hour  = 12,
})
local last_day  = os.time({
          year  = now.year,
          month = now.month + 1,
          day   = 1,
          hour  = 12,
})

local function next_calendar_day(timestamp)
    local day   = os.date("*t", timestamp)
    day.day     = day.day + 1
    day.hour    = 12
    day.min     = 0
    day.sec     = 0
    return os.time(day)
end

local function git_log_for_day(author_name, date, next_date, hash)
    local format  = "%h%x1f%H%x1f%s%x1f%an%x1f%ae"
    local command = "git log "
    if hash then
        command = command .. "--no-walk " .. shell_quote(hash)
    else
        command = command .. "--all --author=" .. shell_quote(author_name)
    end
    command = command .. " --format=" .. shell_quote(format)
        .. " --after="  .. shell_quote(date .. " 00:00")
        .. " --before=" .. shell_quote(next_date .. " 00:00")

    local pipe, err = io.popen(command, "r")
    if not pipe then
        error("could not start git log: " .. tostring(err))
    end

    local commits    = {}
    local separator  = string.char(31)
    for line in pipe:lines() do
        local fields = {}
        local start  = 1
        for i = 1, 4 do
            local position = line:find(separator, start, true)
            if not position then
                error("unexpected git log output: " .. line)
            end
            fields[i] = line:sub(start, position - 1)
            start = position + 1
        end
        fields[5] = line:sub(start)

        commits[#commits + 1] = {
            hash        = fields[1],
            full_hash   = fields[2],
            subject     = fields[3],
            name        = fields[4],
            email       = fields[5],
        }
    end

    local ok, reason, code = pipe:close()
    if not ok then
        error("git log failed (" .. tostring(reason) .. ": " .. tostring(code) .. ")")
    end

    return commits
end

local function print_empty_dates(dates)
    if #dates <= 4 then
        for _, date in ipairs(dates) do
            print(colorize(date, palette.yellow) .. colorize(" ↵", palette.violet))
        end
        return
    end

    for i = 1, 3 do
        print(colorize(dates[i], palette.yellow) .. colorize(" ↵", palette.violet))
    end
    print(colorize(dates[4], palette.yellow) .. colorize(" ↷", palette.violet))
    
    local range_days     = #dates - 3
    local arrow_rows     = range_days <= 4 and 2 or 4
    local arrow_count    = range_days <= 4 and 3 or 4
    local start_date     = dates[4]:sub(1, 10)
    local end_date       = dates[#dates]:sub(1, 10)

    for row = 1, arrow_rows - 1 do
        local arrow  = row == 1 and "⇡" or "⋮"
        local arrows = string.rep(arrow .. "   ", arrow_count - 1) .. arrow
        local label  = row == 1 and start_date or nil
        if row > 1 then
            arrows = arrows .. "   ⋮   ⋮   ⋮"
        end
        print("    " .. colorize(arrows, palette.violet)
            .. (label and "   " .. colorize(label, palette.yellow) or ""))
    end
    local arrows = string.rep("⇣   ", arrow_count - 1) .. "⇣"
    print("    " .. colorize(arrows, palette.violet)
        .. "   " .. colorize(end_date, palette.yellow))
    print(colorize(dates[#dates], palette.yellow))
end

local timestamp     = first_day
local empty_dates   = {}

print(colorize(rule, palette.subdued))

while true do
    local date      = os.date("%Y-%m-%d", timestamp)
    local next_date = os.date("%Y-%m-%d", next_calendar_day(timestamp))
    local commits   = git_log_for_day(author_filter, date, next_date, commit_hash)
    local heading   = os.date("%a %b %d 00:00:00 %Z %Y", timestamp)

    if #commits == 0 then
        empty_dates[#empty_dates + 1] = heading
    else
        local had_range     = #empty_dates > 4
        print_empty_dates(empty_dates)
        empty_dates         = {}
        local marker        = had_range and "" or " ↩"

        print(colorize(heading, palette.yellow) .. colorize(marker, palette.bright_yellow))

        local author_width = 0
        for _, commit in ipairs(commits) do
            local note = "[ " .. commit.name .. " (" .. commit.email .. ") ]"
            author_width = math.max(author_width, utf8_length(note))
        end

        for _, commit in ipairs(commits) do
            local subject     = truncate_subject(commit.subject, 45)
            subject = subject .. string.rep(" ", math.max(0, 45 - utf8_length(subject)))
            local author_note = align_end("[ " .. commit.name .. " (" .. commit.email .. ") ]", author_width)
            local hash        = colorize(commit.hash, palette.green)

            local commit_url = repository_commit_url(commit.full_hash)
            if commit_url then
                hash = hyperlink(hash, commit_url)
            end

            if arg[1] and not fzf_mode and not preview_mode then
                print_commit_box(commit.full_hash)
            else
                print("    " .. colorize("↪", palette.yellow) .. " " .. hash
                    .. " "   .. colorize("↦", palette.violet) .. " " .. colorize(subject, palette.base02)
                    .. "\t"  .. colorize(author_note, palette.cyan))
            end
        end
    end

    if date == os.date("%Y-%m-%d", last_day) then
        break
    end
    timestamp = next_calendar_day(timestamp)
end

print_empty_dates(empty_dates)
