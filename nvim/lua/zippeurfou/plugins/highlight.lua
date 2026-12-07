-- Tree-sitter on nvim-treesitter's `main` branch. `master` is frozen and does not
-- support Neovim 0.12: its locals module crashes on the TSNode[] lists that 0.12's
-- iter_matches returns (vim-illuminate's "attempt to call method 'range'" error).
-- On `main`, nvim-treesitter only installs parsers and queries. Neovim highlights,
-- and what master's modules did (highlight, indent, textobjects, incremental
-- selection) is wired up below, per buffer, like master's attach.

local parsers = {
  "bash", "vimdoc", "html", "javascript", "json", "lua", "markdown", "markdown_inline",
  "python", "query", "regex", "tsx", "typescript", "vim", "yaml", "c", "cpp", "cuda",
  "gitignore", "gitattributes", "go", "latex", "r", "sparql", "sql", "terraform", "dockerfile",
}

-- Keep Vim's own indent for these (master's indent.disable).
local no_ts_indent = { python = true, c = true, cpp = true, yaml = true }

local select_maps = {
  aa = "@parameter.outer", ia = "@parameter.inner",
  af = "@function.outer", ["if"] = "@function.inner",
  ac = "@class.outer", ic = "@class.inner",
  aC = "@call.outer", iC = "@call.inner",
  aA = "@assignment.outer", iA = "@assignment.inner",
  al = "@loop.outer", il = "@loop.inner",
  ai = "@conditional.outer", ii = "@conditional.inner",
  aS = "@statement.outer",
}

local move_maps = {
  goto_next_start = { ["]m"] = "@function.outer", ["]]"] = "@class.outer", ["]s"] = "@statement.outer", ["]i"] = "@conditional.outer", ["]l"] = "@loop.outer" },
  goto_next_end = { ["]M"] = "@function.outer", ["]["] = "@class.outer", ["]S"] = "@statement.outer", ["]I"] = "@conditional.outer", ["]L"] = "@loop.outer" },
  goto_previous_start = { ["[m"] = "@function.outer", ["[["] = "@class.outer", ["[s"] = "@statement.outer", ["[i"] = "@conditional.outer", ["[l"] = "@loop.outer" },
  goto_previous_end = { ["[M"] = "@function.outer", ["[]"] = "@class.outer", ["[S"] = "@statement.outer", ["[I"] = "@conditional.outer", ["[L"] = "@loop.outer" },
}

-- Buffer-local maps, set from FileType after the ftplugin has run, so they win over
-- ftplugin maps such as python's ]] and ]m (as master's per-buffer attach did).
local function map_buffer(buf, lang)
  local function map(modes, lhs, rhs, desc)
    vim.keymap.set(modes, lhs, rhs, { buffer = buf, desc = desc })
  end

  -- Incremental selection: Neovim 0.12 built-in (:h treesitter-incremental-selection).
  -- master's <C-s> (grow by scope) relied on locals queries and has no built-in equivalent.
  -- "child" from Normal selects the smallest node at the cursor; "parent" would skip
  -- one-character nodes (x, i, 1) because the cursor cell already spans them.
  map("n", "<C-space>", function() vim.treesitter.select("child") end, "Start node selection")
  map("x", "<C-space>", function() vim.treesitter.select("parent", vim.v.count1) end, "Grow node selection")
  map("x", "<BS>", function() vim.treesitter.select("child", vim.v.count1) end, "Shrink node selection")

  if not vim.treesitter.query.get(lang, "textobjects") then
    return
  end
  for lhs, capture in pairs(select_maps) do
    map({ "x", "o" }, lhs, function()
      require("nvim-treesitter-textobjects.select").select_textobject(capture, "textobjects")
    end, "Select " .. capture)
  end
  for fn, maps in pairs(move_maps) do
    for lhs, capture in pairs(maps) do
      map({ "n", "x", "o" }, lhs, function()
        require("nvim-treesitter-textobjects.move")[fn](capture, "textobjects")
      end, (fn:gsub("_", " ")) .. " " .. capture)
    end
  end
  map("n", "<leader>a", function()
    require("nvim-treesitter-textobjects.swap").swap_next("@parameter.inner")
  end, "Swap with next parameter")
  map("n", "<leader>A", function()
    require("nvim-treesitter-textobjects.swap").swap_previous("@parameter.inner")
  end, "Swap with previous parameter")
end

return {
  {
    "nvim-treesitter/nvim-treesitter",
    branch = "main",
    lazy = false, -- main does not support lazy-loading
    build = ":TSUpdate",
    config = function()
      require("nvim-treesitter").install(parsers) -- async, and a no-op once installed
      vim.api.nvim_create_autocmd("FileType", {
        group = vim.api.nvim_create_augroup("zippeurfou_treesitter", { clear = true }),
        callback = function(args)
          -- Highlight every buffer that has a parser, as master's highlight.enable did.
          local lang = vim.treesitter.language.get_lang(args.match)
          if not lang or not vim.treesitter.language.add(lang) then
            return -- no parser for this filetype
          end
          vim.treesitter.start(args.buf, lang)
          if not no_ts_indent[lang] and vim.treesitter.query.get(lang, "indents") then
            vim.bo[args.buf].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
          end
          map_buffer(args.buf, lang)
        end,
      })
    end,
  },
  {
    "nvim-treesitter/nvim-treesitter-textobjects",
    branch = "main",
    config = function()
      require("nvim-treesitter-textobjects").setup({
        select = { lookahead = true }, -- jump forward to the textobject, like targets.vim
        move = { set_jumps = true }, -- record moves in the jumplist
      })
    end,
  },
  {
    "RRethy/vim-illuminate",
    event = "BufReadPost",
    opts = { delay = 200 },
    config = function(_, opts)
      require("illuminate").configure(opts)
    end,
    keys = {
      { "]r", function() require("illuminate").goto_next_reference(false) end, desc = "Next Reference", },
      { "[r", function() require("illuminate").goto_prev_reference(false) end, desc = "Prev Reference" },
    },
  },
}
