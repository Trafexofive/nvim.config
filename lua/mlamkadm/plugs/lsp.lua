-- LSP setup for Neovim 0.12 (vim.lsp.config / vim.lsp.enable).
--
-- WHY THIS FILE LOOKS DIFFERENT: mason-lspconfig v2 removed the handlers
-- table and auto-enables every installed server with its own default config.
-- The old lspconfig.<server>.setup() handlers were therefore NEVER applied:
-- clangd ran with vanilla flags, no compile-commands discovery, and every
-- other server lost its settings. We now disable mason's automatic_enable and
-- configure servers through vim.lsp.config(), which is the supported path.

return {
    {
        "neovim/nvim-lspconfig",
        event = { "BufReadPre", "BufNewFile" },
        dependencies = {
            "williamboman/mason.nvim",
            "williamboman/mason-lspconfig.nvim",
            "hrsh7th/cmp-nvim-lsp",
            "folke/neodev.nvim",
            "b0o/schemastore.nvim",
        },
        config = function()
            -- Neodev: Lua LSP understands the Neovim runtime/API.
            require("neodev").setup()

            local capabilities = require("cmp_nvim_lsp").default_capabilities()
            capabilities.textDocument.foldingRange = {
                dynamicRegistration = false,
                lineFoldingOnly = true,
            }

            -- Apply capabilities to every server, then merge per-server opts.
            vim.lsp.config("*", { capabilities = capabilities })

            -- ── Global LSP keymaps (every server) ────────────────────────
            vim.api.nvim_create_autocmd("LspAttach", {
                group = vim.api.nvim_create_augroup("UserLspConfig", { clear = true }),
                callback = function(ev)
                    local function map(mode, lhs, rhs, desc)
                        vim.keymap.set(mode, lhs, rhs, { buffer = ev.buf, desc = desc })
                    end

                    vim.bo[ev.buf].omnifunc = "v:lua.vim.lsp.omnifunc"

                    -- Navigation
                    map("n", "gd", vim.lsp.buf.definition, "Go to Definition")
                    map("n", "gD", vim.lsp.buf.declaration, "Go to Declaration")
                    map("n", "gy", vim.lsp.buf.type_definition, "Go to Type Definition")
                    map("n", "gr", vim.lsp.buf.references, "Go to References")
                    map("n", "gi", vim.lsp.buf.implementation, "Go to Implementation")
                    map("n", "<leader>ls", vim.lsp.buf.document_symbol, "LSP: document symbols")

                    -- Information
                    map("n", "K", vim.lsp.buf.hover, "Hover Documentation")
                    map("i", "<C-k>", vim.lsp.buf.signature_help, "Signature Help (insert)")

                    -- Actions
                    map("n", "<leader>rn", vim.lsp.buf.rename, "Rename Symbol")
                    map({ "n", "v" }, "<leader>ca", vim.lsp.buf.code_action, "Code Action")
                    map("n", "<leader>lf", function()
                        require("conform").format({ async = true, lsp_fallback = true })
                    end, "Format buffer")

                    -- Diagnostics
                    map("n", "<leader>e", vim.diagnostic.open_float, "Show Diagnostics")
                    map("n", "[d", vim.diagnostic.goto_prev, "Previous Diagnostic")
                    map("n", "]d", vim.diagnostic.goto_next, "Next Diagnostic")
                    map("n", "[e", function()
                        vim.diagnostic.goto_prev({ severity = vim.diagnostic.severity.ERROR })
                    end, "Prev Error")
                    map("n", "]e", function()
                        vim.diagnostic.goto_next({ severity = vim.diagnostic.severity.ERROR })
                    end, "Next Error")
                    map("n", "<leader>dd", function()
                        require("trouble").toggle("diagnostics")
                    end, "Trouble: Diagnostics")

                    -- Inlay hints. Default on for C/C++ only: clangd hints are
                    -- cheap; other servers can be noisy.
                    local ft = vim.bo[ev.buf].filetype
                    local c_like = ft == "c" or ft == "cpp" or ft == "objc" or ft == "cuda"
                    map("n", "<leader>lh", function()
                        if vim.lsp.inlay_hint and vim.lsp.inlay_hint.toggle then
                            vim.lsp.inlay_hint.toggle(0)
                        end
                    end, "Toggle Inlay Hints")
                    if c_like and vim.lsp.inlay_hint then
                        pcall(vim.lsp.inlay_hint.enable, 0, true)
                    end
                end,
            })

            -- ── Diagnostics ─────────────────────────────────────────────
            vim.diagnostic.config({
                virtual_text = { prefix = "●", spacing = 2 },
                signs = {
                    text = {
                        [vim.diagnostic.severity.ERROR] = " ",
                        [vim.diagnostic.severity.WARN] = " ",
                        [vim.diagnostic.severity.HINT] = " ",
                        [vim.diagnostic.severity.INFO] = " ",
                    },
                },
                underline = true,
                update_in_insert = false,
                severity_sort = true,
                float = { border = "rounded", source = "always" },
                jump = { float = true },
            })

            -- ── mason-lspconfig: install only, NO auto-enable ────────────
            require("mason-lspconfig").setup({
                automatic_enable = false,
                ensure_installed = {
                    "lua_ls",
                    "pyright",
                    "ts_ls",
                    "html",
                    "cssls",
                    "jsonls",
                    "yamlls",
                    "bashls",
                    "dockerls",
                    "gopls",
                    "rust_analyzer",
                    "clangd",
                },
                automatic_installation = true,
            })

            -- ── Per-server configuration via vim.lsp.config ─────────────
            local function configure(name, opts)
                vim.lsp.config(name, opts or {})
                vim.lsp.enable(name)
            end

            -- Lua
            configure("lua_ls", {
                settings = {
                    Lua = {
                        completion = { callSnippet = "Replace" },
                        diagnostics = { globals = { "vim" } },
                        workspace = { checkThirdParty = false },
                        telemetry = { enable = false },
                    },
                },
            })

            -- JSON / YAML schemas
            configure("jsonls", {
                settings = {
                    json = {
                        schemas = require("schemastore").json.schemas(),
                        validate = { enable = true },
                    },
                },
            })
            configure("yamlls", {
                settings = {
                    yaml = {
                        schemaStore = { enable = false, url = "" },
                        schemas = require("schemastore").yaml.schemas(),
                    },
                },
            })

            -- Go
            configure("gopls", {
                settings = {
                    gopls = {
                        analyses = { unusedparams = true },
                        staticcheck = true,
                        gofumpt = true,
                    },
                },
            })

            -- Rust
            configure("rust_analyzer", {
                settings = {
                    ["rust-analyzer"] = {
                        checkOnSave = { command = "clippy" },
                    },
                },
            })

            -- Python
            configure("pyright", {
                settings = {
                    python = {
                        analysis = {
                            typeCheckingMode = "basic",
                            autoImportCompletions = true,
                            useLibraryCodeForTypes = true,
                            diagnosticMode = "openFilesOnly",
                        },
                    },
                },
            })

            -- TypeScript
            configure("ts_ls", {
                settings = {
                    typescript = {
                        inlayHints = {
                            parameterNames = { enabled = "all" },
                            parameterTypes = { enabled = true },
                            variableTypes = { enabled = true },
                            propertyDeclarationTypes = { enabled = true },
                        },
                    },
                },
            })

            -- Shell / Docker
            configure("bashls", {
                settings = {
                    bashIde = {
                        globPattern = "**/*@(.sh|.inc|.bash|.command)",
                        highlightParsingErrors = true,
                    },
                },
            })
            configure("dockerls", {
                settings = {
                    docker = {
                        languageserver = {
                            formatter = { ignoreMultilineInstructions = true },
                        },
                    },
                },
            })

            -- ── C/C++: clangd (ergonomics + performance) ────────────────
            local util = require("lspconfig.util")

            local function find_compile_db(root)
                if not root or root == "" then
                    return nil
                end
                if util.path.exists(util.path.join(root, "compile_commands.json")) then
                    return root
                end
                local candidates = {
                    "build",
                    "out",
                    "builddir",
                    ".build",
                    "cmake-build-debug",
                    "cmake-build-release",
                    "cmake-build-relwithdebinfo",
                    "build/Debug",
                    "build/Release",
                }
                for _, sub in ipairs(candidates) do
                    if util.path.exists(util.path.join(root, sub, "compile_commands.json")) then
                        return sub
                    end
                end
                return nil
            end

            local base_clangd = {
                "clangd",
                "--background-index",
                "--background-index-priority=normal",
                "--header-insertion=never",
                "--completion-style=detailed",
                "--function-arg-placeholders=1",
                "--fallback-style=llvm",
                "--pch-storage=memory",
            }
            if vim.g.cpp_clang_tidy == true then
                table.insert(base_clangd, "--clang-tidy")
            end

            vim.lsp.config("clangd", {
                cmd = base_clangd,
                -- Deterministic project root. NO dirname fallback: that is what
                -- used to spawn one clangd per directory.
                -- nvim 0.12 root_dir signature: function(bufnr, on_dir).
                -- Returning a string (the old lspconfig v1 contract) silently
                -- prevents the server from ever starting.
                root_dir = function(bufnr, on_dir)
                    local fname = vim.api.nvim_buf_get_name(bufnr)
                    local root = util.root_pattern(
                        "compile_commands.json",
                        "compile_flags.txt",
                        ".clangd",
                        ".clang-tidy",
                        "CMakeLists.txt",
                        "meson.build",
                        "build.ninja",
                        "Makefile",
                        "configure.ac",
                        "configure",
                        ".git"
                    )(fname)
                    if root then
                        on_dir(root)
                    end
                end,
                single_file_support = true,
                before_init = function(params, config)
                    -- The runtime resolves root_dir to a string before the
                    -- client starts; params.rootPath may be vim.NIL.
                    local root = config.root_dir
                    if type(root) ~= "string" or root == "" then
                        root = params and params.rootPath
                    end
                    if type(root) ~= "string" or root == "" then
                        return
                    end
                    local db = find_compile_db(root)
                    local cmd = vim.deepcopy(base_clangd)
                    if db and db ~= root then
                        table.insert(cmd, "--compile-commands-dir=" .. db)
                    end
                    config.cmd = cmd
                end,
                on_attach = function(_client, bufnr)
                    local function map(lhs, rhs, desc)
                        vim.keymap.set("n", lhs, rhs, { buffer = bufnr, desc = desc })
                    end
                    map("<leader>cS", "<cmd>ClangdSwitchSourceHeader<CR>", "C/C++: switch source/header")
                    map("<leader>cD", vim.lsp.buf.type_definition, "C/C++: type definition")
                    map("<leader>cl", function()
                        vim.diagnostic.open_float({ scope = "line", focusable = false })
                    end, "C/C++: line diagnostics")
                end,
            })
            vim.lsp.enable("clangd")

            -- ── Java: nvim-jdtls owns the real lifecycle (ftplugin/java.lua),
            -- but keep a sane vim.lsp.config for manual starts.
            if vim.fn.executable("jdtls") == 1 then
                configure("jdtls", {
                    root_markers = { "gradlew", "mvnw", ".git", "pom.xml", "build.gradle" },
                    settings = {
                        java = {
                            signatureHelp = { enabled = true },
                            contentProvider = { preferred = "fernflower" },
                            configuration = {
                                runtimes = {
                                    { name = "JavaSE-17", path = "/usr/lib/jvm/java-17-openjdk", default = true },
                                    { name = "JavaSE-21", path = "/usr/lib/jvm/java-21-openjdk" },
                                },
                            },
                            sources = {
                                organizeImports = { starThreshold = 9999, staticStarThreshold = 9999 },
                            },
                        },
                    },
                })
            end

            -- ── Smelt (optional custom server) ──────────────────────────
            if vim.fn.executable("smelt-lsp") == 1 then
                vim.lsp.config("smeltls", {
                    cmd = { "smelt-lsp" },
                    filetypes = { "smelt" },
                    root_markers = { ".smelt.yml", "smelt.yml", ".git" },
                    single_file_support = true,
                })
                vim.lsp.enable("smeltls")
            end

            -- ── Commands ────────────────────────────────────────────────
            vim.api.nvim_create_user_command("ClangdRestart", function()
                local clients = vim.lsp.get_clients({ name = "clangd" })
                if #clients == 0 then
                    vim.notify("clangd: not attached to any buffer", vim.log.levels.INFO)
                    return
                end
                for _, client in ipairs(clients) do
                    client:stop(true)
                end
                vim.defer_fn(function()
                    vim.api.nvim_exec_autocmds("FileType", { buffer = 0, modeline = false })
                    vim.notify("clangd: restarted", vim.log.levels.INFO)
                end, 200)
            end, { desc = "Restart clangd for the current buffer" })

            -- Root of a live client: nvim 0.12 exposes root_dir as a method,
            -- not a string, so prefer root_dir() then workspace_folders.
            local function resolve_client_root(client)
                local ok, r = pcall(function()
                    return client:root_dir()
                end)
                if ok and type(r) == "string" and r ~= "" then
                    return r
                end
                local wf = client.workspace_folders and client.workspace_folders[1]
                if wf and wf.uri then
                    return vim.uri_to_fname(wf.uri)
                end
                local cfg_root = client.config and client.config.root_dir
                if type(cfg_root) == "string" then
                    return cfg_root
                end
                return nil
            end

            vim.api.nvim_create_user_command("CppInfo", function()
                local clients = vim.lsp.get_clients({ name = "clangd" })
                if #clients == 0 then
                    print("clangd: not attached")
                    return
                end
                for _, client in ipairs(clients) do
                    local root = resolve_client_root(client)
                    local db = find_compile_db(root)
                    print(
                        string.format(
                            "clangd id=%d root=%s compile_db=%s tidy=%s",
                            client.id,
                            root or "?",
                            db or "none (heuristics)",
                            tostring(vim.g.cpp_clang_tidy == true)
                        )
                    )
                end
            end, { desc = "Show clangd root / compilation database" })

            vim.api.nvim_create_user_command("CppGenCompileDb", function()
                if vim.fn.filereadable("CMakeLists.txt") == 0 then
                    vim.notify("No CMakeLists.txt in cwd", vim.log.levels.WARN)
                    return
                end
                if vim.fn.executable("cmake") == 0 then
                    vim.notify("cmake not found on PATH", vim.log.levels.ERROR)
                    return
                end
                vim.notify("Generating compile_commands.json in ./build ...", vim.log.levels.INFO)
                vim.fn.jobstart({ "cmake", "-S", ".", "-B", "build", "-DCMAKE_EXPORT_COMPILE_COMMANDS=ON" }, {
                    on_exit = function(_, code)
                        if code == 0 then
                            vim.notify("compile_commands.json ready (./build)", vim.log.levels.INFO)
                        else
                            vim.notify("cmake failed (exit " .. code .. ")", vim.log.levels.ERROR)
                        end
                    end,
                })
            end, { desc = "Export compile_commands.json via CMake" })

            vim.api.nvim_create_user_command("CppTidyToggle", function()
                vim.g.cpp_clang_tidy = not (vim.g.cpp_clang_tidy == true)
                vim.cmd("ClangdRestart")
                vim.notify("clangd --clang-tidy: " .. tostring(vim.g.cpp_clang_tidy), vim.log.levels.INFO)
            end, { desc = "Toggle clang-tidy for new clangd clients" })
        end,
    },

    -- SchemaStore for JSON/YAML
    {
        "b0o/schemastore.nvim",
        lazy = true,
    },
}
