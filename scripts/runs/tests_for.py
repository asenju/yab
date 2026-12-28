#!/usr/bin/env python3
"""Select public Swift test suites for a committed diff.

Print a filter, ``none`` for no Swift changes, or ``all`` when a focused
filter cannot safely cover the change. A missing base is an error, never
an empty successful selection. This public helper has no farm/eval routes.
"""
import argparse
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
TEST_DIRS = (('Tests', 'FastTests'), ('Tests', 'MailCoreTests'))
SOURCES = (('Sources', 'Fast'), ('Sources', 'YabDesign'), ('Sources', 'MailCore'),
           ('Sources', 'YabStore'), ('Sources', 'YabUpdate'))

# Fixture edits can change a test's result without changing any Swift.
FIXTURE_SUITES = {
    'Tests/Fixtures/Calls/slack': 'CallStageSlackTests',
    'Tests/Fixtures/Calls/zoom': 'CallStageZoomTests',
    'Tests/Fixtures/GeminiACP': 'GeminiACPTests',
}

# These suites exercise the source through a differently named feature.
EXTRA_SUITES = {
    'Sources/Fast/ChromiumExtensionPackages.swift': {
        'ChromiumStoreInstallsTests', 'ExtensionOneListTests', 'UnpackedIdentityTests',
    },
    'Sources/Fast/ChromiumPage.swift': {'ChromiumQuestionRequestTests'},
    'Sources/Fast/SitePermissions.swift': {'ChromiumQuestionsTests'},
}


def words(name):
    return re.findall(r'[A-Z]+[0-9]*(?=[A-Z][a-z]|$)|[A-Z][a-z0-9]*|[a-z0-9]+', name)


def stem(word):
    word = word.lower()
    if len(word) > 4 and word.endswith('ies'):
        return word[:-3] + 'y'
    if len(word) > 4 and word.endswith(('sses', 'shes', 'ches', 'xes', 'zes')):
        return word[:-2]
    if len(word) > 3 and word.endswith('s') and not word.endswith(('ss', 'us', 'is')):
        return word[:-1]
    return word


def terms_for(file_stem, declarations_):
    names = set(declarations_)
    terms = []
    if '+' in file_stem:
        left, right = file_stem.split('+', 1)
        left_words = [stem(w) for w in words(left)]
        right_words = [stem(w) for w in words(right)]
        if left_words and right_words:
            terms.append([left_words[0]] + right_words)
            if len(left_words) > 1:
                terms.append([left_words[-1]] + right_words)
            terms.append(left_words + right_words)
        elif right_words:
            terms.append(right_words)
        elif left_words:
            terms.append(left_words)
    else:
        names.add(file_stem)
    for name in names:
        tokens = [stem(w) for w in words(name)]
        if tokens:
            terms.append(tokens)
    return terms


def code_only(text):
    """Mask comments and Swift strings before inspecting declarations."""
    out = list(text)
    i = 0
    while i < len(text):
        end = None
        if text.startswith('//', i):
            end = text.find('\n', i)
            end = len(text) if end < 0 else end
        elif text.startswith('/*', i):
            end, depth = i + 2, 1
            while end < len(text) and depth:
                if text.startswith('/*', end): depth += 1; end += 2
                elif text.startswith('*/', end): depth -= 1; end += 2
                else: end += 1
        else:
            raw = re.compile(r'(#+)(?=["/])').match(text, i)
            hashes = raw[1] if raw else ''
            at = i + len(hashes)
            if text.startswith('"', at) or hashes and text.startswith('/', at):
                quote = '"""' if text.startswith('"""', at) else text[at]
                closing = quote + hashes
                end = at + len(quote)
                while end < len(text):
                    # Consume the escape and its character as a pair. A
                    # doubled backslash leaves the closing quote unescaped.
                    if text.startswith('\\' + hashes, end):
                        end += len(hashes) + 2
                        continue
                    if text.startswith(closing, end):
                        end += len(closing)
                        break
                    end += 1
            elif text[i] == '/' and re.search(r'(?:^|[=(:,\[]|\breturn)\s*$',
                                               text[text.rfind('\n', 0, i) + 1:i]):
                end, bracket = i + 1, False
                while end < len(text):
                    if text[end] == '\\': end += 2; continue
                    if text[end] == '[': bracket = True
                    elif text[end] == ']': bracket = False
                    elif text[end] == '/' and not bracket:
                        end += 1
                        break
                    end += 1
        if end is not None:
            out[i:end] = ['\n' if c == '\n' else ' ' for c in text[i:end]]
            i = end
        else:
            i += 1
    return ''.join(out)


def declarations(text):
    """A conservative lexical inventory, not a Swift compilation result."""
    code = code_only(text)
    stack, closes = [], {}
    for i, char in enumerate(code):
        if char == '{': stack.append(i)
        elif char == '}':
            if not stack: return None
            closes[stack.pop()] = i
    if stack: return None
    found = []
    pattern = r'\b(struct|class|enum|actor|extension)\s+([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*)'
    for match in re.finditer(pattern, code):
        kind, name = match.groups()
        if name in {'func', 'var', 'let', 'subscript'}: continue
        opened = code.find('{', match.end())
        if opened not in closes: return None
        parent = next((d for d in reversed(found) if d['open'] < match.start() < d['end']), None)
        full = name if kind == 'extension' or parent is None else parent['name'] + '.' + name
        prefix = code[max(code.rfind('}', 0, match.start()), code.rfind('{', 0, match.start()),
                          code.rfind(';', 0, match.start())) + 1:match.start()]
        header = code[match.end():opened]
        found.append({'kind': kind, 'name': full, 'start': match.start(), 'open': opened,
                      'end': closes[opened], 'suite': bool(re.search(r'@Suite\b', prefix)),
                      'base': re.search(r':\s*([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*)', header)})
    for declaration in found:
        direct = list(code[declaration['open'] + 1:declaration['end']])
        for child in found:
            if declaration['open'] < child['start'] < child['end'] < declaration['end']:
                low = child['start'] - declaration['open'] - 1
                high = child['end'] - declaration['open']
                direct[low:high] = [' '] * (high - low)
        direct = ''.join(direct)
        declaration['test'] = bool(re.search(r'@Test\b', direct))
        declaration['legacy'] = bool(re.search(r'\bfunc\s+test\w*\s*\(', direct))
        declaration['base'] = declaration['base'][1] if declaration['base'] else None
    return found


def suites_at(root):
    """Map changed files to declared suite types, including extension files."""
    files, unresolved = {}, set()
    for directory in TEST_DIRS:
        for path in root.joinpath(*directory).rglob('*.swift'):
            relative = path.relative_to(root).as_posix()
            parsed = declarations(path.read_text())
            if parsed is None: unresolved.add(relative)
            else: files[relative] = parsed
    definitions = {d['name'] for declarations_ in files.values() for d in declarations_
                   if d['kind'] != 'extension'}
    xctest = {'XCTestCase'}
    while True:
        extra = {d['name'] for declarations_ in files.values() for d in declarations_
                 if d['kind'] == 'class' and d['base'] in xctest}
        if extra <= xctest: break
        xctest |= extra
    by_file = {}
    for path, declarations_ in files.items():
        picked = set()
        for declaration in declarations_:
            name = declaration['name']
            if not (declaration['suite'] or declaration['test']
                    or declaration['legacy'] and name in xctest):
                continue
            if declaration['kind'] == 'extension' and name not in definitions:
                unresolved.add(path)
            else: picked.add(name)
        by_file[path] = picked
    return {'suites': set().union(*by_file.values()) if by_file else set(),
            'files': by_file, 'unresolved': unresolved, 'root': root}


def select(files, inventory):
    """None means broad/incomplete coverage, even if some files mapped."""
    picked = set()
    for file in files:
        path = Path(file)
        if file == 'Package.swift' or file == 'build.sh': return None
        fixture = FIXTURE_SUITES.get(path.parent.as_posix())
        if fixture:
            if fixture not in inventory['suites']: return None
            picked.add(fixture)
            continue
        if path.suffix != '.swift': continue
        if path.parts[:2] in TEST_DIRS:
            found = inventory['files'].get(file, set())
            if not found or file in inventory['unresolved']: return None
        elif path.parts[:2] in SOURCES:
            source = inventory['root'] / file
            if not source.is_file(): return None
            parsed = declarations(source.read_text())
            if parsed is None: return None
            decls = {d['name'] for d in parsed
                     if d['kind'] != 'extension' and '.' not in d['name']}
            terms = terms_for(path.stem, decls)
            exact, partial, fallback = set(), set(), set()
            for suite in inventory['suites']:
                name = suite.split('.')[-1]
                parts = [stem(w) for w in words(name[:-5] if name.endswith('Tests') else name)]
                if not parts:
                    continue
                part_set = set(parts)
                for term in terms:
                    term_set = set(term)
                    if len(term_set) == 1:
                        if parts[0] == term[0]:
                            exact.add(suite)
                    elif term_set <= part_set:
                        exact.add(suite)
                    elif len(term_set) >= 3 and len(term_set & part_set) >= 2:
                        partial.add(suite)
                    elif parts[0] == term[0] or (parts[0] in term[1:] and len(parts[0]) > 3):
                        fallback.add(suite)
            found = exact or partial or fallback
            if not found: return None
            found.update(inventory['suites'].intersection(EXTRA_SUITES.get(file, ())))
        else: return None
        picked.update(found)
    return picked


def changed(root, since):
    result = subprocess.run(['git', '-C', str(root), 'diff', '--name-only', since, 'HEAD', '--'],
                            capture_output=True, text=True, check=True)
    return result.stdout.splitlines()


def completed_nonempty(log):
    """Reject empty execution; this is not proof that every filter target ran."""
    swift = re.findall(r'Test run with (\d+) tests?(?: in \d+ suites?)? passed', log)
    legacy = re.findall(r'Executed (\d+) tests?, with 0 failures', log)
    return any(int(count) > 0 for count in swift + legacy)


def completed_mixed(log):
    """The XCTest aggregate alone can survive a truncated Swift Testing run."""
    aggregate = re.search(
        r"^Test Suite '(?:All|Selected) tests' passed at [^\n]+\n"
        r"\s*Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?0 failures",
        log, re.MULTILINE)
    if not aggregate or int(aggregate[1]) <= int(aggregate[2] or 0):
        return False
    swift = log[aggregate.end():]
    summary = re.search(r'^✔ Test run with [1-9]\d* tests?(?: in \d+ suites?)? passed after ', swift, re.MULTILINE)
    if not summary or re.search(r'^✘ (?:Test|Suite) ', swift, re.MULTILINE):
        return False
    return bool(re.search(r'^✔ Test .+ passed after ', swift[:summary.start()], re.MULTILINE))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=ROOT)
    parser.add_argument('--since', default='origin/main')
    verify = parser.add_mutually_exclusive_group()
    verify.add_argument('--verify-log', type=Path)
    verify.add_argument('--verify-mixed-log', type=Path)
    parser.add_argument('paths', nargs='*')
    args = parser.parse_args(argv)
    if args.verify_mixed_log:
        if completed_mixed(args.verify_mixed_log.read_text(errors='replace')):
            return 0
        print('Expected completed, nonempty passes from both XCTest and Swift Testing.', file=sys.stderr)
        return 2
    if args.verify_log:
        if completed_nonempty(args.verify_log.read_text()):
            return 0
        print('Focused tests supplied no completed nonempty passing run.', file=sys.stderr)
        return 2
    try:
        files = args.paths or changed(args.root, args.since)
    except subprocess.CalledProcessError as error:
        print('Cannot select suites: ' + error.stderr.strip(), file=sys.stderr)
        return 2
    picked = select(files, suites_at(args.root))
    print('all' if picked is None else '|'.join(re.escape(name) for name in sorted(picked)) if picked else 'none')
    return 0


if __name__ == '__main__':
    sys.exit(main())
