-- mdrender.nvim — WYSIWYG GitHub-style markdown in the buffer (kitty graphics, math via MathJax).
-- Toggle back to raw: edit in insert mode (decorations hide), or disable this spec.
-- NOTE: do not enable together with render-markdown.nvim (both decorate same text);
-- render-markdown spec is disabled while this is active (see render-markdown.lua).
return {
    "bstellato/mdrender.nvim",
    ft = { "markdown", "md" },
    build = "cd node && npm install",
    opts = {},
}
