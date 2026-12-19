# OrchLaunch configuration layer

Configuration is split by responsibility. `config.lua` owns JSON I/O,
factories and serialization; `state.lua` owns the single loaded project and
the API every other module uses. No other module parses JSON directly.

```text
.orch/
├── run_configurations.json
├── external_tools.json
├── toolchain.json
└── cmake_settings.json
```

## Toolchains — `toolchain.json`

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

Tool paths may be command names (resolved from `PATH`), absolute paths, or
paths relative to `.orch`. `gdb` and `lldb` are recognized as debuggers.

`type` controls how the toolchain is used:

- `system` — the host's own compilers and libraries; CMake gets only `c`/`cxx`.
- `unix` — for cross or small standalone builds. An optional `sysroot` is
  passed as `-DCMAKE_SYSROOT=<path>` (relative paths resolve against `.orch`),
  so you can point CMake at a target root without writing a CMake toolchain file.
  `sysroot` is ignored for `system` and `msvc` (validation warns about it).
- `msvc` — a Windows target built from any host with LLVM tools: sets
  `-DCMAKE_SYSTEM_NAME=Windows`, the clang target (`target`, default
  `x86_64-pc-windows-msvc`), and `lld-link`/`llvm-lib`/`llvm-rc`. Optional `sdk`
  is a Windows SDK + CRT root in `crt/` and `sdk/` layout (e.g. `xwin splat`
  output); its include and library paths are passed as `/imsvc` and `/libpath:`.
  Use `clang-cl` for `c`/`cxx`.

`sysroot` alone only sets the search root. For a real cross build CMake usually
also needs `CMAKE_SYSTEM_NAME` and friends, which still belong in a CMake
toolchain file (use `cmake` presets with `toolchainFile` for that).
`environment` is inherited by CMake configure/build/test/install and by
run/debug; the active profile or run configuration overrides it on key
collisions. The toolchain `debugger` is the default for native configurations;
a configuration can still select its own adapter where one is supported.

## CMake profiles — `cmake_settings.json`

CLion-style CMake profiles: several named ways to configure/build the project,
each with its own toolchain, presets, generator, directories, args and
environment. Exactly one profile is active; Run/Debug, the build/install
before-launch steps and target loading all use it. References a toolchain by
name; never duplicates compiler paths.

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
        "build_type": "Release",
        "build_dir": "${workspace}/build/release",
        "definitions": { "CMAKE_EXPORT_COMPILE_COMMANDS": "ON" }
      }
    ]
  }
}
```

A legacy flat `cmake` object (the single-settings form, without `profiles`) is
read as one profile named `Default`, so existing projects keep working.

Profile fields: `name`, `kind` (`configure`/`build` for imported preset
profiles), `toolchain`, `configure_preset` / `build_preset` / `test_preset`,
`generator`, `build_type`, `build_dir`, `install_dir`, `configure_args`,
`build_args`, `install_args`, `definitions` and `environment`. clangd-related
options live in `language_engine.json` instead (see
[clangd integration](#clangd-integration)).

### CMake source per profile

Set `source_dir` on a profile to a source directory or its `CMakeLists.txt`.
`:OrchLaunchNew cmake_profile` prompts for the source when creating a profile.
`:OrchLaunchCMakeProject` changes the source for a selected profile.
Leave the field empty to inherit the top-level `cmake.source_dir` or the workspace
root. Relative values in JSON resolve from `.orch`, so use
`${workspace}/engine` for directories under the workspace.

Configure `-S`, the working directory, the default build tree, preset discovery
and target loading follow the active profile. Give different projects different
build directories. Preset imports retain their source directory so two projects
can both use a preset named `dev`.

When a `*_preset` is set the corresponding manual fields are ignored: configure
uses `cmake --preset`, build uses `cmake --build --preset`, test uses
`ctest --preset`. The manual fields remain the fallback when no preset is
selected.

## Global settings and project inheritance

Run `:OrchLaunchSettings` from any directory and select a document to edit.
By default the files live under `stdpath("config")/orchlaunch`
(usually `~/.config/nvim/orchlaunch`).

| File | Purpose |
| --- | --- |
| `settings.json` | UI, runner and dependency-manager settings |
| `language_engine.json` | Language-specific defaults |
| `toolchain.json` | Shared named compiler and debugger toolchains |
| `external_tools.json` | Shared named external tools |

The precedence is built-in defaults, Lua setup, global JSON, project JSON.
Objects inherit by field, arrays replace earlier arrays, and explicit false
values override inherited true values. Named toolchains and tools merge by
name, with project fields overriding shared entries. Removing a local override
restores the inherited value. Project files are kept in `.orch` and remain
portable. Use `:OrchLaunchProjectSettings` to edit the project's general overrides.
A different global location can be supplied as `setup({ global_config_dir = "/path/to/orchlaunch" })`.

For common form input, put the following inside the global or project
`settings.json`.

```json
{
  "ui": {
    "completion": {
      "enabled": true,
      "auto": true,
      "backend": "native",
      "providers": ["macros", "paths"],
      "variables": { "project_source": "sourceDir" }
    }
  }
}
```

Press Tab or Ctrl-Space to complete, Enter to accept a suggestion or submit
the field, and Esc to cancel. A path such as `${cmake_dir}/src/` retains its
macro spelling while suggestions look up the expanded filesystem location.
Choose `backend: "blink"` to use an installed blink.cmp. CMake preset fields
use CMake macros such as `${sourceDir}` and `$env{NAME}`.

## CMake presets — `CMakePresets.json`

`CMakePresets.json` and `CMakeUserPresets.json` are read from the CMake project
directory of the active profile.
`include` directives are followed recursively and presets are resolved through
`inherits` (dict fields such as `cacheVariables` and `environment` are merged;
arrays are replaced; hidden presets can be edited in the workspace and are excluded
from runnable selections). CMake requires unique preset names within each preset
type across both documents and their includes. Earlier entries in an
`inherits` list take precedence over later ones.

Open `:OrchLaunchPresets` for the document workspace. Choose Configure, Build,
Test, Package or Workflow, or browse the individual source documents. Use the
on-screen actions to create, edit, duplicate or remove entries, review the
pending diff, validate/apply the draft, reload or discard it. The build list
shows the effective configuration and linked configure preset. The right
preview pins the resolved configure relationship, build directory, generator,
architecture and targets above the editable fields. Filter by name, linked
configure preset, build type, directory or target. Press Enter on
`configurePreset` or `configuration` to choose a new value using the shared
modal picker. Workspace selections use OrchLaunch's compact picker, with a
scrollable preview for longer choices, `/` to filter, and Esc to cancel.
New entries can
be saved in either root document. Included files retain their original location.
Execution uses the local CMake/CTest/CPack preset commands after validation.
A modified file on disk blocks saving the draft until the conflict is resolved.

Importing presets is explicit: `:OrchLaunchImportCMakePresets` (or **Import
presets** in the profile manager) creates one **disabled** profile per visible
configure preset and one per visible build preset. A profile is named after the
preset's `displayName` (macros expanded), which is what CMake itself shows;
presets without one fall back to `name`. The `configure_preset` / `build_preset`
fields always store the real preset names, so the profile name may differ from
the preset it points at. A name taken by another profile is disambiguated
(`<name> (<kind>)`, then `<name> (<kind> 2)`, …). Importing again adds nothing —
existing profiles are matched by their source directory and preset keys, so editing a
`displayName` never renames or duplicates them.

The profile manager (`:OrchLaunchCMake`) lists the profiles with `vim.ui.select`
and opens the chosen one as a JSON buffer for editing. Creating, toggling and
importing are plain buffer actions:
`:OrchLaunchNew cmake_profile` creates a manual profile, `enabled` is a field in
the JSON, and `:OrchLaunchImportCMakePresets` imports presets as disabled
profiles.

Manual profiles expose every field — name, enabled, toolchain, generator, build
type, directories, **test preset**, args, definitions and environment — and
never reference configure/build presets. A new profile is pre-filled with `generator = "Ninja"` and
`build_type = "Debug"`; the generator select lists the common CMake generators
(and keeps a custom value if one was set).

Preset-derived profiles are **read-only**: they are imported from
`CMakePresets.json` / `CMakeUserPresets.json` (and their includes) and cannot be
created or edited here — only viewed. Change the preset file and re-import
instead.

The active profile's configure preset's `binaryDir` (after macro expansion)
becomes the build directory; otherwise the profile's `build_dir` applies,
defaulting to `<source>/build`.

Macros supported in preset values: `$env{VAR}`, `$penv{VAR}`,
`${sourceDir}`, `${sourceParentDir}`, `${sourceDirName}`, `${fileDir}`,
`${presetName}`, `${hostSystemName}`, `${pathListSep}`, `${dollar}`.

The project toolchain is applied to a configure preset only when the preset
does **not** already define `CMAKE_C_COMPILER` / `CMAKE_CXX_COMPILER` /
`CMAKE_TOOLCHAIN_FILE` or a `toolchainFile`; in that case
`-DCMAKE_C_COMPILER` / `-DCMAKE_CXX_COMPILER` are injected from the toolchain
(the configured one, else the first defined).

## Loading targets

Run `:OrchLaunchLoadCMake` (or press `m` / the **Load CMake** button in the
browser) to configure the
project and discover its targets. Targets are read through the CMake File API
(`codemodel-v2`): the plugin drops a query in
`<build>/.cmake/api/v1/query/client-orchlaunch/` before configuring, then reads
the codemodel reply for target names, types and built-artifact paths. The result
is cached in runtime data (discarded on reload).

The last File API reply already present in the build directory is also used as a
fallback: when a reconfigure fails (for example a missing toolchain or
`VCPKG_ROOT`), and automatically when opening a configuration editor in a fresh
session. Previously discovered targets therefore stay available without
reconfiguring. A warning is shown with the configure error on a failed
reconfigure.

Once targets are known, the **Target** field of native (and the **Symbol** field
of remote-debug) configurations becomes a picker: a CMake-target select plus a
free-form executable-path field (`(executable path…)`). Choosing a target stores
its name; running it resolves to the artifact path reported by CMake, falling
back to a filesystem search in the build directory.

Loading targets also creates a native run configuration for every CMake
target the File API reports — executables, static/shared/module/object
libraries and custom targets. The configuration is named after the target, its
working directory is the CMake build directory and its `runtime` records the
target kind (`executable`, `static`, `shared`, `module`, `object`, `utility`,
...). Executables set `target` to the target name; every other kind has no
executable, so its `target` stays empty. All configurations get a build step
for **their own target** before launch by default (CLion style); running such a
configuration executes its build steps and nothing else. Existing configurations are never
touched — a configuration created by hand before the File API is parsed
keeps its runtime and executable — and each new configuration is saved
immediately, so this is safe to run repeatedly.

### clangd integration

OrchLaunch feeds the CMake compile commands to clangd through the LSP
`compilationDatabaseChanges` extension (https://clangd.llvm.org/extensions), so
the project is indexed with CLion-like behaviour: **with or without a
`compile_commands.json` on disk**, and it follows CMake reconfigures.

- `:OrchLaunchClangd` — (re)starts clangd with the current compile commands
  baked into `initializationOptions.compilationDatabaseChanges`. The restarted
  client keeps the user's clangd configuration (cmd, capabilities, settings)
  from nvim-lspconfig / mason-lspconfig / LazyVim.
- After `:OrchLaunchLoadCMake`, `:OrchLaunchRefreshTargets` or a successful
  `:OrchLaunchConfigure`, the plugin fires the `User OrchLaunchCMakeSynced`
  event and clangd is restarted automatically — but only when the commands
  actually changed. Set `"sync": false` in `language_engine.json` to disable.
- When clangd is started by anything else (e.g. you just open a `.cpp` file),
  the `LspAttach` hook pushes the current commands live via
  `workspace/didChangeConfiguration`, so even the first parse is correct.

Where do the commands come from?

1. The exact `compile_commands.json` in the build directory, when present
   (`CMAKE_EXPORT_COMPILE_COMMANDS`). This is clangd's native format, used
   verbatim.
2. Otherwise they are reconstructed from the CMake File API replies the plugin
   already reads: `codemodel-v2` compile groups (compiler fragments, defines,
   includes, language standard) plus the `toolchains-v1` compiler paths. For
   cross toolchains the toolchain's implicit include directories (the sysroot
   headers) are added as `-isystem`, which is what makes a buildroot-style
   toolchain indexable from the host. Reconstructed commands use the compiler
   recorded by CMake, the CMake cache, or `cc`/`c++` on `PATH`.

Both paths are exercised by `tests/clangd_compile_commands_test.lua`.

#### clangd configuration — `language_engine.json` (per-language, with inheritance)

The clangd (language engine) configuration is stored globally in
`stdpath("config")/orchlaunch/language_engine.json` and per project in
`.orch/language_engine.json`, edited with `:OrchLaunchLanguageEngine` (or the
`language_engine` entry of `:OrchLaunchEdit`). It is organized **per
language**, so it can grow beyond C/C++ later:

```json
{
  "cpp": { "...": "clangd options" }
}
```

The effective configuration per language is resolved from **four layers,
each overriding the previous one**:

```
1. built-in defaults   every option present, extra features OFF
2. Lua setup           orchlaunch.setup({ language_engine = { cpp = { ... } } })
3. global language_engine.json
4. project .orch/language_engine.json (explicit overrides)
```

So a plugin/user can pre-fill behavior in the Lua setup call, and any project
can override it in JSON. The JSON file is created empty on purpose: only
values you explicitly write count as overrides, so the file never shadows the
setup layer with defaults.

To enable C++ completion ranking, put this in the global language engine
document. Per-project overrides can change any individual option.

```json
{
  "cpp": {
    "completion": {
      "enabled": true,
      "ranking": {
        "project_symbols": 100,
        "local_variables": 90,
        "class_members": 80,
        "standard_library": 50,
        "external_libraries": 30
      },
      "filters": {
        "namespaces": ["std::__detail"],
        "deprecated": false,
        "macros": true
      },
      "auto_include": true
    }
  }
}
```

For adaptive ranking and a responsive C++ menu, add these overrides to the
same document.

```json
{
  "cpp": {
    "completion": {
      "enabled": true,
      "ranking": {
        "mode": "adaptive",
        "adaptive": {
          "context": true,
          "type_matching": true,
          "frequency": true,
          "recency": true,
          "active_target": true
        }
      },
      "menu": {
        "enabled": true,
        "width_percent": 25,
        "max_width_percent": 65,
        "details": true
      }
    }
  }
}
```

All existing category weights are inherited. `static` uses the category
weights alone. Adaptive scoring adds bounded bonuses for matching lexical
types, local scope, member access, already included headers, sources associated
with a CMake target, and accepted completions. History is scoped to the project
and stored beneath `stdpath("state")/orchlaunch/completion/`. Recency decays with
time. Type and target matching depend on available Tree-sitter, CMake File API
and clangd metadata; ambiguous candidates retain their regular ranking.

The popup's minimum width defaults to 25% of the editing window and its maximum
to 65%, allowing long rows to expand. It shows available type, symbol kind,
origin category, namespace and header. Other filetypes retain their existing
Blink layout. Set `menu.enabled` to false to use the original C/C++ layout, or
`details` to false to keep just responsive width. Changes to ranking and menu
settings take effect on the next completion request.

The blink.cmp adapter combines these weights with its existing fuzzy score and
clangd's completion order. Classification uses lexical declarations when a
Tree-sitter parser is installed, LSP kinds, known namespace/header information
and asynchronous workspace symbol lookups. Items with unknown origins receive
a neutral bonus. Namespace and macro filters depend on available metadata.
The clangd header-insertion flag and the Blink acceptance edits respect
`auto_include`; non-include edits are preserved.

The options are **meaningful** — no raw LSP jargon:

```json
{
  "cpp": {
    "sync": true,
    "inactive_regions": true,
    "inlay_hints": true,
    "include_cleaner": "strict",
    "file_status": true,
    "fallback_flags": ["-std=c++26"],
    "args": ["--inactive-regions-precise"]
  }
}
```

- `sync` — auto-(re)sync clangd after a CMake configure/load (default `true`).
- `inactive_regions` — make clangd push `textDocument/inactiveRegions`
  notifications (regions inside inactive preprocessor blocks). Client-side:
  render them yourself, e.g. with a
  `vim.lsp.handlers["textDocument/inactiveRegions"]` extmark hook
  (default `false`).
- `inlay_hints` — clangd inlay hints (deduced types, parameter names):
  `true` enables them; an object tunes them (the raw `InlayHints` config);
  `false` disables (default).
- `include_cleaner` — include-cleaner analysis level: `"suggest"` or
  `"strict"`; an object passes the raw `IncludeCleaner` config (default
  `false` — nothing injected, clangd's built-in default applies).
- `file_status` — `clangdFileStatus` initialization option (file activity
  status notifications; default `false`).
- `fallback_flags` — flags clangd uses for files without a compile command
  (`fallbackFlags`, e.g. `["-std=c++26"]`).

Expert pass-through keys keep the raw LSP structures available:
`capabilities` (raw client capabilities, applied on restart — capabilities are
fixed at `initialize`), `initialize_options` (raw `initializationOptions`),
`settings` (raw clangd config, merged into every `didChangeConfiguration`
payload alongside the compile commands) and `args` (extra clangd command-line
flags, applied on restart). clangd replaces its settings wholesale on
`didChangeConfiguration`, so everything travels in one payload.

The same keys can be passed to
`orchlaunch.setup({ language_engine = { cpp = ... } })`; everything in the
JSON file wins on top of them. Every option defaults to OFF except `sync`
(the core indexer-sync after configure).

### Building and running targets

`:OrchLaunchTargets` (or `t` in the run browser) opens the **CMake Targets**
browser. It shows each target's type and artifact, and provides:

| Key | Action |
| --- | --- |
| `b` | Build this target |
| `r` | Run it (creates its native configuration on demand) |
| `d` | Debug it |
| `e` | Edit/create its native configuration |

The corresponding project-wide commands use the active profile:

- `:OrchLaunchConfigure` — configure only;
- `:OrchLaunchBuild [target]` — build everything or one target;
- `:OrchLaunchRebuild [target]` — clean, then build;
- `:OrchLaunchClean` — run the build tool's `clean`;
- `:OrchLaunchInstall [target]` — configure/build/install;
- `:OrchLaunchTest` — configure, build and run CTest (uses `test_preset` when
  set, otherwise manual test arguments).

CMake output is parsed into the standard quickfix list for every action.

## Run configurations — `run_configurations.json`

One configuration is used for both Run and Debug. There is no separate
`Game Debug` entry.

```json
{
  "configurations": [
    {
      "name": "Game",
      "type": "native",
      "runtime": "executable",
      "target": "game",
      "args": ["-dev", "-console"],
      "console": { "mode": "embedded", "keep_open": true, "clear_on_start": true },
      "before": { "tools": ["build", { "type": "external", "tool": "gen-assets" }] }
    }
  ]
}
```

Supported types: `native`, `remote-debug`, `compound`. For `native`, `runtime`
records the CMake target kind (`executable`, `static`, `shared`, `module`,
`object`, `utility`, ...); only executables have a `target`.

### Before-launch steps

`before` runs in order before the configuration starts. It stops at the first
failing step. Each entry is one of:

| Step | Meaning |
| --- | --- |
| `"build"`, `"install"` | CMake build/install of the whole project |
| `{ "type": "build", "target": "bar" }` | Build one CMake target |
| `{ "type": "external", "tool": "gen" }` | Run a tool from `external_tools.json` |
| `{ "type": "exec", "argv": [...] }` | Run a program directly, no shell |

External tools are run only from run configurations (there is no editor command
for them). A tool can be given per-step values:

```json
"before": { "tools": [
  { "type": "external", "tool": "gen-assets",
    "vars": { "var1": "foo" },
    "args": ["--opt", "${var:var1}", "--dist", "${buildDir}/gen/${target}/"],
    "env":  { "GEN_VERBOSE_LOG": "${workspace}/${target}/logs" } }
] }
```

`args` are appended after the tool's own arguments, `env` overrides the
tool's environment for this call, and `vars` feed `${var:name}`.

#### `exec` steps and `capture`

`exec` runs `argv` as given, without a shell, so `$HOME` stays literal. To use
a shell, say so explicitly with `sh -c`. `capture` stores the step's stdout
(trailing newlines removed) as a variable for later steps:

```json
"before": { "tools": [
  { "type": "exec", "argv": ["uname", "-a"], "capture": "uname" },
  { "type": "exec", "argv": ["sh", "-c", "hostname | tr '[:lower:]' '[:upper:]'"],
    "capture": "host" },
  { "type": "external", "tool": "gen-assets",
    "args": ["--foo", "${var:uname}", "--host", "${var:host}"] }
] }
```

Captured values are read with `${var:name}`. `capture` names must be plain
identifiers. Shell-style `${!command!}` substitution is not supported: a command
must be a visible step.

#### Output: `log`

Process steps (`exec` and `external`) print their output to one output window
per run. `log` sets the policy; it can be set once on the `before` block and
overridden on any single step:

```json
"before": { "log": "showIfError", "tools": [
  { "type": "exec", "argv": ["make", "-j4"] },
  { "type": "exec", "argv": ["date"], "log": "none" },
  { "type": "external", "tool": "gen-assets", "log": { "file": "${tempDir}/orch/gen.log" } }
] }
```

| Policy | On success | On failure |
| --- | --- | --- |
| `showIfError` (default) | quiet; output kept in the window | the window opens with everything the step printed |
| `show` | the window opens | the window opens |
| `none` | nothing | one notification with the last stderr line |
| `{ "file": "..." }` | written to the file | written to the file |

The window is a scratch buffer named `[orchlaunch] before: <name>`, opened in a
bottom split (12 lines, not floating). Every step appends to it, tagged
`[out]` or `[err]` under a `== step ==` header. A file policy writes the same
tagged lines and does not open the window.

#### Macros

Paths, arguments and environment values accept these macros. They are expanded
when the step runs, so the values reflect the active project:

| Macro | Value |
| --- | --- |
| `${workspace}`, `${projectDir}` | project root |
| `${orch}` | the `.orch` directory |
| `${buildDir}`, `${sourceDir}`, `${sourceParentDir}` | CMake build / source / source parent |
| `${buildType}`, `${toolchain}` | active build type and toolchain |
| `${target}`, `${targetName}` | the configuration's CMake target (`targetName` also works for libraries) |
| `${targetPath}`, `${targetDir}` | built artifact and its directory (empty until built) |
| `${projectName}` | basename of the workspace |
| `${userHome}` | home directory |
| `${tempDir}` (alias `${tmp}`) | system temporary directory |
| `${osName}` | operating system name |
| `${env:NAME}` | environment variable `NAME` |
| `${var:name}`, `${var:name?default}` | a value from `vars` or a `capture` |

Unknown macros are left as written, so a typo stays visible.

## External tools — `external_tools.json`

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

## UI

By default OrchLaunch has no windows of its own for configuration: the
`.orch/*.json` files are edited as **plain JSON buffers**, so highlighting,
folding, undo and your other plugins just work. Choices (configurations,
profiles, presets, targets, tools) open in a **keyboard-driven floating list**
(`ui.picker = "visual"`, the default): `j`/`k` move, Enter confirms, `Esc`/`q`
cancels. Use `/` to filter, and Ctrl-d/Ctrl-u to scroll the preview.
With `ui.picker = "select"`, top-level selections can delegate to
`vim.ui.select`. Nested workspace selections and input fields use the shared
OrchLaunch modal UI, with focus restored after selection or cancellation.

### Editing

| Command | What it does |
| --- | --- |
| `:OrchLaunchEdit` | Pick a file (configurations, tools, toolchains, CMake profiles) |
| `:OrchLaunchEdit configs` | Pick an entry or *Open whole file*; opens the file with the cursor on the entry |
| `:OrchLaunchEdit configs My Config` | Jump straight to the entry (the name may contain spaces) |
| `:OrchLaunchEdit tools\|toolchain\|cmake\|breakpoints\|language_engine [entry]` | Same for the other files |
| `:OrchLaunchNew [type]` | Create an entry: `native`, `remote-debug`, `compound`, `external_tool`, `toolchain`, `cmake_profile` |
| `:OrchLaunchRunHere` | Run the configuration under the cursor (in `run_configurations.json`) |

Saving a file reloads the project state and re-validates it. A file you edit by
hand is never overwritten by the plugin.

### Pickers

| Command | Effect of choosing an entry |
| --- | --- |
| `:OrchLaunchSelect[Config\|Debug]` | Run / debug the configuration |
| `:OrchLaunchSelectProfile [configure\|build]` | Make it the active CMake profile |
| `:OrchLaunchSelectPreset [configure\|build]` | Activate the profile that wraps the preset (or tell you to import presets) |
| `:OrchLaunchSelectTool` | Run the external tool |
| `:OrchLaunchToolchains`, `:OrchLaunchExternalTools`, `:OrchLaunchCMake` | Open the file at that entry |

### Diagnostics

Besides the JSON Schema checks done by `jsonls`, OrchLaunch reports what a
schema cannot express, with the exact line: duplicate names (every occurrence),
unknown CMake targets (a hint while no CMake model is loaded), unknown
toolchains / profiles / external tools, compound cycles (with the chain) and
unknown children, `sudo` with a `hidden`/`none` console, empty native
configurations, `remote-debug` without a connection, missing toolchain / tool
fields and syntax errors. Validation runs on write and, debounced, while you
type; it never starts a process.

For native configurations the editor shows, at the end of the line, what the
`target` resolves to (the executable, *target not built yet* or *target not
found*).

### Schemas and jsonls

`schemas/*.schema.json` describe the four files. When `jsonls`
(`vscode-json-language-server`, package `vscode-langservers-extracted`)
attaches to a buffer inside `.orch/`, the schemas are added to its settings
next to the ones you already configured, giving completion, hover text and
structure checks. `:OrchLaunchCheck` reports whether it is installed, running
and has the schemas.

#### Completion in blink.cmp

JSON Schema cannot complete text inside a string, so macros get their own
completion source for [blink.cmp](https://github.com/saghen/blink.cmp). Inside
`.orch/*.json` files, after `${`, it offers:

- the macros in the table above, each with its description;
- `var:` followed by the names declared in `vars` of the same file;
- `env:` followed by the environment variables currently set.

Each kind has its own icon and highlight group, so macros, variables and
environment entries are easy to tell apart. The highlight groups are linked to
standard groups (`Include`, `Identifier`, `Constant`, `Keyword`), so they follow
your colourscheme. They are defined with `default = true`, so a colourscheme
can override them.

Register the source in your blink configuration:

```lua
{
  "saghen/blink.cmp",
  opts = function(_, opts)
    opts.sources = opts.sources or {}
    opts.sources.providers = opts.sources.providers or {}
    opts.sources.providers.orchlaunch = {
      name = "OrchLaunch",
      module = "orchlaunch.completion.blink",
    }
    local default = opts.sources.default or { "lsp", "path", "snippets", "buffer" }
    if not vim.tbl_contains(default, "orchlaunch") then
      table.insert(default, "orchlaunch")
    end
    opts.sources.default = default
    return opts
  end,
}
```

The source is only active inside `.orch/*.json`. The logic is in
`orchlaunch.completion` (pure, testable without blink); the blink adapter is in
`orchlaunch.completion.blink`. Icons use Nerd Font glyphs; if they do not
render, change `KINDS` in `completion.lua`.

### Options

```lua
require("orchlaunch").setup({
  jsonls = true,              -- register the schemas with jsonls
  write_schema_ref = false,   -- add a "$schema" URL (raw GitHub) when writing
  runner = {
    -- CMake configure/build/install/test are long, chatty steps: they run in a
    -- real terminal buffer (pty) so the output is visible and a failure can be
    -- read, not just toasted.
    --   "auto" (default) -> terminal whenever a UI is attached
    --   true             -> always (headless scripts too)
    --   false            -> capture with vim.system instead
    cmake_terminal = "auto",
  },
  ui = {
    backend = "buffer",       -- the only backend (kept for compatibility)
    picker = "visual",        -- "visual" (floating keyboard list) | "select" (vim.ui.select)
    edit = {
      window = "float",       -- "split" | "vsplit" | "float" | "tab"
      fold_others = false,    -- fold the other entries (this window only)
      close_on_write = true,  -- floating editors close after :w
    },
    virtual_text = true,      -- show what a native target resolves to
  },
})
```

`ui.edit_window` and `ui.fold_others` are accepted as aliases.

Floating editors (the default) behave like a form: `:w` saves and closes the
window, `q`/`<Esc>` close it (unsaved changes are protected), and
`close_on_write = false` keeps it open after saving.

The active configuration is remembered per project (outside `.orch`, in
Neovim's state directory) and is what `:OrchLaunchRun` / `:OrchLaunchDebug`
use when no name is given.

## Debugging

Debug sessions run through `nvim-dap`. Two backends are bundled: LLDB
(`lldb-dap`/`lldb-vscode`) and GDB (`gdb --interpreter=dap`). Choose per
configuration with `adapter = "lldb"` or `"gdb"`; `native` configurations launch
and `remote-debug` configurations attach (`connection = "host:port"`, e.g. after
`lldb-server gdbserver :1234 -- ./prog`).

`:OrchLaunchDebugger` delegates to **nvim-dap-view** (or nvim-dap-ui) when it is
installed, which adds watches, REPL/console, exceptions and expandable scopes.
Install one of them for a debugger panel; OrchLaunch does not ship its own.

CMake configure/build/install and external-tool steps run asynchronously, so
Neovim stays responsive; `:OrchLaunchCancel` stops the active step. Their output
is parsed into the standard **quickfix**
list (`OrchLaunch: CMake <step>`), so existing quickfix UIs — trouble.nvim,
snacks.nvim, `:copen` — show compiler diagnostics without OrchLaunch-specific
code. Breakpoints support conditions and log points
and persist per project in `.orch/breakpoints.json`:

- `:OrchLaunchToggleBreakpoint` — toggle at the cursor;
- `:OrchLaunchBreakpoint <expr>` — conditional breakpoint;
- `:OrchLaunchLogBreakpoint <msg>` — log point;
- `:OrchLaunchBreakpoints` / `:OrchLaunchClearBreakpoints` — manage all.

Known limits: attaching to an existing PID may be blocked by
`kernel.yama.ptrace_scope`.

## Commands

| Command | Description |
| --- | --- |
| `:OrchLaunch` | Pick and run a configuration |
| `:OrchLaunchSelect [name]` | Set the active configuration |
| `:OrchLaunchRun [name]` | Run a configuration (active when omitted) |
| `:OrchLaunchDebug [name]` | Debug a configuration (active when omitted) |
| `:OrchLaunchEdit [file [entry]]` | Edit a configuration file as a JSON buffer (see *UI*) |
| `:OrchLaunchNew [type]` | Create a configuration, tool, toolchain or profile |
| `:OrchLaunchRunHere` | Run the configuration under the cursor |
| `:OrchLaunchToolchains` | Manage toolchains |
| `:OrchLaunchExternalTools` | Manage external tools |
| `:OrchLaunchExternalTool <name>` | Run an external tool |
| `:OrchLaunchCMake` | Manage CMake profiles |
| `:OrchLaunchVcpkg` | Open the dependency workspace when `vcpkg = true` |
| `:OrchLaunchCMakeProject` | Set the CMakeLists.txt for a selected profile |
| `:OrchLaunchSettings` | Open global settings |
| `:OrchLaunchProjectSettings` | Edit project overrides |
| `:OrchLaunchPresets` | Edit and run CMake presets |
| `:OrchLaunchImportCMakePresets` | Import CMake presets as disabled profiles |
| `:OrchLaunchLoadCMake` | Configure the project and load its CMake targets |
| `:OrchLaunchOutput` | Toggle the CMake output window |
| `:OrchLaunchRefreshTargets` | Discover targets from an existing build directory (no configure) |
| `:OrchLaunchClangd` | (Re)start clangd with the CMake File API compile commands |
| `:OrchLaunchTargets` | Browse CMake targets |
| `:OrchLaunchConfigure` | Configure with the active CMake profile |
| `:OrchLaunchBuild [target]` | Build the project or a single target |
| `:OrchLaunchRebuild [target]` | Clean and rebuild |
| `:OrchLaunchClean` | Clean build outputs |
| `:OrchLaunchInstall [target]` | Configure, build and install |
| `:OrchLaunchTest` | Build and run the CTest suite |
| `:OrchLaunchCancel` | Cancel the running CMake or external-tool step |
| `:OrchLaunchCreateProject [dir]` | Create a `.orch` project |
| `:OrchLaunchReload` | Reload all `.orch` files |
| `:OrchLaunchDebugger` | Open the debugger UI (nvim-dap-view / nvim-dap-ui) |
| `:OrchLaunchToggleBreakpoint` | Toggle a breakpoint at the cursor |
| `:OrchLaunchBreakpoint <expr>` | Set a conditional breakpoint at the cursor |
| `:OrchLaunchLogBreakpoint <msg>` | Set a log point at the cursor |
| `:OrchLaunchBreakpoints` | Manage breakpoints |
| `:OrchLaunchClearBreakpoints` | Clear all breakpoints |
| `:OrchLaunchCheck` | Check tools and integrations |

Executing Run/Debug supports native configurations, external before-launch
tools, and `build` / `install` before-launch steps, which run CMake configure
then build (then install) before the program starts. A native `target` that is
not a path is resolved to a built executable using the CMake File API artifact
(see *Loading targets*), falling back to a search in the build directory.
Debug sessions go through nvim-dap; see *Debugging* below.

## API

```lua
local orch = require("orchlaunch")

-- Registers commands, watches DirChanged and loads the current project.
orch.setup({ silent = true })
-- Or create it:
orch.create_project("/path/to/project")

local state = require("orchlaunch.state")
local config = require("orchlaunch.config")

state.add_toolchain(config.toolchain({ ... }))
state.add_configuration(config.native({ name = "Game", target = "game" }))
state.add_external_tool(config.external_tool({ name = "gen", program = "gen" }))

state.save()
state.reload()

-- UI / execution entry points.
orch.open()                     -- browser
orch.select("Game")             -- set active
orch.run()                      -- run active
orch.debug("Attach")            -- debug a configuration
```

Runtime data (resolved executables, discovered CMake targets) is kept in a
separate store (`state.runtime`) that is never serialized to disk.


---

# Technical implementation


## Full feature list

The plugin provides a complete CLion-like run/debug configuration system for Neovim:

### Core capabilities
- Project discovery: `.orch/` directory detection from cwd or given root.
- Per-project isolated state (run configs, external tools, toolchains, CMake settings).
- JSON storage via Neovim's built-in `vim.json` (no external parser): deterministic pretty-printing with sorted object keys; empty tables round-trip.
- Runtime data separated from persisted data (`state.runtime`, never serialized; cleared on reload).
- Path resolution: relative paths resolved against `.orch/`, `${workspace}`, `${orch}` expansion via context.
- Tool resolution: finds executables in PATH or from toolchain.
- Environment expansion and merge with inheritance.

### Configuration types
- Native: run a program (path or CMake target), with working directory, args, env, stdin/stdout/stderr, console mode (embedded/external/hidden), and before-launch steps.
- Remote-debug: attach to a remote process via `connection` (host:port) and `symbol` (executable path), adapter (gdb/lldb), and before-launch steps. Attach requests do not use `cwd`, `args` or `env`.
- Compound: run multiple configurations in order.

### Before-launch steps
- Build (CMake build) — runs `cmake --build` with active profile/preset or manual settings.
- Install (CMake install) — runs `cmake --install`.
- External tool — runs a named tool from `external_tools.json`, with per-step args, env and vars.
- Exec — runs `argv` directly (no shell) with optional `capture` and `log`.
- Output policy — `runner/output.lua` decides, `runner/window.lua` shows; one window per run.
- Macros — `config.expand` resolves every macro; `${var:...}` reads step vars and captures.

### Console modes
- embedded: runs in Neovim terminal (termopen)
- external: spawns detached external terminal
- hidden: background process, stdout/stderr captured

### External tools
- Named external tools with program, args, cwd, env, sudo, inherit_env.
- Run only as before-launch steps of a run configuration (no editor command).
- Managed via UI list (New/Edit/Delete) or commands.

### Toolchains
- System/toolchain definitions (type, cmake, c/cxx, debugger, env).
- Referenced by name from CMake profiles and used to populate CMake compiler args when presets don't specify compilers.
- Applied only when preset has no `CMAKE_C_COMPILER`/`CMAKE_CXX_COMPILER`/`toolchainFile`.

### CMake integration
- Multiple CMake profiles (CLion-style) stored in `cmake_settings.json` under `cmake` (`active` + `profiles` array).
- CMake source is resolved from the active profile's `source_dir`, with the existing project setting and workspace root as fallbacks.
- Preset-derived profiles: one per visible configure preset and one per visible build preset (disabled by default), created via explicit import (`:OrchLaunchImportCMakePresets` or `i` in manager). Each profile is named after the preset `displayName` (macros expanded), falling back to `name`; the `configure_preset`/`build_preset` fields keep the real preset names (a build preset profile also stores the resolved `configure_preset`), and a colliding name is disambiguated with `(<kind>)`.
- Active profile determines effective settings; Set Active enables it automatically.
- Presets discovery: reads `CMakePresets.json` and `CMakeUserPresets.json` from CMake project directory, follows `include`, resolves `inherits`, merges dict fields (cacheVars/env), replaces arrays, hides `hidden` presets from UI.
- Configure/build/test via presets or manual: uses `cmake --preset`, `cmake --build --preset`, `ctest --preset` when preset specified; otherwise manual args (-S/-B/-G/-DCMAKE_BUILD_TYPE, definitions).
- Steps run in a **CMake output tool window** (`runner.cmake_terminal`, default `"auto"`) — nvim's answer to CLion's Build pane: one bottom window (12 lines, `winfixheight`) created on the first step and reused by every later one, never stealing the focus, with the view following the output tail while you work elsewhere. The window's `winbar` names the step and its result (`CMake: build — failed (code 1)`) and lists its keys: `q` close (transcript stays in the buffer), `R` rerun the step, `<C-c>` stop it, `o` quickfix, `i` Terminal-mode to answer the program. Each step gets its own terminal buffer (a pty buffer cannot host a second job), so configure/build/install stay scrollable; the last 5 transcripts are kept. `:OrchLaunchOutput` toggles the window. Only parsed diagnostics go to the quickfix list, and a failure notifies one line — `CMake configure failed with code 1: <first CMake Error body> (see the CMake output window (:OrchLaunchOutput) and :copen)` — instead of pasting the transcript into a toast. With `cmake_terminal = false` (or headless, under `"auto"`) the step is captured with `vim.system` and the transcript stays in the quickfix list only.
- Toolchain injection into presets only when preset doesn't define compilers/toolchainFile.
- Macro expansion in preset values: `$env{VAR}`, `$penv{VAR}`, `${sourceDir}`, `${sourceParentDir}`, `${sourceDirName}`, `${fileDir}`, `${presetName}`, `${hostSystemName}`, `${pathListSep}`, `${dollar}`.
- Binary dir resolution: from configure preset `binaryDir` (expanded, relative to source_dir) else manual `build_dir` else `<source>/build`.
- CMake File API target discovery: writes query to `<build>/.cmake/api/v1/query/client-orchlaunch/codemodel-v2` before configure, reads codemodel reply to extract target names/types and artifact paths. Results cached in runtime (`cmake_targets`, `cmake_source_dir`, `cmake_binary_dir`). Cache invalidated on reload, source_dir change, or CMake settings changes.
- Target resolution for native/remote: prefer File API artifact (absolute/relative resolved), fallback to filesystem search in build dir for common names.
- Legacy flat `cmake` object auto-migrated to single profile named `Default`.

### Dependency workspace

The `conan` setup option defaults to `true`, and `vcpkg` defaults to
`false`. Each flag enables its own command and menu entry. The backend
loads when you open its workspace. `:OrchLaunchDependencies` opens Conan
first when both are enabled.

#### Conan 2

- **Recipe** supports both `conanfile.txt` and `conanfile.py`. Existing
  recipes are auto-discovered near the active CMake source directory. When
  both exist in the same directory, the text recipe is the initial default
  for compatibility. Settings → Recipe format selects the file explicitly;
  Manifest path also accepts either filename or its directory. On an empty
  project, Create Conan recipe opens a format picker. Both templates support
  `CMakeDeps` and `CMakeToolchain`.
- **Python editing** uses Python's AST without importing the recipe. A host,
  build or test requirement declared as a literal class attribute or literal
  call in `requirements()` / `build_requirements()` can be staged, updated or
  removed, including conditional branches with an unambiguous source location.
  Literal `default_options` are editable and comments and unrelated methods
  are preserved. Computed or ambiguous declarations can be inspected with
  `g` and opened at their source location; graph-only dependencies have
  read-only declarations. Profile option overrides can configure them.
  The preview displays a source diff. Apply reparsed source with `w`, and
  install with `i`. Switching recipes requires applying or discarding a draft.
- **Catalogue** merges the Conan cache and configured enabled remotes using
  `conan list --format=json`. Select a remote or the local cache in Settings.
  The recipe panel can query metadata and option definitions through Conan
  itself, with boolean toggles and selections for enumerated values.
- **Version changes** distinguish fixed references from Conan version ranges.
  A fixed update stages a new reference in the same user/channel namespace.
  For a range, the workspace queues the package name for Conan's
  `--update=<name>` on the next install. Conan handles range evaluation,
  prereleases, recipe revisions and lockfiles. The workspace skips automatic
  version edits when `conan.lock` exists.
- **Profiles** offers separate host and build choices, resolved settings
  from `conan profile show --format=json`, persistent host settings and
  host/build dependency option overrides (for example `fmt/*:shared=True`).
  Clear an option value to remove its override. These settings are stored in
  `.orch/conan.json` or `.orch-conan.json` for standalone projects and are
  passed to Conan as `-s:h`, `-o:h` and `-o:b`. Both files have JSON Schema
  completion. Settings can add remotes and enable or disable existing remotes.
- **Installation and graph** use `conan install` and `conan graph info` with
  JSON output. Progress and errors stream to the log. The graph displays
  direct edges with expandable transitive nodes. Only a successful project
  install updates the recorded installed state. The cache's recipe list
  represents availability.

#### vcpkg

- **Dependencies** shows the direct manifest entries. **Catalogue** searches
  `vcpkg search --x-json` with a local port fallback. Both views show the
  requested version, the selected install tree's version, and the catalogue
  version. The package panel provides descriptions, licenses and options where
  the registry supplies them.
- **Profiles** selects target and host triplets and an install tree for the
  workspace session. **Settings** displays manifest and registry paths, allows
  editing their JSON in Neovim, chooses the local checkout and stages a change
  to the built-in baseline. A Git checkout can be fast-forwarded from Settings.
- **Changes** stay in memory until you review the diff with `p` and apply it
  with `w`. An external edit to the manifest blocks writing a stale draft.
  Installing with `i` runs `vcpkg install` for the saved manifest and chosen
  triplets. The progress bar and **Activity log** show process output and
  failures. Use `X` to cancel a running process.
- **Versions** use `version>=` for minimum constraints and `overrides` for
  exact pins. Port revisions are stored with their normal vcpkg semantics.
  Automatic updates use a comparable candidate from the built-in history and
  preserve the choice between a minimum and an exact pin. For an overlay or
  custom registry, the workspace offers manual version entry and leaves version
  resolution to vcpkg.
- **Dependency graph** uses `vcpkg depend-info --format=json` for the saved
  manifest in the selected install context. Expand or collapse direct and
  transitive nodes with Enter. The graph refreshes on request.
- **Keys** include `1`–`4` for sections, `Tab` for panels, `/` for live
  search, Space to mark packages, `a`/`d` to stage add/remove, `f` for features,
  `v` for versions, `u`/`U` to update, `r` to reload and `?` for help.

The workspace renderer and state model are backend-independent. The vcpkg
adapter translates package rows, options, graph nodes, edit operations and
process output. [Layout and adapter notes](docs/dependency-workspace.md)

### UI
- Configuration editing is plain JSON buffers (see *UI* at the top): highlight,
  fold, undo and your other plugins just work.
- Pickers use the shared keyboard-driven floating list and preview.
  `ui.picker = "select"` optionally delegates top-level choices to
  `vim.ui.select`; nested workspace dialogs use OrchLaunch surfaces.
- `:OrchLaunchCMakeProject` selects a CMake source for a profile.

### Commands
- `:OrchLaunch` / `:OrchLaunchBrowser` — open browser
- `:OrchLaunchRun [name]` — run configuration
- `:OrchLaunchDebug [name]` — debug configuration
- `:OrchLaunchSelect <name>` — set active
- `:OrchLaunchReload` — reload all .orch files
- `:OrchLaunchCreateProject [dir]` — create .orch project
- `:OrchLaunchToolchains` — manage toolchains
- `:OrchLaunchExternalTools` — manage external tools
- `:OrchLaunchExternalTool <name>` — run external tool
- `:OrchLaunchCMake` — manage CMake profiles
- `:OrchLaunchVcpkg` — open the dependency workspace when vcpkg is enabled
- `:OrchLaunchCMakeProject` — set the CMakeLists.txt for a profile
- `:OrchLaunchImportCMakePresets` — import CMake presets as disabled profiles
- `:OrchLaunchLoadCMake` — configure and load CMake targets
- `:OrchLaunchOutput` — toggle the CMake output window
- `:OrchLaunchClangd` — (re)start clangd with the CMake File API compile commands
- `:OrchLaunchTargets` — browse CMake targets
- `:OrchLaunchConfigure` / `:OrchLaunchBuild [target]` / `:OrchLaunchRebuild [target]` — configure and build
- `:OrchLaunchClean` / `:OrchLaunchInstall [target]` / `:OrchLaunchTest` — clean, install and CTest
- `:OrchLaunchDebugger` — open the debugger UI (dap-view/dap-ui when available)
- `:OrchLaunchToggleBreakpoint` / `:OrchLaunchBreakpoint` / `:OrchLaunchLogBreakpoint` — breakpoints
- `:OrchLaunchBreakpoints` / `:OrchLaunchClearBreakpoints` — manage breakpoints
- `:OrchLaunchLanguageEngine` — edit the clangd (language engine) configuration
- `:OrchLaunchCheck` — check tools and integrations

### API
- `orch.setup(opts)` — load project at root or locate .orch
- `orch.create_project(dir)` — create .orch scaffolding
- `orch.open()` — open browser
- `orch.select(name)` — set active configuration
- `orch.run(name?)` — run configuration (active if omitted)
- `orch.debug(name?)` — debug configuration
- `orch.reload()` — reload project state

### Process execution
- Uses `vim.system` (or termopen for embedded console). Never builds shell strings — program + args passed separately.
- Environment merging: base env + toolchain env + config env + preset env + resolved variables. Inherit_env respected.
- sudo support (external tools/configs where applicable). Paths resolved before execution.
- Console modes: embedded opens terminal buffer named `orchlaunch://run/<name>`, external spawns terminal via `config.terminal_cmd`.
