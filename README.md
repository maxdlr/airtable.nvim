<p align="center">
  <img width="100" height="83" alt="Airtable_idbbncOsuL_1" src="https://github.com/user-attachments/assets/2ef07cdc-5d24-429d-9a95-98ae3fe39812" />
  <p/>

<h1 align="center">airtable.nvim</h1>

Browse, filter, and preview Airtable records from Neovim.

Define one or more **pickers** (named views with their own filters, sort, and result
layout), open them with a single command or keymap, and view full records as markdown.
Includes a live preview, comment browsing, quick actions to open or copy a record's
Airtable URL, and optional safe editing of specific fields you explicitly configure.

## Requirements

- Neovim ≥ 0.10
- [plenary.nvim](https://github.com/nvim-lua/plenary.nvim)
- [snacks.nvim](https://github.com/folke/snacks.nvim)
- [honcho.nvim](https://github.com/maxdlr/honcho.nvim) with its `focus` and `float` parts, for menus and choices (configure their look through `require('honcho').setup()`)
- A [Nerd Font](https://www.nerdfonts.com/) for the menu icons and pills

## Installation

<details open>
<summary><code>vim.pack</code> (built-in, Neovim ≥ 0.12)</summary>

```lua
vim.pack.add({
  'https://github.com/nvim-lua/plenary.nvim',
  'https://github.com/folke/snacks.nvim',
  'https://github.com/maxdlr/honcho.nvim',
  'https://github.com/maxdlr/airtable.nvim',
})
```

</details>

<details>
<summary><a href="https://github.com/folke/lazy.nvim">lazy.nvim</a></summary>

```lua
{
  'maxdlr/airtable.nvim',
  dependencies = { 'nvim-lua/plenary.nvim', 'folke/snacks.nvim', 'maxdlr/honcho.nvim' },
  opts = { --[[ see Configuration below ]] },
}
```

</details>

<details>
<summary><a href="https://github.com/wbthomason/packer.nvim">packer.nvim</a></summary>

```lua
use({
  'maxdlr/airtable.nvim',
  requires = { 'nvim-lua/plenary.nvim', 'folke/snacks.nvim', 'maxdlr/honcho.nvim' },
  config = function() require('airtable').setup({ --[[ see Configuration below ]] }) end,
})
```

</details>

## Authentication

Your Airtable personal access token is **never** stored in config, it's read from an
environment variable at runtime.

```bash
# ~/.zshrc, ~/.bashrc, etc. — never commit this value.
export AIRTABLE_TOKEN="pat..."
```

Generate a token at [airtable.com/create/tokens](https://airtable.com/create/tokens) with
the `data.records:read` scope, and grant it access to your base. If you configure
`buffer.editable` (see below), the token also needs `data.records:write`.

## Configuration

<details>
<summary><b>Default config</b> (click to expand)</summary>

```lua
require('airtable').setup({
  token_env = 'AIRTABLE_TOKEN',
  base_id = '',
  table_name = '',
  page_size = 20,
  default_filter = 'All records',
  copy_format = 'url',
  keys = {},

  buffer = {
    fields = {
      { key = 'title', field = 'Title' },
      { key = 'status', field = 'Status' },
      { key = 'description', field = 'Description' },
    },
  },

  pickers = {
    {
      name = 'All records',
      result_line = {
        { field = 'Status' },
        { field = 'Title' },
        { field = 'Description' },
      },
    },
  },
})
```

</details>

### Minimum config

```lua
require('airtable').setup({
  token_env = 'AIRTABLE_TOKEN', -- name of the env var holding your token (not the token itself)
  base_id = 'appXXXXXXXXXXXXXX',
  table_name = 'Tickets',
})
```

If you skip `pickers` entirely, `:Airtable` lists every record in `table_name` — no
filters required to get started.

> Every field name above must match your Airtable base's actual column names exactly
> (case-sensitive) — there's no universal default, since this varies by base.

### Recommended config

```lua
require('airtable').setup({
  token_env = 'AIRTABLE_TOKEN',
  base_id = 'appXXXXXXXXXXXXXX',                      -- your Airtable base id
  table_name = 'Tickets',                             -- exact table name (or its "tbl..." id) in that base
  page_size = 20,                                     -- records fetched per API page (Airtable max: 100)
  default_filter = 'Assigned to me',                  -- picker opened by `:Airtable` with no argument

  buffer = {
    fields = {                                        -- rendered in this exact order when a record is opened
      { key = 'title', field = 'Title' },             -- key="title" (any case) is special: the H1 heading
      { key = 'status', field = 'Status' },           -- other keys become their own "## <Key>" section
      { key = 'description', field = 'Description' },
    },

    -- Optional, off by default. This is a WRITE operation — see "Editing fields" below.
    editable = {
      { field = 'Status', type = 'select' },                       -- pick from the field's choices
      { field = 'PR link', type = 'text', name = 'Edit PR link' }, -- edit it directly in the buffer
    },

    autosave = { enabled = true, debounce_ms = 1000 },  -- text edits save 1s after you stop typing
  },

  pickers = {                                           -- one or more named views, switch between them by name
    {
      name = 'Assigned to me',                          -- shown in the picker title; used to select this view
      filters = {                                       -- conditions combined with AND (omit to list everything)
        { field = 'Assignee', value = 'Your Name' },    -- matches even array-shaped fields
        { field = 'Type', value = 'Bug', only = true }, -- only=true: exact match instead
        { field = 'Assignee', value = 'you@co.com', by = 'email' }, -- exact collaborator email match
      },
      sort = { field = 'Priority', order = 'asc' },     -- optional; order: 'asc' or 'desc'
      result_line = {                                   -- columns shown per row, left to right
        { field = 'Title' },                            -- hl omitted: defaults to an identifier color
        { field = 'Status', hl = '#FFA500' },           -- hl: a highlight group or hex color
      },
    },
  },
})
```

### Record styling

Opening a record (and its picker preview) styles each `buffer.fields` entry based on
its key name, no configuration needed:

- Keys containing the word `status`, `assignee`, `reviewer`, `type`, `priority`,
  `label`, `squad` or `application` (plural included: `Reviewers`) render as colored
  pills, one per value. A select value takes its color in Airtable; other values get a
  color derived from their text, so the same value always gets the same color.
- Keys containing the word `name`, `title` or `id` (`ticket_name`, `Ticket ID`, not
  `Paid`) render with heading-style emphasis.
- Everything else renders as plain text with a left border bar.

Colors adapt to your colorscheme and never break the render — if a color can't be
resolved for any reason, the plugin falls back to plain, unstyled text.

### Colors

The plugin defines its highlight groups with `default = true`, linked to groups of your
colorscheme, so any colorscheme works and your own definition wins. They are recreated
after `:colorscheme`.

| Group                  | Used for                                                    | Default link                                                                         |
| ---------------------- | ----------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| `AirtableMenuNavigate` | Menu rows that open something                               | `Function`                                                                           |
| `AirtableMenuEdit`     | Edit rows                                                   | `DiagnosticWarn`                                                                     |
| `AirtableMenuBrowser`  | Browser and link rows                                       | `DiagnosticHint`                                                                     |
| `AirtableMenuCopy`     | Copy rows                                                   | `String`                                                                             |
| `AirtableMenuMuted`    | Secondary rows (Refresh, Resume, Help)                      | `Comment`                                                                            |
| `AirtableValue1`…`7`   | Pills of values without an Airtable color (a value always gets the same one) | `Function`, `String`, `DiagnosticWarn`, `DiagnosticError`, `Keyword`, `DiagnosticHint`, `Constant` |
| `AirtableSection`      | Section headers in the record buffer                        | foreground of `Title`, bold                                                          |
| `AirtableRule`         | The faint line between sections                             | foreground of `Comment`, not italic                                                  |
| `AirtableEmpty`        | Empty values (`—` in the picker, `_Empty._` in the buffer)  | `Comment`                                                                            |

Select values keep the colors they have in Airtable.

```lua
vim.api.nvim_set_hl(0, 'AirtableMenuCopy', { fg = '#D7FF36' })
```

### Copying a record's URL

`copy_format` decides what every *Copy record URL* copies (the title is the
`buffer.name.field` value; a record without one copies the URL):

| Value                | Result                 |
| -------------------- | ---------------------- |
| `'url'` (default)    | `https://airtable.com/…` |
| `'markdown'`         | `[title](url)`         |
| `'title_url'`        | `title — url`          |

<details>
<summary><b>Advanced settings</b> (optional, click to expand)</summary>

#### `buffer.style.section_border_character`: left border glyph

Plain-style sections (heading + body) get a left border bar down the whole section.
Defaults to `"▌"`; override it with any single character. Sections listed in
`buffer.editable` get a distinct border color (default: orange, `"#FFA500"`), override
with `editable_section_border_color`:

```lua
buffer = {
  fields = { --[[ ... ]] },
  editable = { --[[ ... ]] },
  style = {
    section_border_character = '|',
    editable_section_border_color = '#D1FF1B',
  },
},
```

#### `result_line_prefix`: conditional icons

Add a leading icon to a picker's result line based on a record's field value — useful for
status/priority/assignee-style visual markers. Evaluated locally against already-fetched
data (no extra requests). The first matching condition wins; no match means no icon.

```lua
pickers = {
  {
    name = 'Tickets',
    result_line = {
      { field = 'Title' },
      { field = 'Status' },
    },
    result_line_prefix = {
      -- condition uses the same shape as `filters`
      { '📝', { field = 'Status', value = 'In progress' } },
      { '▶️', { field = 'Status', value = 'To do' } },
      { '✅', { field = 'Status', value = 'Done', only = true } },
      -- icon can also be a table to color it: { icon = '...', color = <hl group or hex> }
      { { icon = '󰲶', color = '#FFFFFF' }, { field = 'Status', value = 'Blocked' } },
    },
  },
},
```

#### `result_line[].hl`: conditional per-value colors

Instead of one fixed color per section, `hl` can be a list of `{ value, color }` rules:

```lua
result_line = {
  {
    field = 'Status',
    hl = {
      { value = 'To do', color = '#E32424' },
      { value = 'In progress', color = '#FFBF5E' },
      { value = 'Done', color = '#5F94E3' },
    },
  },
  { field = 'Title' },
},
```

#### `date_format`

Add `date_format` explicitly to a `buffer.fields` or `result_line` entry to override the
auto-detected default:

Dates are shown in your local time (Airtable sends them in UTC). Without `date_format`,
a date-time shows as `datetime` in the record buffer and as `date` in the picker.

| Value                        | Result                                                 |
| ---------------------------- | ------------------------------------------------------ |
| `date_format = 'datetime'`   | 01/01/2026 - 21:09                                     |
| `date_format = 'date'`       | 01/01/2026                                             |
| `date_format = 'time'`       | 21:09                                                  |
| `date_format = 'short_date'` | 27/10, or 10/12/2025 if the year isn't the current one |
| `date_format = 'relative'`   | 3h ago, 2d ago, 5mo ago                                |

```lua
buffer = {
  fields = {
    { key = 'title', field = 'Title' },
    { key = 'created_at', field = 'Created At', date_format = 'datetime' },
  },
},
pickers = {
  {
    name = 'Tickets',
    result_line = {
      { field = 'Title' },
      { field = 'Created At', date_format = 'time' }, -- override: show only "21:09"
    },
  },
},
```

##### `date_formats`: customizing the templates

Override the display template for each mode globally. Placeholders: `{DD}`, `{MM}`,
`{YYYY}`, `{HH}`, `{mm}`.

```lua
require('airtable').setup({
  -- ...
  date_formats = {
    datetime = '{YYYY}-{MM}-{DD} {HH}h{mm}', -- default: '{DD}/{MM}/{YYYY} - {HH}:{mm}'
    date = '{YYYY}-{MM}-{DD}',               -- default: '{DD}/{MM}/{YYYY}'
    time = '{HH}h{mm}',                      -- default: '{HH}:{mm}'
    short_date = '{DD}.{MM}',                -- default: '{DD}/{MM}'
  },
})
```

</details>

## Usage

```vim
:Airtable                  " open the default picker
:Airtable Open bugs        " open a specific picker by name
:AirtableMenu              " the launcher: every picker, then Resume
:AirtableResume            " reopen the last viewed record, or the default picker if none
```

### Launcher

`require('airtable').menu()` lists your pickers, then *Resume*. Give a picker an `icon`,
a `color` (hex) and a `desc` to style its row; the default picker is marked `default`.
Menus share one border color, `menu.border_color`:

```lua
require('airtable').setup({
  menu = { border_color = '#D1FF1B' }, -- default: '#FCB400'
  pickers = {
    { name = 'Mine', icon = '🫱', color = '#D1FF1B', result_line = { --[[ ... ]] } },
    { name = 'Everyone', icon = '🧑‍🤝‍🧑', color = '#36FFFF', desc = 'the team', result_line = { --[[ ... ]] } },
  },
})

vim.keymap.set('n', '<leader>ra', function() require('airtable').menu() end, { desc = 'Airtable' })
```

### Search

Typing in the picker fuzzy-matches the visible result line by default (title, status,
whatever `result_line` shows). Prefix your query with `--` to instead search the full
content of every `buffer.fields` value — description, notes, anything not shown in the
row — useful for finding a record by pasting a snippet, a feature flag name, or any text
that only appears in a long field. Entirely local (no extra API calls): it searches the
records already fetched for the current picker.

```
feature-flag-xyz         " matches only if it's in the visible row
--feature-flag-xyz       " matches anywhere in the record's configured fields
```

The picker opens at once, with a spinner in its title while records load, then the
number of records (`Mine · 12`), or `no records`. `<Tab>` selects records. Pasting an Airtable record URL, or a record id
(`rec` + 14 characters), in the search and pressing `<CR>` opens that record directly,
even though no row matches it (done on confirm, since a URL matches nothing).

Pressing `<CR>` on a record opens an action menu: open the record, open it in a split
to the right, open in browser, copy its URL, *Copy N URLs* when records are selected
(one per line, in `copy_format`), browse comments, and an edit action for every
`buffer.editable` entry.
Select fields open their choices on top of the picker. Text fields open the record
buffer with the cursor at the end of that field, in insert mode, or a float when the
buffer doesn't show that field. Every action keeps the picker open except opening the
record buffer, and gives the focus back exactly where it was (window, cursor, mode).

Inside a record buffer:

| Key    | Action                                                            |
| ------ | ----------------------------------------------------------------- |
| `<CR>` | Actions, those about the field under the cursor first (see below) |
| `go`   | Open the URL under the cursor                                     |
| `za`   | Fold the pane of the cursor to one row, or unfold it              |
| `<C-hjkl>` | Go to the pane on the left, below, above or on the right      |
| `q`    | Save what is pending, then close the record (`:bdelete`)          |
| `?`    | Help: the keys and the menu actions, in a float                   |
| `:w`   | Save pending text edits now, in the background                    |

The record is one buffer for windows, splits, `:e` and `:b`, laid out as panes: floats
anchored to its window. The header is one line on top: the title, the save state and,
when the table has a *last modified time* field, `updated 2d ago`. The record fits the
window, with no page to scroll: short panes take the rows their text needs, long panes
(multiline and rich text) share the rest, and the pane of the cursor opens in full while
the others shrink to a faint `+N lines`. The comments pane, when there are comments,
lists them newest first, those mentioning you first (`<CR>` opens the record in the
browser). Sections inside a pane are separated by a faint virtual line. Opening a record
that a window of the current tab page already shows focuses that window. Floats that
only show information (help, comments) are centered and close with `q` or `<Esc>`.

**Panes: `buffer.layout`.** Without it, panes come from facts only: the title in the
header, then the editable short fields, the editable long fields, the read-only short
fields and the read-only long fields, empty groups skipped, the comments last. To choose:

```lua
buffer = {
  layout = {
    { title = "Ticket", fields = { "Status", "Assignee" }, width = "half" },
    { title = "Links", fields = { "PR link" }, width = "half" }, -- beside "Ticket"
    { title = "Spec", fields = { "Description" } },
    { comments = true },
  },
  stack_below = 100, -- under this window width, half panes stack
},
```

Field names come from `buffer.fields`; an unknown one, or one already in a pane, is
skipped with a warning. Fields in no pane go into a last "Other" pane, and the comments
go last when no `{ comments = true }` pane is listed.

**GitHub PR links.** With [prs.nvim](https://github.com/maxdlr/prs.nvim) installed, a
record's links to GitHub pull requests get more keys. Without it, none of these exist.

| Key  | Action                                                                                   |
| ---- | ---------------------------------------------------------------------------------------- |
| `K`  | That PR's state, branches, checks, reviewers and description in a float. Elsewhere: the usual `K`. |
| `gb` | Open that PR in a prs.nvim buffer (`go` opens it in the browser)                         |

The `<CR>` menu also offers *Open PR in a buffer* on a field holding a PR link. Next to
each PR link, a faint text shows the PR's state, CI and review (`open · CI ✓ · approved`),
fetched in the background once per PR per session (*Refresh* fetches it again).

The `<CR>` menu starts with the field under the cursor: its edit action, *Open link*
when its value holds a URL, and *Copy `<field>`*. Then the record's actions (open in
browser, copy URL, browse comments, refresh) and the other fields' edit actions.

The record buffer has its own filetype, `airtable`, highlighted with the markdown
treesitter parser. Your markdown linters, LSPs and formatters don't attach to it. Hook
into `FileType airtable` if you want something there.

### Binding actions: `keys`

Menu actions have no default key, except the native-like ones above. Bind the ones you
want with `keys` (action id → key). It applies in the record buffer and in the picker
(its list and its input); every action is also a normal-mode `<Plug>` mapping for the
record buffer, named `<Plug>(airtable-<id>)` with dashes (`<Plug>(airtable-open-split)`).

```lua
require('airtable').setup({
  keys = { open_split = '<leader>as', copy_url = '<leader>ay', ['edit:Status'] = '<leader>es' },
})
vim.keymap.set('n', '<leader>ac', '<Plug>(airtable-comments)')
```

| Id             | Where         | Action                                                        |
| -------------- | ------------- | ------------------------------------------------------------- |
| `open`         | picker        | Open the record                                               |
| `open_split`   | both          | Open it in a vertical split to the right                      |
| `browser`      | both          | Open it in the browser                                        |
| `copy_url`     | both          | Copy its URL, in `copy_format`                                |
| `copy_urls`    | picker        | Copy the selected records' URLs                               |
| `comments`     | both          | Browse its comments                                           |
| `refresh`      | record buffer | Reload the record                                             |
| `help`         | record buffer | The help float                                                |
| `fold`         | record buffer | Fold or unfold the pane (`za`)                                |
| `open_link`    | record buffer | Open the link in the field under the cursor                   |
| `open_pr`      | record buffer | Open that PR in a prs.nvim buffer                             |
| `copy_field`   | record buffer | Copy the field under the cursor                               |
| `edit:<field>` | both          | Edit that `buffer.editable` field (select fields: its choices) |

### Lua API

```lua
local airtable = require('airtable')

airtable.parse_record_url('https://airtable.com/appX/tblY/recZ…') -- 'recZ…', or nil
airtable.open_record('recZ…')                    -- a record id or a record URL
airtable.open_record(url, { split = true })      -- in a vertical split to the right
airtable.hover_record(url)                       -- a read-only float near the cursor (async, cached 60 s)

-- A picker (the default one, or { picker = 'name' }) that hands the choice to you
-- instead of showing the action menu. Nothing is written to Airtable.
airtable.pick_record({ picker = 'Mine' }, function(record_id, url) end)
```

### Editing fields

> **This writes to Airtable.** Only fields you explicitly list in `buffer.editable` can
> ever be edited.

- **`type = 'text'`** — edit the field directly in the record buffer, with any Vim
  motion or operator. Changes are saved automatically `buffer.autosave.debounce_ms`
  (default 1000) after an edit in normal mode or after you leave insert mode, never
  while you're typing, all changed fields in one request. They're also saved right away
  on `:w`, when you leave the buffer, and when Neovim exits. Saves never block the
  cursor; only closing the buffer or quitting Neovim waits for one still running.
  - A text field that isn't in `buffer.fields` is edited from the menus in a float:
    `<C-CR>` saves, `q` closes and keeps the text as a draft for next time. `<C-CR>`
    needs a terminal that sends it distinctly (kitty, WezTerm, Ghostty, Alacritty,
    iTerm2 with CSI u).
  - Everything that isn't an editable field is read-only. Typing there is refused, and
    an edit that crosses into it (e.g. `dG`) is reverted, keeping your field changes.
  - Single-line fields (single line text, URL, email, phone, number) can't get a line
    break. Number fields are sent as numbers, and an empty number field clears it.
  - Supported for text and number fields. Other field types listed as `text` stay
    read-only, with a warning.
  - The end of the title line shows the save state: `● unsaved`, `… saving`,
    `✓ saved`, or `✗ not saved` (it retries with your next edit, and `:w`). Each
    successful save also toasts which fields were saved. While
    edits are unsaved the buffer is `'modified'`, so `:q` warns you.
  - Set `buffer.autosave.enabled = false` to only save on `:w`.
- **`type = 'select'`** — opens a picker listing the field's choices, with their
  Airtable colors and the current value selected. Pressing `<CR>` on a choice saves it
  immediately, then the record buffer refreshes in place (unsaved text edits are saved
  first and kept). On a multiple select, `<Tab>` toggles values and `<CR>` saves them
  all.

### Keymaps

```lua
vim.keymap.set('n', '<leader>aa', function() require('airtable').menu() end, { desc = 'Airtable' })
vim.keymap.set('n', '<leader>ab', function() require('airtable').open('Open bugs') end, { desc = 'Airtable: open bugs' })
vim.keymap.set('n', '<leader>ar', function() require('airtable').resume() end, { desc = 'Airtable: resume' })
```

## Scope

- Read-only by default. The only write operation is editing a field you've explicitly
  listed in `buffer.editable`.
- No local caching of records — every command re-fetches them from the API. The table
  schema (field types, select choices, table id) is cached for the session.

## Development

```sh
make test   # headless Neovim + plenary.nvim (set PLENARY_DIR to point at your copy)
```
