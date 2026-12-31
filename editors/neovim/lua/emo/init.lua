local config = require('emo.config')
local lsp = require('emo.lsp')

local M = {}

--- @param opts? table
function M.setup(opts)
  config.setup(opts)

  if vim.fn.has('nvim-0.11') == 0 then
    vim.notify_once('emo: Neovim 0.11 or newer is required', vim.log.levels.ERROR)
    return
  end

  -- Insert-mode completion rides Neovim's own `vim.lsp.completion`, but
  -- only on an explicit request: the server advertises no trigger
  -- characters, so nothing opens while typing. `<C-n>` and `<C-p>` open
  -- the menu when it is closed and keep their native meaning — next and
  -- previous candidate — once it is open. Tab does the same off
  -- indentation, and indents where only whitespace precedes the cursor.
  -- The attach event fires whichever way the client was enabled, the
  -- `lsp` default or a user's own `vim.lsp.enable('emo')`, so one
  -- autocommand covers both; `completion = false` hands the server to a
  -- completion plugin instead.
  local function explicit_completion(direction)
    return function()
      if vim.fn.pumvisible() == 1 then
        return vim.api.nvim_replace_termcodes(direction, true, false, true)
      end
      vim.lsp.completion.get()
      return ''
    end
  end

  -- Nothing but whitespace before the cursor is indentation, not the
  -- start of a name, so Tab there keeps its native meaning: it inserts a
  -- tab, which 'expandtab' and 'shiftwidth' turn into indentation.
  local function at_indent()
    local line = vim.api.nvim_get_current_line()
    return line:sub(1, vim.fn.col('.') - 1):match('^%s*$') ~= nil
  end

  local tab = vim.api.nvim_replace_termcodes('<Tab>', true, false, true)

  local function explicit_tab()
    if vim.fn.pumvisible() == 1 then
      return vim.api.nvim_replace_termcodes('<C-n>', true, false, true)
    end
    if at_indent() then
      return tab
    end
    vim.lsp.completion.get()
    return ''
  end

  local group = vim.api.nvim_create_augroup('emo_completion', { clear = true })
  vim.api.nvim_create_autocmd('LspAttach', {
    group = group,
    desc = 'emo: wire insert completion to an explicit keypress',
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if client ~= nil and client.name == 'emo' and config.get().completion then
        -- A lone candidate — the usual answer for a member after a dot —
        -- draws no menu under the default 'completeopt', where only the
        -- word is rewritten and the keypress looks like it did nothing.
        -- `menuone` keeps the single candidate visible; the setting stays
        -- local to this buffer.
        vim.api.nvim_buf_call(args.buf, function()
          vim.opt_local.completeopt:append('menuone')
        end)
        vim.lsp.completion.enable(true, client.id, args.buf, { autotrigger = false })
        vim.keymap.set('i', '<Tab>', explicit_tab, {
          buffer = args.buf,
          expr = true,
          desc = 'emo: indent, or open completion off indentation',
        })
        local navigate = {
          buffer = args.buf,
          expr = true,
          desc = 'emo: open completion, navigate while open',
        }
        vim.keymap.set('i', '<C-n>', explicit_completion('<C-n>'), navigate)
        vim.keymap.set('i', '<C-p>', explicit_completion('<C-p>'), navigate)
      end
    end,
  })

  -- Registering through `vim.lsp.config` keeps this table the single
  -- source of truth: `vim.lsp.config('emo', ...)` from a user config
  -- merges on top of it, and `lsp/emo.lua` hands the same table to
  -- anyone who calls `vim.lsp.enable('emo')` themselves.
  vim.lsp.config('emo', lsp.config())
  vim.lsp.enable('emo', config.get().lsp)
end

return M
