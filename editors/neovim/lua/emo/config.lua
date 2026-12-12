local M = {}

local defaults = {
  -- Path to the `emo-lsp` executable. Unset means: look for `emo-lsp`
  -- on `PATH`, then for a build inside the Emo checkout.
  server_path = nil,
  -- Path to the `emo` CLI, used by the :Emo* commands. Unset means the
  -- server falls back to `$EMO_BIN`, then to `emo` on `PATH`.
  emo_path = nil,
  -- Directory holding the published package registry, used to complete
  -- names in `import "..."`. Unset means `$EMO_REGISTRY`.
  registry = nil,
  -- Drive insert completion through Neovim's built-in
  -- `vim.lsp.completion`. Nothing opens while typing: `<C-n>`, `<C-p>`,
  -- and Tab ask for the menu, except that Tab with only whitespace before
  -- the cursor indents. The buffer's 'completeopt' gains `menuone`, so a
  -- lone candidate shows in the menu instead of only rewriting the word.
  -- Set false when a completion plugin (nvim-cmp and friends) drives the
  -- server instead.
  completion = true,
  -- Start the language server for `.emo` buffers.
  lsp = true,
}

local state = vim.deepcopy(defaults)

function M.defaults()
  return vim.deepcopy(defaults)
end

function M.get()
  return state
end

function M.setup(opts)
  state = vim.tbl_deep_extend('force', state, opts or {})
end

return M
