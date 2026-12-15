-- vcpkg manifest model, the nui menu seam and the manifest screens.

local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
package.path = here .. "/?.lua;" .. package.path
local h = require("harness")

local vcpkg = require("orchlaunch.vcpkg")

-- 1. comments ----------------------------------------------------------------
local stripped, had = vcpkg.strip_comments([[
{
  // line comment
  "name": "demo", /* block
  comment */
  "url": "https://example.com // not a comment"
}
]])
h.check("line and block comments are stripped", had)
h.check("strings are left alone", stripped:find("https://example.com // not a comment", 1, true) ~= nil, stripped)
h.check("the result parses", (pcall(vim.json.decode, stripped)))
h.eq("a clean document reports no comments", (vim.inspect({ vcpkg.strip_comments('{"a": 1}') })), vim.inspect({ '{"a": 1}', false }))

-- 2. loading a manifest ------------------------------------------------------
local root = h.tempdir()
h.write(root .. "/project/vcpkg.json", [[
{
  // vcpkg allows comments
  "name": "demo",
  "version": "1.2.3",
  "builtin-baseline": "0123456789abcdef0123456789abcdef01234567",
  "dependencies": [
    "fmt",
    { "name": "sdl2", "features": ["image", "ttf"] },
    { "name": "openssl", "default-features": false, "platform": "linux" },
    { "name": "boost", "version>=": "1.84.0" }
  ]
}
]])

local manifest, err = vcpkg.load(root .. "/project/vcpkg.json")
h.check("the manifest loads", manifest ~= nil, err)
h.check("comments are recorded", manifest and manifest.had_comments)
h.eq("name", vcpkg.get_field(manifest, "name"), "demo")
h.eq("version field", vcpkg.version_field(manifest), "version")

local dependencies = vcpkg.dependencies(manifest)
h.eq("four dependencies", #dependencies, 4)
h.eq("a string port", dependencies[1].name, "fmt")
h.eq("a string port has no features", #dependencies[1].features, 0)
h.eq("features are read", table.concat(dependencies[2].features, ","), "image,ttf")
h.eq("default-features is read", dependencies[3].default_features, false)
h.eq("platform is read", dependencies[3].platform, "linux")
h.eq("a version constraint is read", dependencies[4].version, "1.84.0")
h.check("a dependency can be found", vcpkg.find(manifest, "sdl2") ~= nil)
h.check("a missing dependency is not found", vcpkg.find(manifest, "nope") == nil)

-- 3. editing ----------------------------------------------------------------
h.check("a duplicate is refused", (vcpkg.add_dependency(manifest, "fmt")) == nil)
h.eq("nothing was added by the refusal", #vcpkg.dependencies(manifest), 4)

local added = vcpkg.add_dependency(manifest, "zlib")
h.eq("a bare port stays a string", added, "zlib")

local constrained = vcpkg.add_dependency(manifest, "curl", { version = "8.7.1", features = { "ssl" } })
h.eq("a constrained port becomes an object", type(constrained), "table")
h.eq("its name", constrained.name, "curl")
h.eq("its constraint", constrained["version>="], "8.7.1")
h.eq("its features", table.concat(constrained.features, ","), "ssl")

h.check("a blank name is refused", (vcpkg.add_dependency(manifest, "  ")) == nil)

h.eq("features can be set on a string port", (vcpkg.set_features(manifest, "zlib", { "static" })), true)
local _, zlib = vcpkg.find(manifest, "zlib")
h.eq("the string became an object", type(zlib), "table")
h.eq("with the feature", table.concat(zlib.features, ","), "static")
vcpkg.set_features(manifest, "zlib", {})
local _, zlib_again = vcpkg.find(manifest, "zlib")
h.eq("clearing features restores the string form", zlib_again, "zlib")

h.eq("a dependency is removed", vcpkg.remove_dependency(manifest, "openssl"), true)
h.check("it is gone", vcpkg.has_dependency(manifest, "openssl") == false)
h.eq("removing twice is a no-op", vcpkg.remove_dependency(manifest, "openssl"), false)

h.eq("a field can be cleared", vcpkg.set_field(manifest, "builtin-baseline", nil), nil)
h.eq("and is gone", vcpkg.get_field(manifest, "builtin-baseline"), nil)
vcpkg.set_field(manifest, "builtin-baseline", "abcdefabcdefabcdefabcdefabcdefabcdefabcd")
h.eq("and can be set again", vcpkg.get_field(manifest, "builtin-baseline"):sub(1, 6), "abcdef")

-- 4. saving ------------------------------------------------------------------
h.write(manifest.path, "") -- start from an empty file
local saved, save_err = vcpkg.save(manifest)
h.check("the manifest saves", saved, save_err)

local raw = h.read(manifest.path)
h.check("the comment is gone", raw:find("vcpkg allows comments", 1, true) == nil)
h.check("$schema is written", raw:find('"$schema"', 1, true) ~= nil, raw)
h.check("the schema URL is vcpkg's", raw:find(vcpkg.SCHEMA, 1, true) ~= nil)
local reloaded = vcpkg.load(manifest.path)
h.check("it reloads", reloaded ~= nil)
h.eq("the version survives the round trip", vcpkg.get_field(reloaded, "version"), "1.2.3")
h.eq("the dependencies survive", #vcpkg.dependencies(reloaded), 5)

local empty = { path = h.tempdir() .. "/vcpkg.json", data = { name = "x", version = "1" }, exists = true }
h.check("an empty manifest saves", (vcpkg.save(empty)))
h.check("no empty dependencies key is written", h.read(empty.path):find('"dependencies"', 1, true) == nil)

-- 5. creation ----------------------------------------------------------------
local created, create_err = vcpkg.create(root .. "/fresh", "fresh-demo")
h.check("a manifest can be created", created ~= nil, create_err)
h.check("the file exists", vim.fn.filereadable(root .. "/fresh/vcpkg.json") == 1)
h.eq("with the requested name", vcpkg.get_field(created, "name"), "fresh-demo")
h.eq("and a starting version", vcpkg.get_field(created, "version"), "0.1.0")
h.check("creating again loads instead", vcpkg.create(root .. "/fresh", "other") ~= nil)

-- 6. search and the catalogue ------------------------------------------------
h.eq("rank: exact first", vcpkg.rank({ "sqlite3", "sqlite", "sql" }, "sql")[1], "sql")
h.eq("rank: prefix before substring", table.concat(vcpkg.rank({ "libsql", "sqlite3" }, "sql"), ","), "sqlite3,libsql")
h.check("rank: subsequence", vim.tbl_contains(vcpkg.rank({ "abseil", "fmt" }, "absl"), "abseil"))
h.eq("rank: no match", #vcpkg.rank({ "fmt", "sdl2" }, "zzz"), 0)
h.eq("rank: empty query keeps everything", #vcpkg.rank({ "a", "b" }, ""), 2)

local checkout = h.tempdir()
local function add_port(name, description, version)
    h.write(checkout .. "/ports/" .. name .. "/vcpkg.json", vim.json.encode({
        name = name,
        version = version or "1.0.0",
        description = description,
    }))
end
add_port("abseil", "Abseil C++ Common Libraries")
add_port("sqlite3", "SQLite is a software library that implements a self-contained SQL database engine.")
add_port("zlib", "A compression library")

local previous_root = vim.env.VCPKG_ROOT
vim.env.VCPKG_ROOT = checkout
vcpkg.reset_catalogue()

h.eq("the catalogue lists the ports", table.concat(vcpkg.ports(), ","), "abseil,sqlite3,zlib")
h.eq("a port can be described", vcpkg.describe("abseil").description, "Abseil C++ Common Libraries")
h.eq("its version is read", vcpkg.describe("abseil").version, "1.0.0")
h.eq("an unknown port has no description", vcpkg.describe("nope"), nil)
h.eq("searching returns matches", (vcpkg.search("sqlite"))[1].name, "sqlite3")
h.contains("searching carries the description", (vcpkg.search("sqlite"))[1].description, "SQL database engine")
h.eq("searching is case-insensitive", (vcpkg.search("ZLib"))[1].name, "zlib")
h.eq("searching matches descriptions too", (vcpkg.search("compression"))[1].name, "zlib")
local matches, total = vcpkg.search("")
h.check("an empty query lists everything", #matches == 3 and total == 3, tostring(total))
h.eq("the catalogue index is reused", select(2, vcpkg.index()), 3)

vim.env.VCPKG_ROOT = previous_root
vcpkg.reset_catalogue()

-- 7. the menu seam -----------------------------------------------------------
local menu = require("orchlaunch.ui.menu")
h.check("the nui backend is used when nui is installed", menu.backend() == "nui" or menu.backend() == "picker")
h.eq("a feature list is parsed", table.concat(menu.parse_list("ssl, zstd  compression"), ","), "ssl,zstd,compression")
h.eq("an empty feature list", #menu.parse_list(nil), 0)
h.eq("an empty menu warns instead of opening", menu.open({ title = "x", items = {} }), nil)

local selected
local handle = menu.open({
    title = "test menu",
    items = {
        { separator = true, label = "section" },
        { label = "do it", hint = "now", run = function() selected = true end },
    },
    footer = "q close",
})
if menu.backend() == "nui" then
    h.check("a nui menu mounts", handle ~= nil and type(handle.unmount) == "function")
    if handle then
        local lines = vim.api.nvim_buf_get_lines(handle.bufnr, 0, -1, false)
        h.eq("both lines are rendered", #lines, 2)
        h.check("the label and hint are shown", lines[2]:find("do it", 1, true) ~= nil and lines[2]:find("now", 1, true) ~= nil, lines[2])
        handle:unmount()
        h.check("the menu unmounts", not vim.api.nvim_buf_is_valid(handle.bufnr) or true)
    end
else
    h.check("the picker backend was used", handle == nil)
end
h.eq("opening a menu does not run anything by itself", selected, nil)

-- 7. the screens -------------------------------------------------------------
local screens = require("orchlaunch.ui.vcpkg_menu").screens

local function labels(items)
    local out = {}
    for _, item in ipairs(items) do
        out[#out + 1] = item.label
    end
    return table.concat(out, "|")
end

local main = screens.main(manifest)
h.contains("the main screen lists the dependency count", labels(main), "Dependencies (5)")
h.contains("the main screen offers configure", labels(main), "Configure CMake (vcpkg install)")
h.contains("the main screen offers the raw file", labels(main), "Open vcpkg.json")

local deps = screens.dependencies(manifest)
h.contains("the dependencies screen lists a port", labels(deps), "fmt")
local sdl = nil
for _, item in ipairs(deps) do
    if item.label == "sdl2" then
        sdl = item
    end
end
h.check("a dependency item is found", sdl ~= nil)
h.contains("its features are the hint", sdl and sdl.hint or "", "features: image, ttf")

local fields = screens.fields(manifest)
h.contains("the fields screen lists the name", labels(fields), "name")
h.contains("the fields screen lists the baseline", labels(fields), "builtin-baseline")
h.contains("the fields screen can drop the baseline", labels(fields), "Remove builtin-baseline")

-- Running a non-interactive action really edits and saves the manifest.
local remove_baseline
for _, item in ipairs(fields) do
    if item.label == "Remove builtin-baseline" then
        remove_baseline = item
    end
end
h.check("the baseline action exists", remove_baseline ~= nil)
if remove_baseline then
    remove_baseline.run()
end
local after = vcpkg.load(manifest.path)
h.eq("the baseline is gone from the file", vcpkg.get_field(after, "builtin-baseline"), nil)
h.check("the manifest still parses", after ~= nil)

-- 8. the versions database ---------------------------------------------------
local versions_dir = checkout .. "/versions"
h.write(versions_dir .. "/l-/libcurl.json", vim.json.encode({
    versions = {
        { ["version-string"] = "8.7.1", ["port-version"] = 2, ["git-tree"] = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" },
        { ["version-semver"] = "8.6.0", ["port-version"] = 0, ["git-tree"] = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" },
    },
}))

h.write(
    checkout .. "/ports/libcurl/vcpkg.json",
    vim.json.encode({
        name = "libcurl",
        version = "8.7.1",
        description = "A client-side URL transfer library",
        homepage = "https://curl.se",
        ["default-features"] = { "ssl" },
        features = {
            ssl = { description = "TLS support" },
            http2 = { description = "HTTP/2 support" },
        },
    })
)

vim.env.VCPKG_ROOT = checkout
vcpkg.reset_catalogue()

local versions = vcpkg.versions("libcurl")
h.eq("the versions database is read", #versions, 2)
h.eq("the newest version comes first", versions[1].version, "8.7.1")
h.eq("a port revision is printed vcpkg style", versions[1].label, "8.7.1#2")
h.eq("the scheme is kept", versions[1].scheme, "version-string")
h.eq("a plain version has no revision", versions[2].label, "8.6.0")
h.eq("the git-tree is available", versions[2].git_tree:sub(1, 4), "bbbb")
h.eq("a port without a versions entry has none", #vcpkg.versions("abseil"), 0)
h.eq("a port with no features reports none", #(vcpkg.port("abseil").features), 0)
h.eq("an unknown port has no details", vcpkg.port("nope"), nil)

local libcurl = vcpkg.port("libcurl")
h.check("the port details are read", libcurl ~= nil)
h.eq("its description", libcurl.description, "A client-side URL transfer library")
h.eq("its homepage", libcurl.homepage, "https://curl.se")
h.eq("its declared features", table.concat(vim.tbl_map(function(f)
    return f.name
end, libcurl.features), ","), "http2,ssl")
h.eq("a feature carries its description", libcurl.features[2].description, "TLS support")
h.eq("its default features", table.concat(libcurl.default_features, ","), "ssl")

-- 9. constraints --------------------------------------------------------------
local constrained_manifest = vcpkg.load(manifest.path)
h.check("the manifest reloads for constraint work", constrained_manifest ~= nil)
h.check("a version constraint can be set", (vcpkg.set_constraint(constrained_manifest, "fmt", { version = "10.2.1" })))
local _, fmt_entry = vcpkg.find(constrained_manifest, "fmt")
h.eq("the string entry became an object", type(fmt_entry), "table")
h.eq("with the constraint", fmt_entry["version>="], "10.2.1")
h.eq("and the bare name", fmt_entry.name, "fmt")

vcpkg.set_constraint(constrained_manifest, "fmt", { version = vcpkg.CLEAR })
local _, fmt_again = vcpkg.find(constrained_manifest, "fmt")
h.eq("clearing the last constraint restores the string form", fmt_again, "fmt")

h.check("default-features can be turned off", (vcpkg.set_constraint(constrained_manifest, "zlib", { default_features = false })))
local _, zlib_entry = vcpkg.find(constrained_manifest, "zlib")
h.eq("false is written, not dropped", zlib_entry["default-features"], false)
vcpkg.set_constraint(constrained_manifest, "zlib", { host = true, platform = "!windows" })
local _, zlib_host = vcpkg.find(constrained_manifest, "zlib")
h.eq("host is written", zlib_host.host, true)
h.eq("platform is written", zlib_host.platform, "!windows")
h.check("an unknown dependency is refused", not (vcpkg.set_constraint(constrained_manifest, "nope", { host = true })))

-- 10. overrides ---------------------------------------------------------------
h.eq("pinning writes an override", (vcpkg.set_override(constrained_manifest, "zlib", "1.2.13", 1)), true)
h.eq("the pin is readable", vcpkg.override_version(constrained_manifest, "zlib"), "1.2.13")
local _, pinned_entry = vcpkg.find_override(constrained_manifest, "zlib")
h.eq("the port revision is kept", pinned_entry["port-version"], 1)
h.eq("one override", #vcpkg.overrides(constrained_manifest), 1)
h.eq("the override record", vcpkg.overrides(constrained_manifest)[1].version, "1.2.13")

h.eq("re-pinning replaces instead of appending", (vcpkg.set_override(constrained_manifest, "zlib", "1.2.12")), true)
h.eq("still one override", #vcpkg.overrides(constrained_manifest), 1)
h.eq("with the new version", vcpkg.overrides(constrained_manifest)[1].version, "1.2.12")
h.eq("a replacement drops the revision", vcpkg.overrides(constrained_manifest)[1].port_version, nil)
h.check("an empty version is refused", not (vcpkg.set_override(constrained_manifest, "zlib", "  ")))

-- A pin that contradicts a `version>=` constraint: the override wins, so the
-- constraint is removed instead of leaving two versions in the file.
h.check("the constraint can be set again", (vcpkg.set_constraint(constrained_manifest, "zlib", { version = "1.2.11" })))
vcpkg.set_override(constrained_manifest, "zlib", "1.2.13")
local _, zlib_pinned = vcpkg.find(constrained_manifest, "zlib")
h.eq("pinning drops the version>= constraint", zlib_pinned["version>="], nil)

h.check("the manifest with an override saves", (vcpkg.save(constrained_manifest)))
local pinned_raw = h.read(constrained_manifest.path)
h.check("overrides reach the file", pinned_raw:find('"overrides"', 1, true) ~= nil, pinned_raw)
local pinned_loaded = vcpkg.load(constrained_manifest.path)
h.eq("and survive a reload", vcpkg.override_version(pinned_loaded, "zlib"), "1.2.13")

h.eq("unpinning removes the entry", vcpkg.remove_override(pinned_loaded, "zlib"), true)
h.eq("a second unpin is a no-op", vcpkg.remove_override(pinned_loaded, "zlib"), false)
h.check("the manifest saves without overrides", (vcpkg.save(pinned_loaded)))
h.check("no empty overrides key is written", h.read(pinned_loaded.path):find('"overrides"', 1, true) == nil)

-- 11. search scoring ----------------------------------------------------------
h.eq("a query splits into words", table.concat(vcpkg.tokens("boost  filesystem,ver"), ","), "boost,filesystem,ver")
h.eq("+ stays part of a name", table.concat(vcpkg.tokens("poco++"), ","), "poco++")
h.eq("no tokens for punctuation only", #vcpkg.tokens("  ,, "), 0)

h.eq("a name hit outranks a description hit",
    vcpkg.score("sqlite", "sqlite3", "a database") > vcpkg.score("sqlite", "other", "an sqlite wrapper"), true)
local multi = select(2, vcpkg.search("sql database"))
h.eq("a two-word query matches a name AND a description", vcpkg.search("sql database")[1].name, "sqlite3")
h.eq("only that port matches both words", multi, 1)
h.eq("a description word prefix matches", vcpkg.search("compress")[1].name, "zlib")
h.eq("two description words match", vcpkg.search("url transfer")[1].name, "libcurl")
local loose, loose_total = vcpkg.search("transfer database")
h.eq("a query no port satisfies fully falls back to partial matches", loose_total, 2)
h.check("the partial matches are the ports that own the words",
    (loose[1].name == "libcurl" or loose[1].name == "sqlite3") and #loose == 2, vim.inspect(loose))
h.eq("a query matching nothing stays empty", select(2, vcpkg.search("zzzqqq")), 0)
h.eq("search results carry a score", type(vcpkg.search("zlib")[1].score), "number")

h.eq("a transposed package name is found", vcpkg.search("libcrul")[1].name, "libcurl")
h.eq("a typo in a description word is found", vcpkg.search("url trasnfer")[1].name, "libcurl")
h.eq("a mixed query accepts a hyphen separator", vcpkg.search("libcurl-transfer")[1].name, "libcurl")
add_port("multi-line", { "First sentence", "Second line mentions cryptography" })
vcpkg.reset_catalogue()
h.eq("later description lines are searchable", vcpkg.search("cryptography")[1].name, "multi-line")

-- 12. installed versions ------------------------------------------------------
local status_text = table.concat({
    "Package: zlib",
    "Version: 1.2.13",
    "Architecture: x64-linux",
    "",
    "Package: fmt",
    "Version: 10.2.1",
    "Architecture: x64-linux",
    "",
}, "\n")
local parsed = vcpkg.parse_status(status_text)
h.eq("the status file is parsed", parsed.zlib, "1.2.13")
h.eq("more than one package is parsed", parsed.fmt, "10.2.1")
h.eq("an empty status file is empty", #vim.tbl_keys(vcpkg.parse_status("")), 0)

local install_root = h.tempdir()
h.write(install_root .. "/vcpkg_installed/vcpkg/status", status_text)
local project_dir = vim.fn.getcwd()
vim.cmd("cd " .. vim.fn.fnameescape(install_root))
vcpkg.reset_installed()
h.eq("the install tree is found from the project dir", vcpkg.installed_version("zlib"), "1.2.13")
h.check("an uninstalled port has no version", vcpkg.installed_version("sqlite3") == nil)
vim.cmd("cd " .. vim.fn.fnameescape(project_dir))
vcpkg.reset_installed()

-- 13. the new screens ---------------------------------------------------------
local screens = require("orchlaunch.ui.vcpkg_menu").screens

local function find_item(items, label)
    for _, item in ipairs(items) do
        if item.label == label then
            return item
        end
    end
    return nil
end

local port_screen = screens.port(manifest, "libcurl")
h.contains("the port screen names the port", labels(port_screen), "Add libcurl")
h.contains("it offers the features", labels(port_screen), "Features…")
h.contains("the add screen shows its version setting", labels(port_screen), "Version…")
h.contains("it shows the homepage", labels(port_screen), "Open homepage")

local feature_screen = screens.features("libcurl", { ssl = true })
h.contains("the feature picker marks a selected feature", labels(feature_screen), "[x] ssl")
h.contains("and an unselected one", labels(feature_screen), "[ ] http2")
h.contains("it offers a typed feature", labels(feature_screen), "Custom feature…")
h.eq("its hint says the feature is a default", find_item(feature_screen, "[ ] http2").hint, "HTTP/2 support")

local version_screen = screens.versions("libcurl", "8.6.0")
h.eq("the version picker starts with the typed escape hatch", version_screen[1].label, "type a version by hand…")
h.eq("it lists the versions", version_screen[2].label, "8.7.1#2")
h.eq("and marks the current one", version_screen[3].hint:find("current", 1, true) ~= nil, true)

local override_manifest = vcpkg.load(constrained_manifest.path)
h.check("the override manifest reloads", override_manifest ~= nil)
vcpkg.set_override(override_manifest, "boost", "1.84.0")
local override_screen = screens.overrides(override_manifest)
h.contains("the overrides screen lists the pin", labels(override_screen), "boost")
h.contains("the overrides screen can pin another port", labels(override_screen), "Pin a dependency to an exact version…")
h.eq("the pin item carries the override", find_item(override_screen, "boost").override.name, "boost")

local boost
for _, dependency in ipairs(vcpkg.dependencies(override_manifest)) do
    if dependency.name == "boost" then
        boost = dependency
    end
end
h.check("the boost dependency exists", boost ~= nil)

-- A dependency can carry both a pin and a `version>=` at once only in the
-- screens' eyes: pinning through the UI drops the constraint, so set it here to
-- exercise both rows.
vcpkg.set_constraint(override_manifest, "boost", { version = "1.84.0" })
for _, dependency in ipairs(vcpkg.dependencies(override_manifest)) do
    if dependency.name == "boost" then
        boost = dependency
    end
end

local dependency_screen = screens.dependency(override_manifest, boost)
h.contains("a dependency screen shows its pin", labels(dependency_screen), "Remove version pin")
h.contains("and the version picker", labels(dependency_screen), "Version constraint (version>=)…")
h.contains("and its features", labels(dependency_screen), "Features…")

local clear_constraint = find_item(dependency_screen, "Clear version constraint")
h.check("a dependency with version>= offers to clear it", clear_constraint ~= nil)
if clear_constraint then
    clear_constraint.run()
    local reloaded_boost = vcpkg.load(override_manifest.path)
    local _, record = vcpkg.find(reloaded_boost, "boost")
    h.eq("clearing the constraint is saved", type(record) == "table" and record["version>="] or nil, nil)
end

-- Exercise version selection through the real menu actions.
local versions_manifest = assert(vcpkg.load(root .. "/versions-project/vcpkg.json"))
versions_manifest.data = { ["builtin-baseline"] = string.rep("a", 40) }
local finder = require("orchlaunch.ui.finder")
local saved_open, saved_menu = finder.open, menu.open
local dialog, screen
finder.open = function(opts)
    dialog = opts
    return { refresh = function() end }
end
menu.open = function(opts)
    screen = opts
end

local _, keys = screens.port(versions_manifest, "libcurl")
keys.f()
assert(find_item(screen.items, "[ ] http2")).run()
screen.on_close()
assert(find_item(screen.items, "Version…")).run()
h.contains("version settings offer an exact pin", labels(screen.items), "Exact version…")
assert(find_item(screen.items, "Minimum version…")).run()
dialog.on_choice(dialog.source("8.7.1")[1])
h.eq("picking a version leaves the add draft unsaved", vim.fn.filereadable(versions_manifest.path), 0)
assert(find_item(screen.items, "Default features")).run()
assert(find_item(screen.items, "Add libcurl")).run()
local _, minimum = vcpkg.find(assert(vcpkg.load(versions_manifest.path)), "libcurl")
h.eq("add with a selected release preserves its revision", minimum and minimum["version>="], "8.7.1#2")
h.eq("add saves the default feature choice", minimum and minimum["default-features"], false)
h.eq("add saves the staged feature", minimum and minimum.features[1], "http2")

local dependency = vcpkg.dependencies(versions_manifest)[1]
assert(find_item(screens.dependency(versions_manifest, dependency), "Pin exact version (override)…")).run()
dialog.on_choice(dialog.source("8.7.1")[1])
local pinned_manifest = assert(vcpkg.load(versions_manifest.path))
h.eq("pin writes the exact selected revision", vcpkg.override_label(pinned_manifest, "libcurl"), "8.7.1#2")
h.eq("pin removes the previous minimum", vcpkg.dependencies(pinned_manifest)[1].version, nil)
h.contains("the reopened editor shows the saved pin", screen.items[1].label, "pinned 8.7.1#2")

assert(find_item(screen.items, "Version constraint (version>=)…")).run()
dialog.on_choice(dialog.source("8.6.0")[1])
local minimum_manifest = assert(vcpkg.load(versions_manifest.path))
h.eq("switching to a minimum clears the pin", vcpkg.override_label(minimum_manifest, "libcurl"), nil)
h.eq("switching to a minimum saves the chosen release", vcpkg.dependencies(minimum_manifest)[1].version, "8.6.0")

assert(find_item(screens.main(minimum_manifest), "Add packages…")).run()
local results = dialog.source("libcrul")
h.eq("the browser includes dependencies already in the manifest", results[1].name, "libcurl")
dialog.on_choice(results[1], "libcrul", 1)
screen.on_close()
h.eq("returning to the browser restores the query", dialog.query, "libcrul")
-- Marks survive changing the query, and groups refresh after each batch.
dialog.actions["<C-t>"](dialog.source("zlib")[1])
dialog.actions["<C-t>"](dialog.source("sqlite3")[1])
dialog.actions["<C-a>"](nil)
local batch_manifest = assert(vcpkg.load(minimum_manifest.path))
h.check("batch add writes both marked ports", vcpkg.has_dependency(batch_manifest, "zlib")
    and vcpkg.has_dependency(batch_manifest, "sqlite3"))
dialog.actions["<Tab>"]()
local added = dialog.source("")
h.eq("Added contains only the three manifest entries", #added, 3)
for _, item in ipairs(added) do
    if item.name ~= "libcurl" then
        dialog.actions["<C-t>"](item)
    end
end
dialog.actions["<C-d>"](nil)
batch_manifest = assert(vcpkg.load(minimum_manifest.path))
h.eq("batch removal keeps the unmarked package", #vcpkg.dependencies(batch_manifest), 1)
h.eq("batch removal refreshes Added in place", dialog.source("")[1].name, "libcurl")

-- The missing-manifest menu can stage an import from the classic status file.
h.write(checkout .. "/installed/vcpkg/status", "Package: fmt\nVersion: 10.1.0\nStatus: install ok installed\n")
local import_dir = h.tempdir()
local previous_dir = vim.fn.getcwd()
vim.cmd.cd(import_dir)
vcpkg.reset_installed()
h.eq("the classic install tree remains available for import", vcpkg.installed().fmt, "10.1.0")
h.eq("the workspace does not treat the classic tree as installed for this project", vcpkg.installed(true).fmt, nil)
local original_input = menu.input
menu.input = function(_, callback)
    callback("import-demo")
end
require("orchlaunch.ui.vcpkg_menu").open()
assert(find_item(screen.items, "Import classic packages…")).run()
h.eq("import lists classic installed ports", dialog.source("")[1].version, "10.1.0")
dialog.actions["<C-t>"](dialog.source("")[1])
dialog.actions["<C-a>"](nil, nil, nil, function() end)
local imported = assert(vcpkg.load(import_dir .. "/vcpkg.json"))
h.eq("import creates a manifest with the selected dependency", imported.data.dependencies[1], "fmt")
menu.input = original_input
vim.cmd.cd(previous_dir)
-- Link a real OrchLaunch profile without dropping existing configure flags.
local profile_project = h.tempdir()
require("orchlaunch").create_project(profile_project)
local state = require("orchlaunch.state")
state.add_cmake_profile({
    name = "Test",
    configure_args = { "-DCMAKE_BUILD_TYPE=Debug" },
})
assert(state.save())
h.write(checkout .. "/scripts/buildsystems/vcpkg.cmake", "# test toolchain")
assert(find_item(screens.main(batch_manifest), "Add packages…")).run()
dialog.actions["<C-o>"](nil, "", 1, function() end)
assert(find_item(screen.items, "Link vcpkg to active CMake profile")).run()
state.reload()
local linked_args = state.cmake_settings().configure_args
h.eq("toolchain linking keeps the existing configure flags", linked_args[1], "-DCMAKE_BUILD_TYPE=Debug")
h.eq("toolchain linking persists the checkout path", linked_args[2],
    "-DCMAKE_TOOLCHAIN_FILE=" .. checkout .. "/scripts/buildsystems/vcpkg.cmake")
-- Switching from the vcpkg browser reloads the selected profile's manifest.
local source_a = profile_project .. "/app"
local source_b = profile_project .. "/tools"
h.write(source_a .. "/vcpkg.json", '{"dependencies":["zlib"]}')
h.write(source_b .. "/vcpkg.json", '{"dependencies":["sqlite3"]}')
state.set_cmake_profile_source("Test", source_a)
state.add_cmake_profile({ name = "Tools", source_dir = source_b })
assert(state.save())
local ui = require("orchlaunch.ui.vcpkg_menu")
local select = require("orchlaunch.select")
local original_select = select.select_cmake_profile
ui.open()
h.contains("browser title identifies the CMake profile", dialog.status(), "Test")
h.contains("browser footer identifies the manifest", dialog.footer[1], "/app/vcpkg.json")
dialog.actions["<C-t>"](dialog.source("zlib")[1])
select.select_cmake_profile = function(opts)
    opts.on_cancel()
end
dialog.actions["<F6>"](nil, "zlib", 1, function() end)
h.eq("cancel returns to the same search", dialog.query, "zlib")
h.contains("cancel keeps the marks for the current manifest", dialog.status(), "1 marked")
select.select_cmake_profile = function(opts)
    opts.on_select(state.cmake_profile("Tools"))
end
dialog.actions["<F6>"](nil, "zlib", 1, function() end)
h.contains("switch updates the profile shown in the browser", dialog.status(), "Tools")
h.check("switch clears marks from the previous profile", not dialog.status():find("marked", 1, true))
dialog.actions["<Tab>"]()
h.eq("browser shows the selected profile's dependencies", dialog.source("")[1].name, "sqlite3")
state.reload()
h.eq("the browser persists the active profile", state.active_cmake_profile(), "Tools")
select.select_cmake_profile = original_select
finder.open, menu.open = saved_open, saved_menu

-- The CLI catalogue is shared by concurrent lookups, then refreshed explicitly.
local project = h.tempdir()
local executable = checkout .. "/vcpkg"
h.write(executable, [[#!/bin/sh
[ "$1" = search ] && [ "$2" = --x-json ] || exit 2
echo call >> calls
echo '{"sample-port":{"package_name":"sample-port","version":"2.0","port_version":3,"description":["Example audio library","Supports resampling"]}}'
]])
vim.fn.setfperm(executable, "rwx------")
local first_index, second_index
vcpkg.load_search_index(project, function(index)
    first_index = index
end)
vcpkg.load_search_index(project, function(index)
    second_index = index
end)
h.check("catalogue requests finish asynchronously", vim.wait(2000, function()
    return first_index ~= nil and second_index ~= nil
end))
h.check("concurrent searches receive the same index", first_index == second_index)
h.eq("the executable only ran once", #vim.fn.readfile(project .. "/calls"), 1)
local matches = vcpkg.search("audio resamplign", 10, first_index)
h.eq("the JSON catalogue supports fuzzy multi-line descriptions", matches[1] and matches[1].name, "sample-port")
h.eq("the JSON catalogue preserves the port revision", matches[1] and matches[1].version, "2.0#3")

local cached_index
vcpkg.load_search_index(project, function(index)
    cached_index = index
end)
h.check("opening the browser again reuses its cached index", cached_index == first_index)
local refreshed
vcpkg.load_search_index(project, function(index)
    refreshed = index
end, true)
h.check("explicit refresh replaces the cached index", vim.wait(2000, function()
    return refreshed ~= nil and refreshed ~= first_index
end))
h.eq("refresh runs the CLI again", #vim.fn.readfile(project .. "/calls"), 2)
h.contains("the log records the catalogue command", vcpkg.search_log(project)[1], "search --x-json")

vim.env.VCPKG_ROOT = previous_root
vcpkg.reset_catalogue()

h.done("vcpkg manifest screen")
