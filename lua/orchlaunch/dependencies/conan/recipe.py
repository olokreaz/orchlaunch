"""Static source-range editor for Conan Python recipes. Never imports the recipe."""
import ast
import io
import json
import math
import re
import sys
import tokenize

SECTIONS = {"requires": "host", "tool_requires": "build", "test_requires": "test"}
METHODS = {"requires": "requirements", "tool_requires": "build_requirements",
           "test_requires": "build_requirements"}


def literal(node):
    return node.value if isinstance(node, ast.Constant) and isinstance(node.value, str) else None


class Recipe:
    def __init__(self, source):
        self.bom = source.startswith("\ufeff")
        self.source = source[1:] if self.bom else source
        self.raw = self.source.encode("utf-8")
        self.lines = self.raw.splitlines(keepends=True)
        self.starts = [0]
        for line in self.lines:
            self.starts.append(self.starts[-1] + len(line))
        self.nl = b"\r\n" if b"\r\n" in self.raw else b"\n"
        self.tree = ast.parse(self.source)
        self.commas = [(self.token_pos(t.start), self.token_pos(t.end))
                       for t in tokenize.tokenize(io.BytesIO(self.raw).readline)
                       if t.type == tokenize.OP and t.string == ","]
        names, modules = {"ConanFile"}, {"conan", "conans"}
        for n in self.tree.body:
            if isinstance(n, ast.ImportFrom) and n.module in modules:
                names.update(a.asname or a.name for a in n.names if a.name == "ConanFile")
            elif isinstance(n, ast.Import):
                modules.update(a.asname or a.name for a in n.names if a.name in ("conan", "conans"))
        classes = [n for n in self.tree.body if isinstance(n, ast.ClassDef)
                   and any((isinstance(b, ast.Name) and b.id in names)
                           or (isinstance(b, ast.Attribute) and b.attr == "ConanFile"
                               and isinstance(b.value, ast.Name) and b.value.id in modules) for b in n.bases)]
        self.cls = classes[0] if len(classes) == 1 else None
        if self.cls and any(isinstance(n, ast.ClassDef) and n is not self.cls
                            and any(isinstance(b, ast.Name) and b.id == self.cls.name for b in n.bases)
                            for n in self.tree.body):
            self.cls = None
        self.attrs, self.methods, self.entries, self.options = {}, {}, [], {}
        self.dynamic = set()
        if self.cls:
            self.analyze()

    def token_pos(self, position):
        row, col = position
        return self.starts[row - 1] + len(self.lines[row - 1].decode()[:col].encode())

    def span(self, node):
        return (self.starts[node.lineno - 1] + node.col_offset,
                self.starts[node.end_lineno - 1] + node.end_col_offset)

    def segment(self, node):
        a, b = self.span(node)
        return self.raw[a:b]

    def indent(self, row):
        return re.match(rb"[ \t]*", self.lines[row - 1]).group()

    def add_entries(self, section, value, owner, context):
        for node in value.elts if isinstance(value, (ast.List, ast.Tuple)) else [value]:
            ref = literal(node)
            if ref is None:
                self.dynamic.add(section)
                continue
            self.entries.append({"full": ref, "section": section, "context": SECTIONS[section],
                                 "line": node.lineno, "source": context, "literal": node,
                                 "owner": owner, "container": value, "editable": True})

    def analyze(self):
        repeated, repeated_methods = set(), set()
        for node in self.cls.body:
            name, value = None, None
            if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
                name, value = node.targets[0].id, node.value
            elif isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name) and node.value:
                name, value = node.target.id, node.value
            if name in (*SECTIONS, "default_options"):
                if name in self.attrs:
                    repeated.add(name)
                    self.dynamic.add(name)
                self.attrs[name] = value
                if name in SECTIONS:
                    self.add_entries(name, value, node, "attribute " + name)
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                if node.name in self.methods:
                    repeated_methods.add(node.name)
                self.methods[node.name] = node
                if node.name in ("requirements", "build_requirements"):
                    self.visit(node.body, node.name)
        value = self.attrs.get("default_options")
        if isinstance(value, ast.Dict):
            for key, option in zip(value.keys, value.values):
                name = literal(key)
                if name is None or not isinstance(option, ast.Constant) or name in self.options:
                    self.dynamic.add("default_options")
                    continue
                if isinstance(option.value, (str, bool, int, float)) or option.value is None:
                    self.options[name] = {"value": str(option.value), "line": key.lineno,
                                          "key_node": key, "value_node": option}
        elif value is not None:
            self.dynamic.add("default_options")
        counts = {}
        for e in self.entries:
            e["selector"] = json.dumps([e["section"], e["source"], e["full"]], ensure_ascii=False)
            counts[e["selector"]] = counts.get(e["selector"], 0) + 1
        for e in self.entries:
            if (counts[e["selector"]] > 1 or (e["section"] in repeated and not isinstance(e["owner"], ast.Expr))
                    or e["source"].split(" / ", 1)[0] in repeated_methods):
                e["editable"] = False

    def visit(self, statements, context):
        for node in statements:
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
                continue
            call = node.value if isinstance(node, ast.Expr) and isinstance(node.value, ast.Call) else None
            if call and isinstance(call.func, ast.Attribute) and isinstance(call.func.value, ast.Name) \
                    and call.func.value.id == "self" and call.func.attr in SECTIONS:
                section = call.func.attr
                arg = call.args[0] if call.args else next(
                    (kw.value for kw in call.keywords if kw.arg in ("ref", "require")), None)
                if literal(arg) is not None:
                    self.add_entries(section, arg, node, context)
                    self.entries[-1]["statement_count"] = len(statements)
                else:
                    self.dynamic.add(section)
            for field, children in ast.iter_fields(node):
                if not isinstance(children, list):
                    continue
                if children and all(isinstance(child, ast.stmt) for child in children):
                    if isinstance(node, ast.If):
                        branch = ("else of " if field == "orelse" else "if ") + ast.get_source_segment(self.source, node.test)
                    else:
                        branch = type(node).__name__ + " " + field
                    self.visit(children, context + " / " + branch)
                elif isinstance(node, ast.Try) and field == "handlers":
                    for handler in children:
                        self.visit(handler.body, context + " / except")
                elif hasattr(ast, "Match") and isinstance(node, ast.Match) and field == "cases":
                    for case in children:
                        self.visit(case.body, context + " / case " + ast.get_source_segment(self.source, case.pattern))

    def analysis(self):
        return {"dependencies": [{k: e[k] for k in ("full", "section", "context", "line",
                                                    "source", "selector", "editable")} for e in self.entries],
                "options": {k: {"value": v["value"], "line": v["line"]} for k, v in self.options.items()},
                "dynamic": sorted(self.dynamic), "editable": self.cls is not None,
                "reason": None if self.cls else "Expected one ConanFile subclass; use the resolved graph or edit the recipe."}

    def apply(self, edits):
        data = self.raw
        for a, b, text in sorted(edits, key=lambda e: (e[0], e[1]), reverse=True):
            data = data[:a] + text + data[b:]
        return ("\ufeff" if self.bom else "") + data.decode()

    @staticmethod
    def quote(value):
        return json.dumps(value, ensure_ascii=False).encode()

    def quote_like(self, node, value):
        old = self.segment(node)
        if old.startswith(b"'") and not old.startswith(b"'''") and "'" not in value and "\\" not in value:
            return ("'" + value + "'").encode()
        return self.quote(value)

    def comma(self, start, end):
        return next(((a, b) for a, b in self.commas if start <= a < end), None)

    def append(self, container, nodes, value):
        start, end = self.span(container)
        closing = self.raw[end - 1:end] in (b")", b"]", b"}")
        close_start = end - 1 if closing else end
        edits = []
        last_end = self.span(nodes[-1])[1] if nodes else start + 1
        comma = self.comma(last_end, close_start) if nodes else None
        own_line = closing and container.lineno != container.end_lineno and not self.raw[
            self.starts[container.end_lineno - 1]:close_start].strip()
        if own_line:
            position = self.starts[container.end_lineno - 1]
            if nodes and not comma:
                edits.append((last_end, last_end, b","))
            indent = self.indent(nodes[-1].lineno) if nodes else self.indent(container.end_lineno) + b"    "
            if indent == self.indent(container.end_lineno):
                indent += b"    "
            edits.append((position, position, indent + value + b"," + self.nl))
        elif nodes:
            edits.append((last_end, last_end, b", " + value))
        else:
            edits.append((close_start, close_start, value))
        return edits

    def remove_member(self, container, spans, index):
        start, end = self.span(container)
        a, b = spans[index]
        if len(spans) == 1 and isinstance(container, ast.Tuple) and self.raw[start:start + 1] != b"(":
            return [(start, end, b"()")]
        following = spans[index + 1][0] if index + 1 < len(spans) else end
        comma = self.comma(b, following)
        if not comma and index > 0:
            comma = self.comma(spans[index - 1][1], a)
        edits = [(a, b, b"")]
        if comma:
            edits.append((*comma, b""))
        return edits

    def class_position(self):
        node = self.cls.body[0]
        if node.lineno == self.cls.lineno:
            raise ValueError("One-line class requires a source expansion.")
        if isinstance(node, ast.Expr) and literal(node.value) is not None:
            if len(self.cls.body) == 1:
                position = self.starts[node.end_lineno]
                prefix = b"" if self.raw[:position].endswith(b"\n") else self.nl
                return position, self.indent(node.lineno), prefix
            node = self.cls.body[1]
        row = min([node.lineno] + [n.lineno for n in getattr(node, "decorator_list", [])])
        return self.starts[row - 1], self.indent(row), b""

    def insert_class(self, statement):
        first = self.cls.body[0]
        if first.lineno == self.cls.lineno:
            # Convert only the inline suite to an indented suite. Preserve
            # the original statements and a possible leading docstring.
            position = self.span(first)[0]
            indent = self.indent(self.cls.lineno) + b"    "
            if isinstance(first, ast.Expr) and literal(first.value) is not None:
                end = self.starts[self.cls.body[-1].end_lineno]
                prefix = b"" if self.raw[:end].endswith(b"\n") else self.nl
                return [(position, position, self.nl + indent),
                        (end, end, prefix + indent + statement + self.nl)]
            return [(position, position, self.nl + indent + statement + self.nl + indent)]
        position, indent, prefix = self.class_position()
        return [(position, position, prefix + indent + statement + self.nl)]

    def insert_call(self, method, section, ref):
        call = b"self." + section.encode() + b"(" + self.quote(ref) + b")"
        if not method:
            if len(self.cls.bases) != 1:
                raise ValueError("Add the requirement in the recipe's inherited method first.")
            first = self.cls.body[0]
            indent = self.indent(first.lineno)
            if first.lineno == self.cls.lineno:
                indent += b"    "
            return self.insert_class(b"def " + METHODS[section].encode() + b"(self):" + self.nl
                                     + indent + b"    " + call + self.nl)
        if isinstance(method, ast.AsyncFunctionDef):
            raise ValueError("Edit the asynchronous method in the recipe.")
        body = method.body
        first = body[0]
        docstring = isinstance(first, ast.Expr) and literal(first.value) is not None
        if docstring and len(body) == 1:
            _, b = self.span(first)
            if first.lineno == method.lineno:
                return [(b, b, b"; " + call)]
            return [(b, b, self.nl + self.indent(first.lineno) + call)]
        node = body[1] if docstring else first
        a, _ = self.span(node)
        if node.lineno == method.lineno or self.raw[self.starts[node.lineno - 1]:a].strip():
            return [(a, a, call + b"; ")]
        position = self.starts[node.lineno - 1]
        return [(position, position, self.indent(node.lineno) + call + self.nl)]

    def edit(self, change):
        if not self.cls:
            raise ValueError(self.analysis()["reason"])
        kind = change["kind"]
        if kind == "add":
            section, ref = change["section"], change["reference"]
            if any(e["section"] == section and e["full"].split("/", 1)[0] == ref.split("/", 1)[0]
                   for e in self.entries):
                raise ValueError("Dependency already declared in " + section)
            attribute = self.attrs.get(section)
            if attribute is not None and section not in self.dynamic:
                if isinstance(attribute, ast.Constant) and isinstance(attribute.value, str):
                    return [(*self.span(attribute), b"(" + self.segment(attribute) + b", " + self.quote(ref) + b")")]
                if isinstance(attribute, (ast.List, ast.Tuple)):
                    return self.append(attribute, attribute.elts, self.quote(ref))
            method = self.methods.get(METHODS[section])
            if method or attribute is not None or any(e["section"] == section for e in self.entries):
                return self.insert_call(method, section, ref)
            return self.insert_class(section.encode() + b" = (" + self.quote(ref) + b",)")
        if kind == "option":
            key, value = change["key"], change.get("value")
            dictionary = self.attrs.get("default_options")
            if "default_options" in self.dynamic:
                raise ValueError("default_options is dynamic; edit the recipe or use a Conan profile.")
            existing = self.options.get(key)
            if value is None:
                if not existing:
                    return []
                spans = [(self.span(k)[0], self.span(v)[1]) for k, v in zip(dictionary.keys, dictionary.values)]
                index = next(i for i, k in enumerate(dictionary.keys) if literal(k) == key)
                return self.remove_member(dictionary, spans, index)
            encoded = value.encode() if value in ("True", "False", "None") else self.quote(value)
            if existing:
                node = existing["value_node"]
                if isinstance(node.value, str):
                    encoded = self.quote_like(node, value)
                elif type(node.value) in (int, float):
                    try:
                        numeric = type(node.value)(value)
                        if type(numeric) is not float or math.isfinite(numeric):
                            encoded = repr(numeric).encode()
                    except ValueError:
                        pass
                return [(*self.span(node), encoded)]
            pair = self.quote(key) + b": " + encoded
            if isinstance(dictionary, ast.Dict):
                return self.append(dictionary, dictionary.values, pair)
            return self.insert_class(b"default_options = {" + pair + b"}")
        matches = [e for e in self.entries if e["selector"] == change.get("selector")]
        if len(matches) != 1 or not matches[0]["editable"]:
            raise ValueError("The declaration is ambiguous or dynamic. Open the recipe to edit it.")
        entry = matches[0]
        node, owner, container = entry["literal"], entry["owner"], entry["container"]
        if kind == "version":
            return [(*self.span(node), self.quote_like(node, change["reference"]))]
        if kind == "remove":
            if isinstance(owner, ast.Expr):
                a, b = self.span(owner)
                line_start, line_end = self.starts[owner.lineno - 1], self.starts[owner.end_lineno]
                prefix, suffix = self.raw[line_start:a], self.raw[b:line_end]
                if entry.get("statement_count", 1) > 1 and not prefix.strip():
                    if not suffix.strip():
                        return [(line_start, line_end, b"")]
                    if suffix.lstrip().startswith(b"#"):
                        return [(a, b, b"")]
                # Preserve valid Python for an otherwise empty branch or a
                # semicolon-separated statement on a single source line.
                return [(a, b, b"pass")]
            if isinstance(container, (ast.List, ast.Tuple)):
                return self.remove_member(container, [self.span(e) for e in container.elts],
                                          next(i for i, e in enumerate(container.elts) if e is node))
            return [(*self.span(container), b"()")]
        raise ValueError("Unsupported Python recipe edit")


def main():
    request = json.load(sys.stdin)
    recipe = Recipe(request["source"])
    source = request["source"]
    if request.get("change"):
        source = recipe.apply(recipe.edit(request["change"]))
        recipe = Recipe(source)
        compile(recipe.source, "<conanfile.py>", "exec")
    print(json.dumps({"source": source, "analysis": recipe.analysis()}, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except (SyntaxError, ValueError, UnicodeError, tokenize.TokenError) as error:
        print(json.dumps({"error": str(error)}))
