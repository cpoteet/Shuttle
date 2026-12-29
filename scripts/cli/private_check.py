#!/usr/bin/env python3
"""Refuse a recording that still holds something private.

Usage: python3 -I scripts/cli/private_check.py FILE...
Exit 1 and one line per finding (file, line number and what kind, never the text itself) when a file holds the
home folder, this Mac's temporary folder, the user name, the computer's name or installation id, an email address or
a token-shaped string. See scripts/cli/README.md
"""
import os
import re
import sys

HOME = os.path.expanduser("~")
USER = os.path.basename(HOME)
ALLOWED_EMAILS = {"me@example.com", "user@example.com", "noreply@anthropic.com"}
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}")
CHECKS = [
    ("home folder", re.compile(re.escape(HOME) + r"\b|-Users-" + re.escape(USER) + "-")),
    ("temporary folder", re.compile(r"-var-folders-|/var/folders/\w\w/\w{20,}")),
    ("user name", re.compile(rf"(?<![A-Za-z0-9]){re.escape(USER)}(?![A-Za-z0-9])", re.IGNORECASE)),
    ("computer", re.compile(r'"serverName":\s*"(?!host\.local")[^"]*\.local"|"installationId":\s*"(?!0{8}-)')),
    ("token", re.compile(r"Bearer [A-Za-z0-9._~+/=-]{16,}|\b(?:gh[pousr]|github_pat)_[A-Za-z0-9_]{20,}|\b(?:sk|ctx7sk|xox[abp])-[A-Za-z0-9_-]{16,}")),
]


def findings(line):
    found = [label for label, pattern in CHECKS if pattern.search(line)]
    if any(address.lower() not in ALLOWED_EMAILS for address in EMAIL.findall(line)):
        found.append("email address")
    return found


def main():
    failed = False
    for path in sys.argv[1:]:
        with open(path, errors="replace") as file:
            for number, line in enumerate(file, 1):
                for label in findings(line):
                    failed = True
                    print(f"{os.path.basename(path)}:{number}: {label}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
