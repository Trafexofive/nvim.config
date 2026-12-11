-----------------------------------------------------------
-- Define keymaps of Neovim and installed plugins.
-----------------------------------------------------------

local function map(mode, lhs, rhs, opts)
    local options = { silent = true } -- noremap is true by default with vim.keymap.set
    if opts then
        options = vim.tbl_extend("force", options, opts)
    end
    vim.keymap.set(mode, lhs, rhs, options)
end

-----------------------------------------------------------
-- Neovim shortcuts
-----------------------------------------------------------

-----------------------------------------------------------
-- Vim Motions Registry shortcuts
-----------------------------------------------------------

-- Open the Vim motions registry
map(
    "n",
    "<leader>vm",
    '<cmd>lua require("mlamkadm.utils.vim_motions_cmd").show_motions_cmd()<cr>',
    { desc = "Open Vim Motions Registry" }
)

-- Disable arrow keys in normal mode
map("", "<up>", "<nop>")
map("", "<down>", "<nop>")
map("", "<left>", "<nop>")
map("", "<right>", "<nop>")

-- Clear search highlighting
map("n", "<leader>c", ":nohl<CR>", { desc = "Clear search highlight" })

-- Better vertical movement - stay centered
map("n", "n", "nzzzv", { desc = "Next search match (centered)" })
map("n", "N", "Nzzzv", { desc = "Previous search match (centered)" })

-- Keep visual selection when indenting
map("v", "<", "<gv", { desc = "Indent left (keep selection)" })
map("v", ">", ">gv", { desc = "Indent right (keep selection)" })

-- Window split management
map("n", "<leader>-", "<cmd>split<cr>", { desc = "Split window horizontally" })
map("n", "<leader>=", "<cmd>vsplit<cr>", { desc = "Split window vertically" })

-- Move between splits. <C-j>/<C-k> are reserved for terminal cycling
-- (see core/terminal.lua); use <C-w>j / <C-w>k for down/up split nav.
map("n", "<C-h>", "<C-w>h", { desc = "Focus window left" })
map("n", "<C-l>", "<C-w>l", { desc = "Focus window right" })

-- Resize splits
map("n", "<C-Left>", "<cmd>vertical resize -5<cr>", { desc = "Window narrower" })
map("n", "<C-Right>", "<cmd>vertical resize +5<cr>", { desc = "Window wider" })
map("n", "<C-Up>", "<cmd>resize +5<cr>", { desc = "Window taller" })
map("n", "<C-Down>", "<cmd>resize -5<cr>", { desc = "Window shorter" })

-- Reload configuration (Shift-R to avoid conflict with snacks recent files)
map("n", "<leader>R", ":so %<CR>", { desc = "Reload config" })

-- Fast saving
map("n", "<leader>s", ":w<CR>", { desc = "Save file" })

-- Quit all
-- Save all buffers, stop background jobs, and quit
map("n", "<leader>q", ":wa<CR>:silent! call jobstop(0)<CR>:qa<CR>", { desc = "Save all and quit" })

-- Save current session and return to dashboard
map("n", "<leader>Q", function()
    -- Save current session while preserving CWD to prevent session corruption
    local current_dir = vim.fn.getcwd()

    -- Use auto-session command to save the session (since rmagatti/auto-session is being used)
    vim.cmd("silent! SessionSave")

    -- Ensure we're still in the same directory after saving
    vim.fn.chdir(current_dir)

    -- Clean up managed terminal windows/buffers before returning to the dashboard.
    -- Terminal state was already saved by SessionSave; native terminal buffers
    -- stay alive (hidden) and the dashboard session is restored on return.
    pcall(function()
        require("mlamkadm.core.terminal").cleanup()
    end)

    -- Close all windows except the current one (we'll replace it with dashboard)
    local current_win = vim.api.nvim_get_current_win()
    for _, win in ipairs(vim.api.nvim_list_wins()) do
        if win ~= current_win then
            pcall(vim.api.nvim_win_close, win, true) -- force close other windows
        end
    end

    -- Close all buffers except dashboard
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        local ft = vim.bo[buf].filetype
        local bt = vim.bo[buf].buftype
        if
            vim.api.nvim_buf_is_loaded(buf)
            and bt ~= "terminal"
            and ft ~= "snacks_dashboard"
            and ft ~= "alpha"
            and vim.api.nvim_buf_get_name(buf) ~= ""
        then
            pcall(vim.api.nvim_buf_delete, buf, { force = true })
        end
    end

    -- Show dashboard (using snacks if available, otherwise alpha fallback)
    local snacks_ok, snacks = pcall(require, "snacks")
    if snacks_ok and snacks.dashboard then
        snacks.dashboard()
    else
        vim.cmd("Alpha")
    end
end, { desc = "Save session and return to dashboard" })

-----------------------------------------------------------
-- Applications and Plugins shortcuts
-----------------------------------------------------------

-- Note: Plugin-specific mappings are now primarily defined
-- within their respective plugin configuration files.

-- Formatting — conform.nvim (<leader>lf), with LSP fallback configured there.
map("n", "<leader>lf", "<cmd>Format<CR>", { desc = "Format buffer (conform/LSP)" })

-- Tab Management
map("n", "<leader>t", ":tabnew<CR>", { desc = "New tab" }) -- open new tab
map("n", "<leader>tc", "<cmd>close<CR>", { desc = "Close tab (note: <leader>t* is also the terminal namespace)" }) -- close current tab
map("n", "<leader>to", ":tabonly<CR>", { desc = "Close other tabs" }) -- close all other tabs

-- Makefile build command
map("n", "<leader>mm", "make<CR>", { desc = "Make: Build" })

-- Consistent escape mapping for terminal mode
vim.api.nvim_create_autocmd("TermOpen", {
    pattern = "*",
    callback = function()
        vim.keymap.set("t", "<C-Esc>", [[<C-\><C-n>]], { buffer = true, desc = "Exit terminal mode" })
    end,
})

-- Your plugins and other setup here (e.g., require('lazy').setup({...}))

-- Autocmd for .myl filetype alias
vim.api.nvim_create_autocmd("BufRead", {
    pattern = "*.sat",
    callback = function()
        vim.bo.filetype = "cpp" -- Swap to "c" for C-like, "lua" for Lua-like, etc.
    end,
})

-- Optional: Also handle BufNewFile for new files
vim.api.nvim_create_autocmd("BufNewFile", {
    pattern = "*.sat",
    callback = function()
        vim.bo.filetype = "cpp"
    end,
})

-- Uncategorized/staging mappings can go here

-- New buffer with a terminal
map("n", "<leader>nt", "<cmd>enew | terminal<CR>", { desc = "New buffer with terminal" })

-- RSS Reader
map("n", "<leader>fm", "<cmd>FeedMe<CR>", { desc = "Open FeedMe RSS" })
map("n", "<leader>fs", function()
    require("mlamkadm.core.rss").telescope_search()
end, { desc = "Search RSS Feeds" })

-- Smart ctrl-tab behavior, that remembers last used buffer
local last_buffer = nil

vim.api.nvim_create_autocmd("BufEnter", {
    callback = function()
        local current_buffer = vim.api.nvim_get_current_buf()
        -- Only update if it's a different buffer and it's a real file buffer
        if last_buffer ~= current_buffer and vim.bo[current_buffer].buflisted then
            last_buffer = vim.fn.bufnr("#") -- Get the alternate buffer (previous)
        end
    end,
})

map("n", "<C-Tab>", function()
    if last_buffer and vim.api.nvim_buf_is_valid(last_buffer) and vim.bo[last_buffer].buflisted then
        vim.api.nvim_set_current_buf(last_buffer)
    else
        -- Fallback to :bnext if no valid last buffer
        vim.cmd("bnext")
    end
end, { desc = "Switch to last used buffer" })

-- Polymorphic "Smart Find" (<leader><leader>)
-- Automatically chooses between git_files (if in repo) or find_files (if not)
map("n", "<leader><leader>", function()
    local has_telescope, telescope_builtin = pcall(require, "telescope.builtin")
    if not has_telescope then
        vim.notify("Telescope not installed", vim.log.levels.ERROR)
        return
    end

    -- Check if inside git repo
    local is_git = vim.fn.system("git rev-parse --is-inside-work-tree"):match("true")

    if is_git then
        vim.notify("Searching Git Files...", vim.log.levels.INFO, { title = "Smart Find", icon = "", timeout = 500 })
        telescope_builtin.git_files({ show_untracked = true })
    else
        vim.notify("Searching All Files...", vim.log.levels.INFO, { title = "Smart Find", icon = "", timeout = 500 })
        telescope_builtin.find_files({ hidden = true, no_ignore = false })
    end
end, { desc = "Smart Find Files (Git/All)" })

-- Yank full path of highlighted file in netrw/neo-tree
vim.api.nvim_create_autocmd("FileType", {
    pattern = { "netrw", "neo-tree", "neo-tree-popup" },
    callback = function(args)
        local function yank_full_path()
            local filetype = vim.bo[args.buf].filetype
            local path = nil

            if filetype == "netrw" then
                -- Netrw: get path under cursor
                local cfile = vim.fn.expand("<cfile>")
                if cfile ~= "" and cfile ~= "-" then
                    path = vim.fn.fnamemodify(cfile, ":p")
                end
            elseif filetype == "neo-tree" or filetype == "neo-tree-popup" then
                -- Neo-tree: use treesitter or api to get selected path
                local ok, tree = pcall(require, "neo-tree.sources.manager")
                if ok then
                    local state = tree.get_state()
                    if state and state.selected_node then
                        path = state.selected_node.path
                    end
                end
            end

            -- Fallback: use current buffer path
            if not path or path == "" then
                path = vim.fn.expand("%:p")
            end

            -- Clean up and yank
            path = path:gsub("/$", "") -- remove trailing slash
            if path and path ~= "" then
                vim.fn.setreg("+", path)
                vim.fn.setreg('"', path)
                vim.notify("Yanked: " .. path, vim.log.levels.INFO, { title = "Path Copied", timeout = 1500 })
            end
        end

        vim.keymap.set("n", "yy", yank_full_path, { buffer = args.buf, silent = true, desc = "Yank full path" })
    end,
})

-- Simple yank current file path (works everywhere)
map("n", "<leader>yp", function()
    local path = vim.fn.expand("%:p")
    if path and path ~= "" then
        vim.fn.setreg("+", path)
        vim.fn.setreg('"', path)
        vim.notify("Yanked: " .. path, vim.log.levels.INFO, { title = "Path Copied", timeout = 1500 })
    end
end, { desc = "Yank full path of current file" })

-- Yank relative path
map("n", "<leader>yr", function()
    local path = vim.fn.expand("%")
    if path and path ~= "" then
        vim.fn.setreg("+", path)
        vim.fn.setreg('"', path)
        vim.notify("Yanked: " .. path, vim.log.levels.INFO, { title = "Relative Path Copied", timeout = 1500 })
    end
end, { desc = "Yank relative path of current file" })

-- Yank filename only
map("n", "<leader>yn", function()
    local path = vim.fn.expand("%:t")
    if path and path ~= "" then
        vim.fn.setreg("+", path)
        vim.fn.setreg('"', path)
        vim.notify("Yanked: " .. path, vim.log.levels.INFO, { title = "Filename Copied", timeout = 1500 })
    end
end, { desc = "Yank filename of current file" })

-- Inkcell startpage (native TUI, launched in a termd terminal;
-- actions call back into this nvim over $NVIM)
vim.api.nvim_create_user_command("Startpage", function()
    local bin = vim.fn.expand("~/.local/bin/startpage")
    require("mlamkadm.core.terminal").toggle(bin)
end, { desc = "Open inkcell startpage" })
map("n", "<leader>os", function()
    vim.cmd("Startpage")
end, { desc = "Open inkcell startpage" })
