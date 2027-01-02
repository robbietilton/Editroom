#!/usr/bin/env python3
"""Puts the Chinese interface onto the copy of the sources made at build time, so the sources stay English.

    apply_translations.py --list     every string literal in the sources, once, with how often and where it's used
    apply_translations.py --report   literals the table hasn't got, to see what's left to translate
    apply_translations.py            rewrite, in build/cn-src, the literals the table has

The table is the .txt files in translations/ beside this script: lines of `=== <English>` followed by one line of
Chinese, both written exactly as they go between the quotes in Swift: `=== Export (\\(key))` then `导出 (\\(key))`.
`=== @UI/* <English>` changes it only in files matching the patterns, for a phrase that is also something else
elsewhere: a keyword the Local brain matches on, or a line of the prompt sent to Claude. Prompts, keyword tables,
and anything a file or another program reads (keys, format names, XML) are not in it at all.

The only folder this script writes to is build/cn-src, found from where this script is; it takes no paths.
"""
import collections
import fnmatch
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent  # CN/
REPO = HERE.parent
SOURCES = REPO / 'Editroom'  # the English sources: read, never written
COPY = REPO / 'build' / 'cn-src'  # build-cn.sh's copy of them: the only folder rewritten
TABLES = HERE / 'translations'


def skip_string(src, i):
    """i is at the first character of a string literal; returns the index just past its last."""
    n = len(src)
    if src[i] == '#':
        j = i
        while j < n and src[j] == '#':
            j += 1
        if j >= n or src[j] != '"':
            return i + 1
        hashes = j - i
        if src.startswith('"""', j):
            close = '"""' + '#' * hashes
            p = src.find(close, j + 3)
            return n if p < 0 else p + len(close)
        close = '"' + '#' * hashes
        interp = '\\' + '#' * hashes + '('
        p = j + 1
        while p < n:
            if src.startswith(close, p):
                return p + len(close)
            if src.startswith(interp, p):
                p = skip_parens(src, p + len(interp))
            elif src[p] == '\n':
                return p
            else:
                p += 1
        return n
    if src.startswith('"""', i):
        p = i + 3
        while p < n:
            if src[p] == '\\':
                p += 2
            elif src[p] == '"':
                q = p
                while q < n and src[q] == '"':
                    q += 1
                if q - p >= 3:  # the last three close; any before them are content
                    return q
                p = q
            else:
                p += 1
        return n
    p = i + 1
    while p < n:
        c = src[p]
        if c == '\\' and p + 1 < n:
            p = skip_parens(src, p + 2) if src[p + 1] == '(' else p + 2
        elif c == '"':
            return p + 1
        elif c == '\n':
            return p
        else:
            p += 1
    return n


def skip_parens(src, k):
    """k is just past an opening parenthesis; returns the index just past its closing one."""
    depth = 1
    n = len(src)
    while k < n and depth:
        c = src[k]
        if c == '"' or (c == '#' and k + 1 < n and src[k + 1] in '#"'):
            k = skip_string(src, k)
        elif c == '/' and src.startswith('//', k):
            e = src.find('\n', k)
            k = n if e < 0 else e
        elif c == '/' and src.startswith('/*', k):
            depth0 = 1
            k += 2
            while k < n and depth0:
                if src.startswith('/*', k):
                    depth0 += 1
                    k += 2
                elif src.startswith('*/', k):
                    depth0 -= 1
                    k += 2
                else:
                    k += 1
        else:
            if c == '(':
                depth += 1
            elif c == ')':
                depth -= 1
            k += 1
    return k


def literals(src):
    """Every string literal in the file as (kind, start, end); kind is string, raw or multiline."""
    out = []
    i = 0
    n = len(src)
    while i < n:
        c = src[i]
        if c == '/' and src.startswith('//', i):
            e = src.find('\n', i)
            i = n if e < 0 else e
        elif c == '/' and src.startswith('/*', i):
            depth = 1
            i += 2
            while i < n and depth:
                if src.startswith('/*', i):
                    depth += 1
                    i += 2
                elif src.startswith('*/', i):
                    depth -= 1
                    i += 2
                else:
                    i += 1
        elif c == '"' or (c == '#' and i + 1 < n and src[i + 1] in '#"'):
            e = skip_string(src, i)
            if e > i:
                kind = 'raw' if c == '#' else ('multiline' if src.startswith('"""', i) else 'string')
                out.append((kind, i, e))
                i = e
            else:
                i += 1
        else:
            i += 1
    return out


def content(src, lit):
    """What's between the quotes."""
    kind, s, e = lit
    if kind == 'string':
        return src[s + 1:e - 1]
    if kind == 'multiline':
        return src[s + 3:e - 3]
    hashes = 0
    while src[s + hashes] == '#':
        hashes += 1
    return src[s + hashes + 1:e - hashes - 1]


def interpolations(text):
    """The expressions inside \\(...) and \\#(...), as written but for the words in their own string literals,
    which the Chinese may put its own way: `\\(n == 1 ? "clip" : "clips")` is `\\(n) 个片段`'s to change."""
    found = []
    i = 0
    while i < len(text):
        if text[i] == '\\':
            j = i + 1
            while j < len(text) and text[j] == '#':
                j += 1
            if j < len(text) and text[j] == '(':
                e = skip_parens(text, j + 1)
                code = text[j + 1:e - 1]
                for lit in reversed(literals(code)):
                    if lit[0] == 'string':
                        code = code[:lit[1] + 1] + code[lit[2] - 1:]
                found.append('(' + code + ')')
                i = e
            else:
                i = j + 1
        else:
            i += 1
    return collections.Counter(found)


def check(english, chinese):
    """Why the Chinese can't go where the English was, or None."""
    if '\n' in chinese or '\r' in chinese:
        return 'has a line break; write \\n'
    i = 0
    while i < len(chinese):
        c = chinese[i]
        if c == '\\' and i + 1 < len(chinese):
            i = skip_parens(chinese, i + 2) if chinese[i + 1] == '(' else i + 2
        elif c == '"':
            return 'has an unescaped quote'
        else:
            i += 1
    extra = interpolations(chinese) - interpolations(english)
    if extra:
        return 'has an interpolation the English has not: ' + ', '.join(extra)
    return None


def swift_files(root):
    """The .swift files under root, each resolved to its real path and only if that is still under root."""
    root = Path(root).resolve()
    for path in sorted(root.rglob('*.swift')):
        target = inside(root, path)
        if target is None:
            sys.exit(f'{path.name} leads out of {root}: leaving it alone')
        yield target


def inside(root, path):
    """path with links and `..` resolved, if that is a file under root; None if it isn't."""
    root, target = Path(root).resolve(), Path(path).resolve()
    if target.is_relative_to(root) and '..' not in target.relative_to(root).parts:
        return target
    return None


def read_table():
    """English to [(Chinese, file patterns or None for every file)], in the order the tables give them."""
    table = collections.OrderedDict()
    files = sorted(TABLES.glob('*.txt'))
    if not files:
        sys.exit(f'No tables in {TABLES}')
    for path in files:
        pending = None
        for no, line in enumerate(path.read_text(encoding='utf-8').split('\n'), 1):
            if pending is None:
                if line.startswith('=== '):
                    pending = line[4:]
                elif line.strip() and not line.startswith('#'):
                    sys.exit(f'{path.name}:{no}: expected \'=== English\' or a comment, got: {line}')
                continue
            english, patterns = pending, None
            if english.startswith('@'):
                # `=== @UI/*|App/* English`: the patterns up to the first space, then the English, as written.
                patterns, _, english = english[1:].partition(' ')
                patterns = patterns.split('|')
            if not english:
                sys.exit(f'{path.name}:{no}: no English on the === line')
            entries = table.setdefault(english, [])
            if any(p is None for _, p in entries) or (patterns is None and entries):
                sys.exit(f'{path.name}:{no}: {english} is in the table twice, once for every file')
            entries.append((line, patterns))
            pending = None
        if pending is not None:
            sys.exit(f'{path.name}: nothing after === {pending}')
    return table


def translation(table, english, rel):
    """The Chinese for this literal in this file, or None: the one entry for every file, or the first of its
    patterns that the file is under."""
    for chinese, patterns in table.get(english, []):
        if patterns is None or any(fnmatch.fnmatch(rel, p) for p in patterns):
            return chinese
    return None


def list_literals():
    used = collections.defaultdict(list)
    for path in swift_files(SOURCES):
        src = path.read_text(encoding='utf-8')
        for lit in literals(src):
            text = content(src, lit)
            if lit[0] == 'multiline':
                text = text.replace('\n', '⏎')
            used[text].append((str(path.relative_to(SOURCES)), src.count('\n', 0, lit[1]) + 1))
    for text, places in sorted(used.items(), key=lambda kv: (-len(kv[1]), kv[0])):
        files = collections.Counter(p for p, _ in places)
        first = places[0]
        print(f"{len(places):4d}  {first[0]}:{first[1]}  [{', '.join(sorted(files))}]  {text}")


def report(table):
    for path in swift_files(SOURCES):
        rel = str(path.relative_to(SOURCES))
        src = path.read_text(encoding='utf-8')
        for lit in literals(src):
            text = content(src, lit)
            if lit[0] == 'string' and text.strip() and translation(table, text, rel) is None:
                print(f'{rel}:{src.count(chr(10), 0, lit[1]) + 1}: {text}')


def apply(table, copy):
    used = collections.Counter()
    for path in swift_files(copy):
        # Said again here, where the file is written: only a real path inside build/cn-src is written to.
        target = inside(copy, path)
        if target is None:
            sys.exit(f'{path} is outside {copy}: not rewriting it')
        rel = str(target.relative_to(copy))
        src = target.read_text(encoding='utf-8')
        edits = []
        for lit in literals(src):
            if lit[0] == 'string':
                chinese = translation(table, content(src, lit), rel)
                if chinese is not None:
                    edits.append((lit[1], lit[2], content(src, lit), chinese))
        if not edits:
            continue
        for _, _, english, chinese in edits:
            used[english, chinese] += 1
        out, at = [], 0
        for s, e, _, chinese in edits:
            out.append(src[at:s + 1])
            out.append(chinese)
            at = e - 1
        out.append(src[at:])
        target.write_text(''.join(out), encoding='utf-8')
    print(f'Replaced {sum(used.values())} literals ({len(used)} different) in {copy}')
    for english, entries in table.items():
        for chinese, patterns in entries:
            if not used[english, chinese]:
                print(f'  not found any more: {english}' + (f' in {patterns}' if patterns else ''))


def main(argv):
    mode = argv[1] if len(argv) == 2 else ''
    if mode == '--list':
        list_literals()
    elif mode == '--report':
        report(read_table())
    elif mode == '':
        copy = COPY.resolve()
        if not copy.is_dir():
            sys.exit(f'No {copy}: build-cn.sh makes it first')
        table = read_table()
        bad = [(e, why) for e, entries in table.items() for c, _ in entries for why in [check(e, c)] if why]
        for english, why in bad:
            print(f'{english!r}: {why}', file=sys.stderr)
        if bad:
            sys.exit(1)
        apply(table, copy)
    else:
        sys.exit(__doc__)


if __name__ == '__main__':
    main(sys.argv)
