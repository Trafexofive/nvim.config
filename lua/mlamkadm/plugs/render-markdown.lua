-- render-markdown.nvim — inline markdown rendering (complements mkdnflow nav + glow preview)
return {
    enabled = false, -- disabled while mdrender.nvim active (both decorate same text); remove to restore
    "MeanderingProgrammer/render-markdown.nvim",
    ft = { "markdown", "md" },
    dependencies = { "nvim-treesitter/nvim-treesitter" },
    opts = {
        file_types = { "markdown", "md" },
        render_modes = { "n", "i" },
    },
}
