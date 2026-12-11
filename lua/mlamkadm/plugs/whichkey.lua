return {
    "folke/which-key.nvim",
    event = "VeryLazy",
    init = function()
        vim.o.timeout = true
        vim.o.timeoutlen = 300
    end,
    opts = {
        spec = {
            { mode = "n", "<leader>t", group = "Terminal / Tabs" },
            { mode = "n", "<leader>f", group = "Find / Telescope" },
            { mode = "n", "<leader>g", group = "Git" },
            { mode = "n", "<leader>l", group = "LSP" },
            { mode = "n", "<leader>s", group = "Save / Session" },
            { mode = "n", "<leader>c", group = "Code / Clear" },
            { mode = "n", "<leader>b", group = "Buffers" },
            { mode = "n", "<leader>x", group = "Diagnostics / Quickfix" },
            { mode = "n", "<leader>y", group = "Yank path" },
            { mode = "n", "<leader>m", group = "Make / Build" },
            { mode = "n", "<leader>h", group = "Git hunks (gitsigns)" },
            { mode = "n", "<leader>d", group = "Debug (DAP)" },
            { mode = "n", "<leader>p", group = "Paste / Project" },
            { mode = "n", "<leader>i", group = "Import / Insert" },
        },
    },
}
