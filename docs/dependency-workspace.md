# Dependency workspace · layout sketch

The shared [UI workspace and surface API](ui-workspace.md) owns the floating
windows, rendering primitives, focus guard and child dialogs.

The workspace uses the editor area, leaving room for Neovim's command line.
This sketch uses ASCII names for the icons shown in the live interface.

```text
 DEPENDENCIES                                     vcpkg  /  x64-linux
 apps/service/vcpkg.json                               2 pending changes
----------------------------------------------------------------------------
 NAVIGATION       | PROJECT DEPENDENCIES          | curl
                  | / Search name or description | A library for transferring
 > Dependencies  |                               | data with URLs.
   Catalogue     | PACKAGE      INSTALLED LATEST |
   Profiles      | > curl       8.19.0    8.23.0  | VERSION
   Settings      |   fmt        12.2.1    12.2.1  | Requested   >= 8.23.0
                  |   sqlite3    --        3.53.0  | Installed   8.19.0
                  |                               | Latest      8.23.0
                  |                               | License     curl
                  |                               |
                  |                               | FEATURES
                  |                               | [x] Default features
                  |                               | [x] brotli
                  |                               | [ ] http2
                  |                               |
                  |                               | DEPENDENCY TREE
                  |                               | - curl
                  |                               |   + openssl
                  |                               |   + zlib
----------------------------------------------------------------------------
 READY  |  Review 2 changes [p]     Apply manifest [w]     Install [i]
 Tab focus  / search  Enter details  a add  d remove  v version  u update
```

The left rail and the details panel use different surfaces. The selected
navigation entry and the focused panel heading carry an accent; the selected
package has a full-row highlight. Versions and states have separate columns
where space allows. The details reserve space for descriptions and expose
feature toggles, version choices and expandable dependency nodes.

At narrow widths the rail becomes a navigation strip. The list and the details
stack vertically. On short terminals, they share the body and `Tab` brings
the focused panel into view.

```text
 DEPENDENCIES                         vcpkg / x64-linux
 [Dependencies]  Catalogue  Profiles  Settings
--------------------------------------------------------
 PROJECT DEPENDENCIES        / search
 > curl                      installed 8.19.0
   fmt                       installed 12.2.1
--------------------------------------------------------
 CURL                            8.23.0 available
 Features [x] brotli [ ] http2
 Dependency tree > openssl
--------------------------------------------------------
 READY · 1 pending     p review  w apply  i install
 Tab focus  / search  Enter details  ? keys
```

The review screen displays the staged manifest diff. Applying writes the
manifest. Installing runs the package manager and streams output to the log
panel, which also shows failures. Nothing is installed by selecting a row.
Profiles and Settings cover package-manager choices only. Commands, fields
and controls come from backend capabilities.

## Adapter contract

The workspace owns navigation, focus, live search input and presentation.
The session model owns the original manifest snapshot, draft, change queue,
selected section, progress and log. It applies the adapter's edits to a copy
before swapping the draft into view. The vcpkg adapter owns JSON mutations,
triplets, registry discovery, version comparison and CLI integration.

An adapter supplies a document with a path and editable data, searchable
package rows, details with declarative feature and version controls, profile
and settings controls, a manifest diff and apply operation. The row carries
an identity, installed and catalogue versions, a requested constraint and an
optional upgrade operation. Graph nodes use IDs and child IDs. Process
callbacks report output, progress and completion. A missing executable or
version capability removes its corresponding action. The Conan adapter uses the same contract for profiles, remotes, scoped
options and native version ranges. Its line-oriented manifest editor is
independent of the vcpkg JSON editor.

### Conan paths

Open **Settings** (`4`) and select **Manifest path** or **Output folder**.
Open the field's action with Enter. The path editor previews the resolved path
and completes variables and filesystem paths with Tab. Empty fields restore
automatic manifest selection or the default output folder.

- `${workspace}` and `${orch}` refer to the OrchLaunch project and its configuration directory.
- `${cmakeroot}` and `${sourceDir}` point to the active CMake source directory.
- `${buildDir}` points to the active CMake build directory.
- `${conanfiledir}` points to the selected manifest's directory and is available for the output folder.
  For example, `${conanfiledir}/build/thirdparty` and `{conanfiledir}/build/thirdparty` are equivalent.

Relative manifest paths start at the project root. Relative output folders
start at the manifest directory. The expressions are saved in
`.orch/conan.json` or in `.orch-conan.json` for standalone projects, so a
checkout can move while preserving the relationship between its directories.

## Neovim captures

- [Dependencies and the package panel at 142 columns](screenshots/dependencies.png)
- [Staged update and manifest diff at 142 columns](screenshots/dependency-changes.png)
- [Catalogue search with stacked panels at 78 columns](screenshots/dependency-catalogue-narrow.png)

These images render the ANSI output captured from a Neovim session in tmux.
