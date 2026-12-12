return {
  {
    "mason-org/mason.nvim",
    opts = function(_, opts)
      opts.ensure_installed = opts.ensure_installed or {}
      vim.list_extend(opts.ensure_installed, { "prettier" })
    end,
  },
  {
    "stevearc/conform.nvim",
    optional = true,
    opts = function(_, opts)
      opts.formatters_by_ft = opts.formatters_by_ft or {}
      -- Prettier understands MDX; markdownlint-cli2 can rewrite ESM and URLs.
      opts.formatters_by_ft["markdown.mdx"] = { "prettier" }
    end,
  },
  {
    "mfussenegger/nvim-lint",
    optional = true,
    opts = function(_, opts)
      opts.linters_by_ft = opts.linters_by_ft or {}
      -- nvim-lint falls back to the "markdown" linters for dotted filetypes.
      opts.linters_by_ft["markdown.mdx"] = {}
    end,
  },
}
