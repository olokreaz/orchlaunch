local h = require("harness")
h.require_tool("python3")
local manifest = require("orchlaunch.dependencies.conan.manifest")
local root = h.tempdir()
local path = root .. "/conanfile.py"
local source = table.concat({
    "# keep recipe comments and UTF-8: пример",
    "from conan import ConanFile",
    "from conan.tools.cmake import cmake_layout",
    "",
    "class Project(ConanFile):",
    '    """Project description."""',
    "    settings = 'os', 'build_type'",
    "    requires = (",
    "        'fmt/10.2.1', # retain this comment",
    "        'zlib/[>=1 <2]',",
    "    )",
    "    tool_requires = 'ninja/1.12.1'",
    "    default_options = {",
    "        'fmt/*:shared': False, # preserve option comment",
    "        'fmt/*:mode': 'fast',",
    "    }",
    "    def requirements(self):",
    "        if self.settings.os == 'Linux':",
    "            self.requires('openssl/3.2.0', headers=True)",
    "        else:",
    "            self.requires('openssl/3.1.0', headers=False)",
    "        self.requires(self.some_dynamic_reference)",
    "    def build_requirements(self):",
    "        self.test_requires('catch2/3.5.0')",
    "    def layout(self):",
    "        cmake_layout(self)",
    "    def generate(self):",
    "        print('do not touch')",
    "",
}, "\r\n")
h.write(path, source)
local document, err = manifest.open(path)
h.check("Python recipe parses without executing dynamic code", document and not err, err)
h.eq("Python source is preserved byte for byte", manifest.text(document), source)
local refs, opts = manifest.scan(document)
h.eq("all statically declared requires/tool/test references are found", #refs, 6)
h.eq("boolean default_options exposed as Conan value", opts["fmt/*:shared"].value, "False")
h.check("dynamic requires recognized", vim.tbl_contains(document.analysis.dynamic, "requires"))
local function ref(full)
    for _, item in ipairs(manifest.scan(document)) do
        if item.full == full then
            return { reference = item }
        end
    end
end
local function edit(label, change)
    local ok, reason = manifest.edit(document, change)
    h.check(label, ok, reason)
end
edit(
    "version edit retains literal style",
    { kind = "version", row = ref("fmt/10.2.1"), mode = "exact", value = "11.0.2" }
)
h.contains("inline comment and CRLF retained", manifest.text(document), "'fmt/11.0.2', # retain this comment\r\n")
edit("conditional version edit", { kind = "version", row = ref("openssl/3.2.0"), mode = "exact", value = "3.5.0" })
h.contains("conditional traits are preserved", manifest.text(document), "self.requires('openssl/3.5.0', headers=True)")
h.contains(
    "other conditional branch is preserved",
    manifest.text(document),
    "self.requires('openssl/3.1.0', headers=False)"
)
edit("remove conditional literal", { kind = "remove", row = ref("openssl/3.5.0") })
h.contains("empty branch remains valid", manifest.text(document), "if self.settings.os == 'Linux':\r\n            pass")
edit("add host dependency to tuple or existing method", { kind = "add", reference = "boost/1.86.0" })
h.check("new dependency discovered", ref("boost/1.86.0") ~= nil)
edit(
    "add build dependency to scalar attribute",
    { kind = "add", reference = "cmake/3.31.0", section = "tool_requires" }
)
h.contains(
    "scalar converted to tuple without changing old value",
    manifest.text(document),
    "'ninja/1.12.1', \"cmake/3.31.0\""
)
edit("add test dependency to existing method", { kind = "add", reference = "gtest/1.15.0", section = "test_requires" })
h.check("test requirement context is retained", ref("gtest/1.15.0").reference.context == "test")
edit("change typed boolean option", { kind = "option", row = ref("fmt/11.0.2"), name = "shared", value = "True" })
h.contains(
    "typed bool and comment retained",
    manifest.text(document),
    "'fmt/*:shared': True, # preserve option comment"
)
edit("change string option", { kind = "option", row = ref("fmt/11.0.2"), name = "mode", value = "safe" })
h.contains("string option retained quote style", manifest.text(document), "'fmt/*:mode': 'safe'")
edit("insert new default option", { kind = "option", row = ref("fmt/11.0.2"), name = "header_only", value = "True" })
h.contains("new option uses Python boolean", manifest.text(document), '"fmt/*:header_only": True')
edit("remove default option", { kind = "option", row = ref("fmt/11.0.2"), name = "mode" })
h.check("removed option no longer exists", not select(2, manifest.scan(document))["fmt/*:mode"])
edit("remove tuple entry", { kind = "remove", row = ref("zlib/[>=1 <2]") })
h.check("removed declaration no longer present", not ref("zlib/[>=1 <2]"))
h.contains("layout remains untouched", manifest.text(document), "    def layout(self):\r\n        cmake_layout(self)")
h.contains(
    "generate remains untouched",
    manifest.text(document),
    "    def generate(self):\r\n        print('do not touch')"
)
h.eq("draft edits never write source", h.read(path), source)

local empty = assert(manifest.open(root .. "/new.py"))
h.check(
    "creating a Python recipe from a catalogue entry works",
    manifest.edit(empty, { kind = "add", reference = "fmt/11.0.2" })
)
h.contains("new Python recipe has CMake integration", manifest.text(empty), "CMakeToolchain")
local ambiguous = root .. "/ambiguous.py"
h.write(
    ambiguous,
    "from conan import ConanFile\nclass Recipe(ConanFile):\n    def requirements(self):\n        self.requires('fmt/10.2.1')\n        self.requires('fmt/10.2.1')\n"
)
local duplicate = manifest.open(ambiguous)
local dup = manifest.scan(duplicate)[1]
h.eq("ambiguous identical declarations are read-only", dup.editable, false)
h.eq(
    "ambiguous edit rejected",
    manifest.edit(duplicate, { kind = "version", row = { reference = dup }, mode = "exact", value = "11.0.2" }),
    false
)

local inline_path = root .. "/inline.py"
h.write(inline_path, "\239\187\191from conan import ConanFile\nclass Recipe(ConanFile): pass")
local inline = manifest.open(inline_path)
h.check("one-line recipe supports new requirements", manifest.edit(inline, { kind = "add", reference = "fmt/11.0.2" }))
h.check("BOM preserved for inline recipe", manifest.text(inline):sub(1, 3) == "\239\187\191")
h.contains("inline class expanded without losing body", manifest.text(inline), "\n    pass")
local docstring_path = root .. "/docstring.py"
h.write(docstring_path, 'from conan import ConanFile\nclass Recipe(ConanFile): "recipe documentation"\n')
local docstring = manifest.open(docstring_path)
h.check("one-line docstring recipe can be edited", manifest.edit(docstring, { kind = "add", reference = "fmt/11.0.2" }))
h.contains(
    "class docstring remains first statement",
    manifest.text(docstring),
    '\n    "recipe documentation"\n    requires'
)
local inherited_path = root .. "/inherited.py"
h.write(
    inherited_path,
    "from conan import ConanFile\nclass Base(ConanFile):\n    requires = 'fmt/10.2.1'\nclass Derived(Base):\n    pass\n"
)
local inherited = manifest.open(inherited_path)
h.eq("custom inheritance is not mistaken for single concrete recipe", inherited.analysis.editable, false)
h.eq(
    "custom inheritance requires graph or manual editor",
    manifest.edit(inherited, { kind = "add", reference = "fmt/11.0.2" }),
    false
)

vim.cmd.cd(root)
local adapter = require("orchlaunch.dependencies.backends.conan")
local backend, doc = adapter.open()
h.eq("auto discovery accepts Python-only projects", doc.path, path)
local paths = require("orchlaunch.dependencies.conan.paths")
h.eq("directory resolves Python recipe", paths.manifest(root, backend.project), path)
h.eq(
    "path completion includes Python filename",
    backend:settings(doc)[1].path.complete(root .. "/con")[1].word,
    root .. "/conanfile.py"
)
h.write(root .. "/conanfile.txt", "[requires]\nfmt/10.2.1\n")
h.eq("both formats are selectable", #backend:recipe_choices(), 2)
local ok, text_doc = backend:set_manifest("${workspace}/conanfile.txt")
h.check("switch to text format", ok and not text_doc.format)
ok, doc = backend:set_manifest("${workspace}/conanfile.py")
h.check("switch back to Python", ok and doc.format == "python")
local model = require("orchlaunch.dependencies.model").new(backend, doc)
local row
for _, item in ipairs(model:rows()) do
    if item.name == "fmt" then
        row = item
        break
    end
end
h.check(
    "real workspace model stages Python edits",
    model:stage({ { kind = "version", row = row, mode = "exact", value = "11.0.2" } })
)
h.contains("preview shows edited Python literal", backend:preview(model.original, model.draft), "fmt/11.0.2")
h.eq("staging leaves Python file untouched", h.read(path), source)
h.check("apply writes draft atomically", model:apply())
h.contains("saved Python contains update", h.read(path), "fmt/11.0.2")
local saved = h.read(path)
row = nil
for _, item in ipairs(model:rows()) do
    if item.name == "fmt" then
        row = item
        break
    end
end
h.check(
    "another Python edit stages",
    model:stage({ { kind = "version", row = row, mode = "exact", value = "11.1.0" } })
)
h.write(path, saved .. "# external edit\r\n")
h.eq("stale draft cannot overwrite external Python edit", model:apply(), false)
h.contains("external edit preserved", h.read(path), "# external edit")
h.done("Conan Python static recipe editing")
