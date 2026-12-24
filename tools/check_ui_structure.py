#!/usr/bin/env python3
"""Run the UI structure rules from check-ui-structure.ps1 on macOS/Linux.

The PowerShell file remains the single source of truth. This runner only
parses the Require-File, Require-Text, Require-MethodText, Require-OrderedText and Reject-Text
calls that the existing gate uses.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PS1 = ROOT / "tools" / "check-ui-structure.ps1"
QUOTED = re.compile(r'"((?:[^"`]|`.)*)"')
VAR_ASSIGN = re.compile(r'^\$(\w+)\s*=\s*"((?:[^"`]|`.)*)"\s*$')


def unescape(value: str) -> str:
    return re.sub(r'`(.)', r'\1', value)


def read(path: str):
    full = ROOT / path
    if not full.exists():
        return None
    return full.read_text(encoding="utf-8")


def method_text(content: str, method: str):
    # Match the same two-space ArkTS method boundaries used by the PS1 gate.
    pattern = (r"^  (?:@(?:Local)?Builder\s+)?(?:private\s+)?" + re.escape(method)
               + r"\([^\r\n]*\)\s*(?::\s*[^\{\r\n]+)?\{.*?^  \}")
    match = re.search(pattern, content, re.MULTILINE | re.DOTALL)
    return match.group(0) if match else None


def main() -> int:
    variables = {}
    failures = []
    for raw_line in PS1.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        assign = VAR_ASSIGN.match(line)
        if assign:
            variables[assign.group(1)] = unescape(assign.group(2))
            continue

        if line.startswith("Require-File "):
            path = unescape(QUOTED.findall(line)[0])
            if read(path) is None:
                failures.append(f"Missing file: {path}")
        elif line.startswith("Require-MethodText "):
            path, method, pattern, message = [unescape(value) for value in QUOTED.findall(line)]
            content = read(path)
            if content is None:
                failures.append(f"Missing file for method check: {path}")
                continue
            body = method_text(content, method)
            if body is None or re.search(pattern, body, re.IGNORECASE) is None:
                failures.append(message)
        elif line.startswith("Require-OrderedText "):
            head, _, rest = line.partition("@(")
            path = unescape(QUOTED.findall(head)[0])
            array_part, _, tail = rest.partition(")")
            patterns = [unescape(p) for p in QUOTED.findall(array_part)]
            message = unescape(QUOTED.findall(tail)[0])
            content = read(path)
            if content is None:
                failures.append(f"Missing file for ordered text check: {path}")
                continue
            offset = 0
            for pattern in patterns:
                match = re.search(pattern, content[offset:])
                if match is None:
                    failures.append(message)
                    break
                offset += match.end()
        elif line.startswith("Require-Text ") or line.startswith("Reject-Text "):
            is_require = line.startswith("Require-Text ")
            args = line.split(" ", 1)[1]
            path_match = QUOTED.match(args)
            path = unescape(path_match.group(1))
            remainder = args[path_match.end():].strip()
            if remainder.startswith("$"):
                var_name, _, remainder = remainder[1:].partition(" ")
                pattern = variables[var_name]
                remainder = remainder.strip()
            else:
                pattern_match = QUOTED.match(remainder)
                pattern = unescape(pattern_match.group(1))
                remainder = remainder[pattern_match.end():].strip()
            message = unescape(QUOTED.match(remainder).group(1))
            content = read(path)
            if content is None:
                if is_require:
                    failures.append(f"Missing file for text check: {path}")
                continue
            found = re.search(pattern, content, re.IGNORECASE) is not None
            if is_require and not found:
                failures.append(message)
            if not is_require and found:
                failures.append(message)

    if failures:
        for failure in failures:
            print(f"UI structure check failed: {failure}")
        return 1
    print("UI structure check passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
