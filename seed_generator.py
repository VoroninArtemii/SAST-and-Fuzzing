import json
import re
from pathlib import Path

SEMGREP_REPORT = "semgrep-report.json"
SEED_DIR = Path("generated_seeds")
SEED_DIR.mkdir(exist_ok=True)
STRING_RE = re.compile(r'"((?:[^"\\\n]|\\.)*)"')
NAME_CALL_RE = re.compile(r'([A-Za-z_][A-Za-z0-9_]*)[ \t]*\(')
CONTROL = {"if", "for", "while", "switch", "return", "else", "do", "case",
           "sizeof", "typedef"}

generated = set()
source_cache = {}
definitions_cache = {}


def strip_comments(source):
    result = list(source)
    i = 0
    length = len(source)
    while i < length:
        char = source[i]
        if char == '"' or char == "'":
            quote = char
            i += 1
            while i < length:
                if source[i] == "\\":
                    i += 2
                    continue
                if source[i] == quote:
                    i += 1
                    break
                i += 1
            continue
        if char == "/" and i + 1 < length:
            if source[i + 1] == "/":
                end = source.find("\n", i)
                if end == -1:
                    end = length
                for position in range(i, end):
                    result[position] = " "
                i = end
                continue
            if source[i + 1] == "*":
                end = source.find("*/", i + 2)
                if end == -1:
                    end = length - 2
                for position in range(i, end + 2):
                    if result[position] != "\n":
                        result[position] = " "
                i = end + 2
                continue
        i += 1
    return "".join(result)


def load_source(path):
    if path not in source_cache:
        source_cache[path] = strip_comments(Path(path).read_text(errors="ignore"))
    return source_cache[path]


def parse_function_line(line):
    stripped = line.strip()
    if not stripped or stripped.startswith("#") or stripped.endswith(";"):
        return None
    first = re.match(r'[A-Za-z_][A-Za-z0-9_]*', stripped)
    if first and first.group(0) in CONTROL:
        return None
    for match in NAME_CALL_RE.finditer(line):
        name = match.group(1)
        if name in CONTROL:
            continue
        prefix = line[:match.start()].strip()
        if not prefix or prefix.startswith("("):
            continue
        if prefix.endswith(("(", ",")):
            continue
        if prefix.count('"') % 2 == 1:
            continue
        if re.search(r'[;=]', prefix):
            continue
        if re.search(r'\b(?:return|if|for|while|switch|case|else|do)\b', prefix):
            continue
        if re.search(r'(?:\.|->|:)$', prefix):
            continue
        return name, match.start() + len(name)
    return None


def find_definitions(path, source):
    if path in definitions_cache:
        return definitions_cache[path]
    definitions = []
    offset = 0
    for line in source.splitlines(keepends=True):
        parsed = parse_function_line(line)
        if parsed:
            name, position = parsed
            definitions.append((offset + position, name))
        offset += len(line)
    definitions_cache[path] = definitions
    return definitions


def enclosing_definition(definitions, offset):
    best = None
    for position, name in definitions:
        if position <= offset:
            best = (position, name)
        else:
            break
    return best


def find_function_body(source, definition_offset):
    brace = source.find("{", definition_offset)
    if brace == -1:
        return None
    depth = 1
    position = brace + 1
    while position < len(source):
        if source[position] == "{":
            depth += 1
        elif source[position] == "}":
            depth -= 1
            if depth == 0:
                return source[brace:position]
        position += 1
    return None


def extract_conditions(body):
    result = []
    for literal in STRING_RE.findall(body):
        if literal.startswith("%"):
            continue
        if len(literal) < 2 and not (len(literal) == 1 and not literal.isalnum()):
            continue
        result.append(literal)
    return result


def generate_chains(strings):
    seeds = set()
    chain = ""
    for string in strings:
        seeds.add(string)
        if not chain:
            chain = string
        else:
            chain += string
        seeds.add(chain)
    return seeds


with open(SEMGREP_REPORT) as report_file:
    report = json.load(report_file)

for result in report["results"]:
    file_path = result["path"]
    source = load_source(file_path)
    definitions = find_definitions(file_path, source)
    lines = source.splitlines(keepends=True)
    line_index = result["start"]["line"] - 1
    if line_index < 0 or line_index >= len(lines):
        continue
    line_offset = sum(len(line) for line in lines[:line_index])
    line_end = line_offset + max(len(lines[line_index]) - 1, 0)
    target = enclosing_definition(definitions, line_end)
    if not target:
        continue
    definition_offset, vulnerable_function = target
    print(f"Found vulnerable function: {vulnerable_function}")

    body = find_function_body(source, definition_offset)
    if body:
        generated.update(generate_chains(extract_conditions(body)))

    call_pattern = re.compile(rf'\b{re.escape(vulnerable_function)}\s*\(')
    for match in call_pattern.finditer(source):
        caller = enclosing_definition(definitions, match.start())
        if not caller or caller[0] == definition_offset:
            continue
        caller_name = caller[1]
        if caller_name == vulnerable_function:
            continue
        caller_body = find_function_body(source, caller[0])
        if not caller_body:
            continue
        generated.update(generate_chains(extract_conditions(caller_body)))

for old_seed in SEED_DIR.glob("seed_*.txt"):
    old_seed.unlink()

for index, seed in enumerate(sorted(generated)):
    with open(SEED_DIR / f"seed_{index}.txt", "w") as seed_file:
        seed_file.write(seed)

print(f"Generated {len(generated)} seeds")
