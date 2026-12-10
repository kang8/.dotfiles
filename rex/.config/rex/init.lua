-- Started as a migration of the Herdr (~/.config/herdr/config.toml) and kitty
-- (~/.config/kitty/kitty.conf) key bindings.

-- Herdr (prefix ctrl+q)
rex.bind("ctrl+q>ctrl+q", "pane.send_key", { key = "ctrl+q" })
rex.bind("ctrl+q>v", "pane.split", { direction = "right" })
rex.bind("cmd+n", "pane.split", { direction = "right" })
rex.bind("ctrl+q>z", "pane.zoom")
rex.bind("cmd+a", "pane.zoom")
rex.bind("ctrl+q>1", "client.tab.goto", { index = 1 })
rex.bind("ctrl+q>2", "client.tab.goto", { index = 2 })
rex.bind("ctrl+q>3", "client.tab.goto", { index = 3 })
rex.bind("ctrl+q>4", "client.tab.goto", { index = 4 })
rex.bind("ctrl+q>5", "client.tab.goto", { index = 5 })
rex.bind("ctrl+q>6", "client.tab.goto", { index = 6 })
rex.bind("ctrl+q>7", "client.tab.goto", { index = 7 })
rex.bind("ctrl+q>8", "client.tab.goto", { index = 8 })
rex.bind("ctrl+q>9", "client.tab.goto", { index = 9 })
rex.bind("cmd+1", "client.tab.goto", { index = 1 })
rex.bind("cmd+2", "client.tab.goto", { index = 2 })
rex.bind("cmd+3", "client.tab.goto", { index = 3 })
rex.bind("cmd+4", "client.tab.goto", { index = 4 })
rex.bind("cmd+5", "client.tab.goto", { index = 5 })
rex.bind("cmd+6", "client.tab.goto", { index = 6 })
rex.bind("cmd+7", "client.tab.goto", { index = 7 })
rex.bind("cmd+8", "client.tab.goto", { index = 8 })
rex.bind("cmd+9", "client.tab.goto", { index = 9 })
rex.bind("ctrl+q>p", "client.tab.previous")
rex.bind("shift+cmd+h", "client.tab.previous")
rex.bind("ctrl+q>n", "client.tab.next")
rex.bind("shift+cmd+l", "client.tab.next")
-- Same keys as herdr: h/l switch tabs, j/k switch sessions (herdr workspaces)
rex.bind("shift+cmd+k", "session.previous")
rex.bind("shift+cmd+j", "session.next")
rex.bind("ctrl+q>c", "client.tab.new")
rex.bind("shift+cmd+[BracketLeft]", "client.tab.previous")
rex.bind("shift+cmd+[BracketRight]", "client.tab.next")
rex.bind("ctrl+q>g", "session.switch")
rex.bind("shift+cmd+u", "pane.view_activity")

-- kitty
-- cmd+enter and cmd+w reach the program (kitty: bare map / no_op)
rex.bind("cmd+enter", "pane.send_key", { key = "cmd+enter" })
rex.bind("cmd+w", "pane.send_key", { key = "cmd+w" })
rex.bind("ctrl+cmd+1", "client.tab.goto", { index = 1 })
rex.bind("ctrl+cmd+2", "client.tab.goto", { index = 2 })
rex.bind("ctrl+cmd+3", "client.tab.goto", { index = 3 })
-- Herdr navigate.sh: nvim gets the key for smart-splits, which calls `rex focus` at its edge.
for key, direction in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
  rex.bind("alt+" .. key, function(ctx)
    local proc = ctx.block_id and rex.block.call("com.superlogical.terminal", "process", { block_id = ctx.block_id })
    if proc and proc.foreground and proc.foreground.argv0:match("n?vim$") then
      rex.block.call("com.superlogical.terminal", "input", { block_id = ctx.block_id, parts = { { key = "alt+" .. key } } })
    else
      rex.session.focus_direction{ session_id = ctx.session_id, direction = direction }
    end
    return true
  end)
end

-- kitty send_text: sequences zsh and nvim bind, which Rex would otherwise encode as legacy keys.
local terminal_flavor = "com.superlogical.terminal"
local function send_text(data)
  return function(ctx)
    if not ctx.block_id then return end
    rex.block.call(terminal_flavor, "write", { block_id = ctx.block_id, data = data })
    return true
  end
end
rex.bind("ctrl+shift+f", send_text("\27[102;6u")) -- fzf_rg in zsh
rex.bind("ctrl+shift+m", send_text("\27[109;6u")) -- fzf_man in zsh
rex.bind("cmd+alt+k", send_text("\27[107;11u")) -- send Claude Code status in nvim

-- Herdr quote-selection.sh: quote the clipboard into the focused Claude Code draft.
-- Typed LF inserts a newline in Claude Code but runs the line in a shell, so other panes are skipped.
local terminal = "com.superlogical.terminal"
rex.action{
  name = "quote_selection",
  title = "Quote Selection into Claude Code",
  run = function(ctx)
    local proc = rex.block.call(terminal, "process", { block_id = ctx.block_id })
    if not (proc and proc.foreground and proc.foreground.argv0 == "claude") then return end
    -- The server has no LANG, so pbpaste turns non-ASCII into "?"; force UTF-8.
    local r = rex.exec({ "/usr/bin/env", "LANG=en_US.UTF-8", "pbpaste" })
    local text = r and r.ok and r.stdout:gsub("\n+$", "") or ""
    if text == "" then return end
    local quote = ("\n" .. text):gsub("\n", "\n> "):sub(2)
    rex.block.call(terminal, "write", { block_id = ctx.block_id, data = quote .. "\n\n" })
  end,
}
rex.bind("shift+cmd+r", "quote_selection")

-- Herdr continue-session.sh: after idle-compact-nudge.py blocks a prompt, continue this Claude session in a new pane.
local continue_script = os.getenv("HOME") .. "/.config/rex/continue-session.sh"
rex.action{
  name = "continue_session",
  title = "Continue This Claude Session in a New Pane",
  run = function(ctx)
    if not ctx.block_id then return end
    local r = rex.exec({ "/bin/sh", continue_script, ctx.block_id }, { timeout = 30 })
    if not (r and r.ok) then
      rex.log("error", "continue_session: " .. tostring(r and r.stderr))
    end
  end,
}
rex.bind("shift+cmd+i", "continue_session")

-- kitty/herdr ctrl+shift+e: hint the links of the focused pane in a layer laid over it.
local link_script = os.getenv("HOME") .. "/.config/rex/link-hints.py"
local function find_rect(node, block_id)
  if not node then return nil end
  if node.block_id == block_id then return node.rect end
  if node.split then
    return find_rect(node.split.before, block_id) or find_rect(node.split.after, block_id)
  end
end

rex.action{
  name = "link_hints",
  title = "Open a Link in the Pane",
  keywords = "hints url hyperlink",
  run = function(ctx)
    local view = ctx.block_id and rex.session.view{ session_id = ctx.session_id }
    if not view then return end
    local window, rect
    for _, w in ipairs(view.windows) do
      for _, layer in ipairs(w.layers or {}) do
        rect = rect or find_rect(layer.layout, ctx.block_id)
      end
      if rect then window = w break end
    end
    if not rect then return end
    -- Zoom keeps the layout rects; a zoomed pane fills the window.
    if ctx.block_id == window.zoomed_block_id or ctx.block_id == window.tiled_zoomed_block_id then
      rect = { 0, 0, 1, 1 }
    end
    -- No layer, and no message to dismiss, when the pane has no links.
    local check = rex.exec({ "/opt/homebrew/bin/python3", "-I", link_script, "--check", ctx.block_id })
    if not (check and check.ok) then return end
    local ok, err = rex.session.new_layer{
      session_id = ctx.session_id,
      window_id = window.window_id,
      bounds = rect,
      focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = { command = { "/opt/homebrew/bin/python3", "-I", link_script, ctx.block_id } },
      },
    }
    if not ok then
      rex.log("error", "link_hints: " .. tostring(err))
      return
    end
    -- No app sizes the layer's terminal, so it stays 80x24; give it the pane's size.
    local size = rex.block.call(terminal, "size", { block_id = ctx.block_id })
    if size then
      rex.block.call(terminal, "resize", { block_id = ok.block_ids[1], columns = size.columns, rows = size.rows })
    end
  end,
}
rex.bind("ctrl+shift+e", "link_hints")
