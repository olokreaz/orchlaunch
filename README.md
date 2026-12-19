# OrchLaunch

> [!NOTE]
> This plugin was built with **AI** — pure ✨ **vibe coding** ✨ energy, no plan,
> no spec, just good vibes and `:wq`. Use at your own vibe.

A CLion-style **Run/Debug configuration** system for Neovim: named run
configurations, toolchains, external tools, CMake profiles/presets and CMake
target discovery — driven from JSON files inside a `.orch` project.

Development roadmap: [C/C++ Project Manager](FUTURES.md) and
[Global settings, presets and completion](docs/presets-global-completion.md).

```
:OrchLaunch
┌ Run / Debug Configurations ──────────────────────────────────────────────┐
│  Configurations        │  Details                                         │
│  ● launcher_main       │  Name:  launcher_main                            │
│                        │  Type:  native                                   │
│                        │  Target:  launcher_main                          │
│                        │  Working dir:  …/build/linux-debug               │
│                        │  Console:  embedded                              │
│                        │                                                  │
│  Run(r) Debug(d) Edit(e) New(a) Duplicate(y) Delete(D) Set Active(A)      │
│  Toolchains… External Tools… CMake… Load CMake(m) Close                  │
└──────────────────────────────────────────────────────────────────────────┘
```

## Features

- **Run configurations** — one entry per runnable thing, used for both Run and
  Debug. Types: `native`, `remote-debug`, `compound`.
- **Native run** — embedded/external console, program arguments, environment,
  working directory, `sudo`, and before-launch steps (build / install /
  external tools / `exec`).
- **Before-launch output** — one output window per run, with a configurable
  policy (`showIfError` by default, `show`, `none`, or a file). Set once on the
  `before` block, overridable per step.
- **Macros** — CLion-style `${buildDir}`, `${targetName}`, `${var:name}`,
  `${env:NAME}` and more in paths, arguments and environment values.
  Completion for them in blink.cmp.
- **Toolchains** — C/C++/CMake/debugger paths and environment, referenced by
  name so configurations never duplicate compiler paths. The toolchain debugger
  is the default for native configurations.
- **CMake profiles** — several named ways to configure/build a project
  (toolchain, generator, configure/build/test presets, directories, args, env);
  exactly one active.
- **CMake actions and targets** — configure, build a single target, rebuild,
  clean, install and run CTest from commands; browse every discovered target
  with build/run/debug/edit actions.
- **CMake presets** — reads `CMakePresets.json` / `CMakeUserPresets.json`,
  resolves `inherits` and `include`, expands macros, and can import presets as
  disabled profiles. Open `:OrchLaunchPresets` to browse, create, edit and run
  configure/build/test/package/workflow presets with a draft and diff before saving.
- **Global settings** — `:OrchLaunchSettings` edits user-wide defaults, tools,
  toolchains and language engine configuration in `stdpath("config")/orchlaunch`.
  Explicit project overrides in `.orch` take precedence automatically.
- **Configurable completion** — shared input fields support path macros, filesystem
  suggestions and optional blink.cmp. C++ completion can apply configurable
  category weights, filters and auto-include through the language engine.
- **CMake target discovery** — via the CMake File API (`codemodel-v2`), with
  automatic native run configurations for every target (executables,
  static/shared/module/object libraries and custom targets).
- **clangd integration** — CLion-like indexing: the File API compile commands
  are fed to clangd through the LSP `compilationDatabaseChanges` extension
  (restart on CMake reconfigures, live push on attach), so the project is
  indexable with or without a `compile_commands.json`.
- **Build diagnostics** — compiler errors go to the standard **quickfix** list,
  so trouble.nvim, snacks.nvim and `:copen` render them; no custom diagnostics
  viewer.
- **Keyboard-driven pickers** — every choice (run configurations, CMake
  profiles/presets, targets, toolchains, tools, the `<leader>o` menu) opens a
  compact floating list driven by `j`/`k`, Enter and Esc, with filtering
  and a responsive preview for longer choices. The explicit
  `ui.picker = "select"` option delegates top-level choices to
  `vim.ui.select`. Nested workspace dialogs use the shared OrchLaunch UI.
- **Buffer-based editing** — the `.orch/*.json` files are edited as **plain
  JSON buffers** with highlighting, folding and your own plugins; all state is
  plain JSON on disk.
- **JSON Schema & validation** — autocompletion, hover docs, and semantic
  validation (unknown targets, missing toolchains, cycles, etc.) via
  `jsonls` (vscode-json-language-server).
- **`${...}` completion** — a blink.cmp source offers macros, declared `vars`
  and environment variables inside `.orch/*.json`. See
  [DOCUMENTATION.md](DOCUMENTATION.md#completion-in-blinkcmp).
- **Active configuration** — remembered per project (outside `.orch`).

## Debugging

Debug sessions run through [nvim-dap](https://github.com/mfussenegger/nvim-dap).
OrchLaunch ships two backends — LLDB (`lldb-dap`/`lldb-vscode`) and GDB
(`gdb --interpreter=dap`) — selected per configuration (`adapter = "gdb"` or
`"lldb"`). `native` configurations launch, `remote-debug` attaches (e.g. start
`lldb-server gdbserver :1234 -- ./prog`, then set `connection = "host:port"`).

- **Debugger UI** — `:OrchLaunchDebugger` opens **nvim-dap-view** (or
  nvim-dap-ui) when installed; OrchLaunch does not ship its own debugger panel.
- **Breakpoints** — toggle with `:OrchLaunchToggleBreakpoint`, add a condition
  with `:OrchLaunchBreakpoint <expr>`, a log point with
  `:OrchLaunchLogBreakpoint <msg>`, and manage them all with
  `:OrchLaunchBreakpoints`. They persist per project in `.orch/breakpoints.json`.

If nvim-dap is not installed, OrchLaunch notifies accordingly.

## Requirements

- Neovim ≥ 0.10 (uses `vim.system`, `vim.json`, `vim.fs`)
- CMake on `PATH` (or configured per toolchain) for the CMake features
- Optional: [nvim-dap](https://github.com/mfussenegger/nvim-dap) plus `lldb-dap`
  or `gdb` for debugging
- Optional: [vscode-langservers-extracted](https://github.com/hrsh7th/vscode-langservers-extracted)
  for JSON Schema autocompletion and validation (`jsonls`)

## Installation

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "olokreaz/orchlaunch.git",
  config = function()
    require("orchlaunch").setup({ silent = true })
  end,
}
```

If you keep the plugin as a local directory instead of a git module, point
lazy.nvim at the path (`dir` tells lazy to use the folder as is, without
cloning or updating it):

```lua
{
  dir = vim.fn.expand("~/.config/nvim/lua/orchlaunch"), -- your local checkout
  name = "orchlaunch",
  config = function()
    require("orchlaunch").setup({ silent = true })
  end,
}
```

`setup()` registers the user commands, watches `DirChanged` and loads the
`.orch` project containing the current directory. Options:

```lua
require("orchlaunch").setup({
  root = nil,     -- workspace root to search for .orch (default: cwd)
  silent = true,  -- don't warn when no .orch project is found
  jsonls = true,  -- auto-register JSON Schemas with jsonls (default: true)
  write_schema_ref = false, -- add "$schema" to files on save (default: false)
  runner = {
    -- CMake steps run in a real terminal buffer so their output is visible:
    -- "auto" (default) with a UI, true always, false to capture with vim.system
    cmake_terminal = "auto",
  },
  ui = {
    backend = "buffer",  -- the only backend; kept for compatibility
    picker = "visual",   -- "visual" (floating keyboard list) | "select" (vim.ui.select)
    edit = {
      window = "float",  -- "split" | "vsplit" | "float" | "tab"
      fold_others = false,
      close_on_write = true, -- floats close themselves after :w
    },
    virtual_text = true, -- show resolved executable path in run_configurations.json
  },
})
```

## Quick start

```vim
:OrchLaunchCreateProject          " create .orch in the current directory
:OrchLaunch                       " open the Run/Debug browser
```

Then, in the browser (`:OrchLaunch` / `:OrchLaunchSelectConfig`):

1. **Toolchains…** — add a toolchain (compiler/cmake/debugger).
2. **CMake…** — create/select a CMake profile (or **Import** presets).
3. **Load CMake (m)** — configure and discover CMake targets; native run
   configurations are created for every target and build before launch by
   default. Executables point at their artifact; libraries and custom targets
   keep the executable field empty.
4. **New (a)** — add a configuration, pick a target, save with `<C-s>`.
5. **Run (r)** — run the active/selected configuration.

Everything is stored as JSON under `.orch/`, so it can be reviewed and
committed:

```text
.orch/
├── run_configurations.json
├── external_tools.json
├── toolchain.json
├── cmake_settings.json
└── breakpoints.json
```

## JSON Schema & Language Server Integration

OrchLaunch ships JSON Schemas for all configuration files in `schemas/`:

- `run_configurations.schema.json`
- `external_tools.schema.json`
- `toolchain.schema.json`
- `cmake_settings.schema.json`

When `jsonls` (vscode-json-language-server) attaches to a buffer inside
`.orch/`, OrchLaunch automatically registers the schemas. This gives you:

- **Autocompletion** — field names, enum values (config types, console modes, toolchain types)
- **Hover documentation** — descriptions for every field
- **Validation** — JSON structure errors inline

### Installing jsonls

**Arch Linux:**
```bash
sudo pacman -S vscode-langservers-extracted
```

**npm (cross-platform):**
```bash
npm install -g vscode-langservers-extracted
```

Then ensure `jsonls` is in your PATH and configured in Neovim (via `nvim-lspconfig` or `vim.lsp.config`).

### Manual Schema Setup

If you don't use OrchLaunch's auto-registration, add to your `jsonls` config:

```lua
require('lspconfig').jsonls.setup({
  settings = {
    json = {
      schemas = {
        { fileMatch = { "**/.orch/run_configurations.json" }, url = "https://raw.githubusercontent.com/olokreaz/orchlaunch/master/schemas/run_configurations.schema.json" },
        { fileMatch = { "**/.orch/external_tools.json" }, url = "https://raw.githubusercontent.com/olokreaz/orchlaunch/master/schemas/external_tools.schema.json" },
        { fileMatch = { "**/.orch/toolchain.json" }, url = "https://raw.githubusercontent.com/olokreaz/orchlaunch/master/schemas/toolchain.schema.json" },
        { fileMatch = { "**/.orch/cmake_settings.json" }, url = "https://raw.githubusercontent.com/olokreaz/orchlaunch/master/schemas/cmake_settings.schema.json" },
      }
    }
  }
})
```

### $schema Reference

Add a `$schema` property to your config files for schema support in any editor:

```json
{
  "$schema": "https://raw.githubusercontent.com/olokreaz/orchlaunch/master/schemas/run_configurations.schema.json",
  "configurations": [...]
}
```

OrchLaunch can auto-add this on save with `setup({ write_schema_ref = true })`.

## Configuration files

### Toolchains — `toolchain.json`

```json
{
  "toolchains": [
    {
      "name": "Clang",
      "type": "system",
      "cmake": "cmake",
      "c": "clang",
      "cxx": "clang++",
      "debugger": "lldb",
      "environment": { "CCACHE_DIR": "${workspace}/.ccache" }
    }
  ]
}
```

Paths may be command names (resolved from `PATH`), absolute paths, or paths
relative to `.orch`. A toolchain `environment` is inherited by CMake
configure/build/test/install and by run/debug; the active profile or run
configuration wins on key collisions. `debugger` is the default adapter for
native configurations.

### CMake profiles — `cmake_settings.json`

```json
{
  "cmake": {
    "active": "Debug",
    "profiles": [
      {
        "name": "Debug",
        "source_dir": "${workspace}/engine/CMakeLists.txt",
        "toolchain": "Clang",
        "configure_preset": "debug",
        "build_preset": "debug-build",
        "test_preset": "tests",
        "build_type": "Debug"
      },
      {
        "name": "Release",
        "source_dir": "${workspace}/tools",
        "toolchain": "Gcc",
        "generator": "Ninja",
        "build_dir": "${workspace}/build/release",
        "definitions": { "CMAKE_EXPORT_COMPILE_COMMANDS": "ON" }
      }
    ]
  }
}
```

Exactly one profile is active; Run/Debug, before-launch build/install steps and
target loading all use it. When a `*_preset` is set the corresponding manual
fields are ignored (`cmake --preset`, `cmake --build --preset`, `ctest
--preset`). A legacy flat `[cmake]` table is read as a single `Default` profile.
The **Test preset** field is available for manual profiles and drives
`:OrchLaunchTest`.

Use `:OrchLaunchNew cmake_profile` to create a profile and choose its
`CMakeLists.txt` or source directory. Use `:OrchLaunchCMakeProject` to change the
source of an existing profile and `:OrchLaunchSelectProfile` to switch profiles.
CMake configure, working directory, targets, preset discovery and vcpkg follow
the active profile. A profile with no `source_dir` inherits `cmake.source_dir`
or the workspace root.

### Dependency management

Conan 2 is the default dependency manager. Open it with
`:OrchLaunchDependencies` or `:OrchLaunchConan`. Use a `conan` executable on
PATH. Enable either backend independently:

```lua
require("orchlaunch").setup({
    conan = true,
    vcpkg = false,
})
```

With `vcpkg = true`, `:OrchLaunchVcpkg` opens the same workspace for
`vcpkg.json`. Its checkout can come from `VCPKG_ROOT`, PATH or **Settings**.

The workspace starts on **Dependencies**. Use **Catalogue** to discover
packages, **Profiles** to select the package manager's install configuration,
and **Settings** to inspect its sources. Press `1`–`4` to change sections,
`Tab` to focus the next panel and `/` to search.

- `a` and `d` stage additions and removals. Space marks a batch.
- `f` opens package options or features. `v` sets a version or constraint.
- `u` stages an update for the selected dependency. `U` stages all available
  updates. Conan re-resolves queued version ranges on the next install in
  the workspace session.
- `g` resolves the saved dependency graph. Expand a node with Enter.
- `p` reviews staged changes, `w` applies them, and `i` installs the saved
  manifest. `L` opens the activity log.

Conan supports both `conanfile.txt` and `conanfile.py`. Select the recipe
format in Settings or while creating a recipe. Python literal dependencies and
`default_options` are edited by source range, preserving comments, generators
and unrelated methods. Use `g` to resolve dynamically computed dependencies.
Profiles select and remember host/build profiles and Conan option overrides. Settings select
configured remotes or the local cache and show the output folder, which
defaults to `build/conan`. A successful install records the project's resolved
versions for that profile and output folder.

Both backends follow the active CMake profile's source directory when it is
set. The workspace uses NUI when available and native Neovim floats otherwise.
[Layout sketch](docs/dependency-workspace.md) · [Shared UI API](docs/ui-workspace.md)

### Run configurations — `run_configurations.json`

```json
{
  "configurations": [
    {
      "name": "Game",
      "type": "native",
      "target": "game",
      "args": ["-dev", "-console"],
      "cwd": "${workspace}/build",
      "console": { "mode": "embedded", "keep_open": true, "clear_on_start": true },
      "before": { "tools": ["build", "install", { "type": "external", "tool": "gen-assets" }] }
    }
  ]
}
```

`target` is a CMake target name or an executable path; `console.mode` is
`embedded`, `hidden` or `none`. Supported types: `native`, `remote-debug`,
`compound` (runs child configurations in order).

#### Remote debugging on localhost

A `remote-debug` configuration attaches to a debug server on `connection`
(`host:port`). Two ways to get a server:

- **Plugin-managed** — set `server` (`"lldb-server"` or `"gdbserver"`). The
  plugin starts the server for the program in `symbol`, waits until it listens,
  attaches, and stops the server when the session ends:

  ```json
  {
    "configurations": [
      {
        "name": "Remote tick",
        "type": "remote-debug",
        "symbol": "${workspace}/build/prog",
        "connection": "localhost:1234",
        "adapter": "lldb",
        "server": "lldb-server"
      }
    ]
  }
  ```

- **Started by you** — leave `server` out and start the server yourself, e.g.
  `lldb-server gdbserver :1234 -- ./build/prog`, then debug as usual.

`symbol` is the local executable with debug info (used for symbols and the
program name). `adapter` is `lldb` (lldb-dap) or `gdb`. A `server` without a
`symbol` is reported as an error.

### External tools — `external_tools.json`

```json
{
  "tools": [
    {
      "name": "gen-assets",
      "program": "${workspace}/tools/gen",
      "cwd": "${workspace}",
      "args": ["--release"]
    }
  ]
}
```

## CMake target discovery

`:OrchLaunchLoadCMake` (or `m` / **Load CMake**) requests a `codemodel-v2` reply
from the CMake File API (`<build>/.cmake/api/v1/query/client-orchlaunch/`) and
reads back target names, types and artifact paths.

- The **Target** field of native (and the **Symbol** field of remote-debug)
  configurations becomes a picker: a select of CMake targets plus a free-form
  executable path. Running a target resolves to the built artifact, falling back
  to a filesystem search in the build directory.
- The **last File API reply on disk is reused** when a reconfigure fails (e.g. a
  missing toolchain) and automatically in a fresh session, so targets stay
  available without reconfiguring.
- Loading targets **creates a native run configuration for every target** that
  does not have one yet (name = target, cwd = build directory), including
  static/shared/module/object libraries and custom targets. Executables set
  `target` to the target name; every other kind leaves it empty and records
  `runtime` (`static`, `shared`, `module`, `object`, `utility`, ...). Each
  configuration gets a **Build before launch** action for its own target by
  default, like CLion. Running a configuration without an executable just
  performs its build steps. Existing configurations (including hand-made ones)
  are never touched and their runtime is preserved.
- `:OrchLaunchTargets` (or `t` in the browser) opens the **CMake Targets**
  browser with artifact details and `b`/`r`/`d`/`e` actions for build, run,
  debug and edit-config.

## Buffer-based Editing (New Default UI)

The new default UI edits configuration files as plain JSON buffers:

- **`:OrchLaunchEdit [configs|tools|toolchain|cmake|breakpoints]`** — opens the file in a floating window (`ui.edit.window`). Without arguments, prompts which file. With a file type, opens that file; you can then pick a specific entry (e.g. a configuration name) to jump to it.
- **`:OrchLaunchNew [native|remote-debug|compound|external_tool|toolchain|cmake_profile]`** — creates a new entry with sensible defaults, saves it, and opens the file at the new entry.
- **JSON Schema** — autocompletion and validation via `jsonls`.
- **Semantic validation** — OrchLaunch adds its own diagnostics (via `vim.diagnostic`) for things JSON Schema can't express: unknown CMake targets, missing toolchains, compound cycles, duplicate names, sudo with hidden/none console, etc.
- **Virtual text** — in `run_configurations.json`, native configurations show the resolved executable path as virtual text at the end of the line (toggle with `ui.virtual_text`).
- **Window style** — `ui.edit.window = "split" | "vsplit" | "float" | "tab"` (default `float`). Floating editors close on `:w` (`ui.edit.close_on_write`, default on) and with `q`/`<Esc>`; set `close_on_write = false` to keep them open.

### New Commands

| Command | Description |
| --- | --- |
| `:OrchLaunchEdit [configs\|tools\|toolchain\|cmake\|breakpoints]` | Open a configuration file for editing |
| `:OrchLaunchNew [type]` | Create a new configuration entry |
| `:OrchLaunchSelectConfig` | Select and run a configuration (vim.ui.select) |
| `:OrchLaunchSelectDebug` | Select and debug a configuration |
| `:OrchLaunchSelectTarget` | Select a CMake target |
| `:OrchLaunchSelectToolchain` | Select a toolchain |
| `:OrchLaunchSelectProfile [configure\|build\|all]` | Select a CMake profile |
| `:OrchLaunchSelectPreset [configure\|build]` | Select a CMake preset |
| `:OrchLaunchSelectTool` | Select an external tool |
| `:OrchLaunchRunHere` | Run the configuration under cursor in `run_configurations.json` |

### Legacy commands

| Command | Description |
| --- | --- |
| `:OrchLaunchEditConfig [name]` | Edit a run configuration (opens the JSON buffer) |

## Commands

| Command | Description |
| --- | --- |
| `:OrchLaunch` | Open configurations browser (vim.ui.select) |
| `:OrchLaunchSelect [name]` | Set the active configuration |
| `:OrchLaunchRun [name]` | Run a configuration (active when omitted) |
| `:OrchLaunchDebug [name]` | Debug a configuration (active when omitted) |
| `:OrchLaunchDebugger` | Open the debugger UI (nvim-dap-view / nvim-dap-ui) |
| `:OrchLaunchToggleBreakpoint` | Toggle a breakpoint at the cursor |
| `:OrchLaunchBreakpoint <expr>` | Set a conditional breakpoint at the cursor |
| `:OrchLaunchLogBreakpoint <msg>` | Set a log point at the cursor |
| `:OrchLaunchBreakpoints` | Manage breakpoints (open `breakpoints.json`) |
| `:OrchLaunchClearBreakpoints` | Clear all breakpoints |
| `:OrchLaunchEdit [type]` | Open a configuration file for editing |
| `:OrchLaunchNew [type]` | Create a new configuration entry |
| `:OrchLaunchToolchains` | Manage toolchains (vim.ui.select) |
| `:OrchLaunchExternalTools` | Manage external tools (vim.ui.select) |
| `:OrchLaunchExternalTool <name>` | Run an external tool |
| `:OrchLaunchCMake` | Manage CMake profiles (vim.ui.select) |
| `:OrchLaunchDependencies` | Open the primary enabled dependency manager |
| `:OrchLaunchConan` | Open the Conan 2 workspace |
| `:OrchLaunchVcpkg` | Open the vcpkg workspace when enabled |
| `:OrchLaunchCMakeProject` | Set the CMakeLists.txt for a profile |
| `:OrchLaunchSettings` | Manage global settings |
| `:OrchLaunchProjectSettings` | Edit project settings overrides |
| `:OrchLaunchLanguageEngine` | Edit project language engine overrides |
| `:OrchLaunchPresets` | Browse, edit and run CMake presets |
| `:OrchLaunchImportCMakePresets` | Import CMake presets as disabled profiles |
| `:OrchLaunchLoadCMake` | Configure the project and load its CMake targets |
| `:OrchLaunchOutput` | Toggle the CMake output window |
| `:OrchLaunchRefreshTargets` | Discover CMake targets from an existing build directory (no configure) |
| `:OrchLaunchTargets` | Browse CMake targets (vim.ui.select) |
| `:OrchLaunchConfigure` | Configure with the active CMake profile |
| `:OrchLaunchBuild [target]` | Build the project or a single target |
| `:OrchLaunchRebuild [target]` | Clean and rebuild |
| `:OrchLaunchClean` | Clean build outputs |
| `:OrchLaunchInstall [target]` | Configure, build and install |
| `:OrchLaunchTest` | Build and run the CTest suite |
| `:OrchLaunchCreateProject [dir]` | Create a `.orch` project |
| `:OrchLaunchReload` | Reload all `.orch` files |
| `:OrchLaunchCheck` | Check tools and integrations |
| `:OrchLaunchCancel` | Cancel the running build or external tool step |
| `:OrchLaunchSelectConfig` | Select and run a configuration |
| `:OrchLaunchSelectDebug` | Select and debug a configuration |
| `:OrchLaunchSelectTarget` | Select a CMake target |
| `:OrchLaunchSelectToolchain` | Select a toolchain |
| `:OrchLaunchSelectProfile [kind]` | Select a CMake profile |
| `:OrchLaunchSelectPreset [kind]` | Select a CMake preset |
| `:OrchLaunchSelectTool` | Select an external tool |
| `:OrchLaunchRunHere` | Run config under cursor in run_configurations.json |

## API

```lua
local orch = require("orchlaunch")

orch.setup({ silent = true })
orch.create_project("/path/to/project")

local state = require("orchlaunch.state")
local config = require("orchlaunch.config")

state.add_toolchain(config.toolchain({ name = "Clang", c = "clang", cxx = "clang++" }))
state.add_configuration(config.native({ name = "Game", target = "game" }))
state.add_external_tool(config.external_tool({ name = "gen", program = "gen" }))

state.save()
state.reload()

orch.open()          -- browser (uses configured UI backend)
orch.edit("run_configurations", "Game")  -- edit a config
orch.new("native")   -- create new config
orch.select("Game")  -- set active
orch.run()           -- run active
orch.debug("Attach") -- debug a configuration
```

## Project layout

```text
orchlauncher/
├── lua/orchlaunch/
│   ├── init.lua        -- setup() and the public API
│   ├── config.lua      -- JSON I/O, factories and serialization
│   ├── state.lua       -- the loaded project and the API every module uses
│   ├── presets.lua     -- CMakePresets.json resolution
│   ├── runner.lua      -- run/debug dispatch, before-launch steps
│   ├── process.lua     -- process execution helpers
│   ├── active.lua      -- remembers the active configuration per project
│   ├── types.lua       -- LuaCATS type definitions
│   ├── commands.lua    -- user commands
│   ├── cmake.lua       -- CMake configuration and target discovery
│   ├── breakpoints.lua -- project breakpoints (conditions, persistence)
│   ├── validate.lua    -- semantic validation (diagnostics)
│   ├── edit.lua        -- buffer-based editing UI
│   ├── select.lua      -- vim.ui.select based pickers
│   ├── tool_spec.lua   -- external tool -> process spec (shared defaults)
│   ├── notify.lua      -- one "[orchlaunch]" message helper
│   ├── schemas.lua     -- JSON Schema registration for jsonls
│   ├── debug/          -- DAP glue: backends (lldb, gdb), neutral session,
│   │                      and server.lua (plugin-managed lldb-server/gdbserver)
│   └── ui/             -- shared UI helpers (notifications, env parsing)
├── schemas/            -- JSON Schemas (draft-07)
├── tests/              -- headless test suite
└── README.md
```

## Development

Tests run in an isolated Neovim profile (`NVIM_APPNAME=orch-test`) and never
load your own configuration:

```sh
make lint    # stylua + luacheck + shell syntax
make test    # unit and integration tests (headless)
make e2e     # fixture build, unit tests, tmux UI test, native-debug tmux test
```

Real debugger tests (`lldb-dap`, `gdb`, `lldb-server`, `gdbserver`, `clang++`)
skip with a message when a tool is missing; they never fail for a missing tool.
The tmux tests use their own server (`tmux -L orch`) and do not touch your
tmux sessions.

The test suite is headless and runs all `*_test.lua` files. It resolves the
plugin root and its dependencies relative to itself, so no paths are hardcoded.
Run it through `make test` (it sets `NVIM_APPNAME=orch-test` for you).

Dependencies are looked up in `stdpath("data")/lazy` (and the other standard
plugin locations); point `ORCHLAUNCH_DEPS` at a directory containing them
(`nvim-dap`, `plenary.nvim`) to override.

## License

See the `LICENSE` file in the repository root.