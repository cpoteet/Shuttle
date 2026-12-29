#!/usr/bin/env python3
"""Numbers a release, and moves the entries in website/next.md to website/whats-new.html. See docs/releasing.md

Usage: python3 -I scripts/whats_new.py number [TAG...]     the next release number, given those already used
       python3 -I scripts/whats_new.py check               the titles that are waiting; exit 1 when the list can't be read
       python3 -I scripts/whats_new.py move NUMBER         move them to the page as this release, by the day they were committed
"""
import datetime
import html
import os
import re
import subprocess
import sys
from typing import NamedTuple

WEBSITE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "website")
ONLY = {"Claude Code only": "claude", "Codex only": "codex"}
ANNOUNCEMENT = "Announcement"
TAG = re.compile(r"v?(\d{4})\.(\d{1,2})\.(\d+)")
DATES = '    <div class="dates">\n'
DATE = re.compile(r'      <section class="date" data-date>\n        <h2><time datetime="(?P<day>[\d-]+)">.*\n'
                  r'        <div class="entries">\n(?P<announced>(?:          <article class="announcement".*\n)*)')


class Unreadable(Exception):
    pass


class Entry(NamedTuple):
    title: str
    text: str
    agent: str = "both"
    is_announcement: bool = False


def next_number(tags, today):
    used = [tuple(map(int, match.groups())) for match in map(TAG.fullmatch, tags) if match]
    this_month = [count for year, month, count in used if (year, month) == (today.year, today.month)]
    return f"{today.year}.{today.month}.{max(this_month, default=0) + 1}"


def split(text):
    """What stays in the file, and the entries under its line."""
    head, line, waiting = text.partition("\n---\n")
    if not line:
        raise Unreadable("next.md has lost the --- line above the list")
    return head + line, waiting


def entries(waiting):
    found = []
    before, *blocks = re.split(r"^#+ +", waiting, flags=re.MULTILINE)
    if before.strip():
        raise Unreadable("next.md has text above its first heading")
    for block in blocks:
        title, _, body = block.partition("\n")
        lines = [line.strip() for line in body.strip().splitlines()]
        agents = [ONLY[line] for line in lines if line in ONLY]
        text = " ".join(line for line in lines if line and line not in ONLY and line != ANNOUNCEMENT)
        if not title.strip() or not text:
            raise Unreadable(f"next.md has an entry without a text: {title.strip() or 'no title'}")
        found.append(Entry(title.strip(), text, agents[0] if len(agents) == 1 else "both", ANNOUNCEMENT in lines))
    return found


def written(text):
    parts = re.split(r"`([^`]+)`", text)
    return "".join(f"<code>{html.escape(part, quote=False)}</code>" if place % 2
                   else html.escape(part.replace("'", "’"), quote=False) for place, part in enumerate(parts))


def article(entry, number):
    only = next((f'<span class="only">{name}</span>' for name, value in ONLY.items() if value == entry.agent), "")
    style = 'class="announcement" ' if entry.is_announcement else ""
    return (f'          <article {style}data-for="{entry.agent}" data-release="{number}"><h3>{written(entry.title)}</h3>'
            f"<p>{written(entry.text)}</p>{only}</article>\n")


def add(page, found, number):
    """The entries with their days, each under its day."""
    if page.count(DATES) != 1:
        raise Unreadable("whats-new.html has lost its list of dates")
    for day in sorted({day for _, day in found}):
        page = add_day(page, [entry for entry, its_day in found if its_day == day], number, day)
    return page


def add_day(page, found, number, day):
    announcements, news = ("".join(article(entry, number) for entry in found if entry.is_announcement == first)
                           for first in (True, False))
    dates = list(DATE.finditer(page))
    if match := next((date for date in dates if date["day"] == day.isoformat()), None):
        return page[:match.start("announced")] + announcements + match["announced"] + news + page[match.end():]
    earlier = next((date for date in dates if date["day"] < day.isoformat()), None)
    if not earlier:
        raise Unreadable(f"whats-new.html has no day before {day}")
    section = (f'      <section class="date" data-date>\n        <h2><time datetime="{day.isoformat()}">{day:%B} {day.day}</time></h2>\n'
               f'        <div class="entries">\n{announcements}{news}        </div>\n      </section>\n')
    return page[:earlier.start()] + section + page[earlier.start():]


def heading_days(blame):
    """The day each heading in the list was committed, from git's line porcelain."""
    days, committed, in_list = [], None, False
    for line in blame.splitlines():
        if line.startswith("committer-time "):
            committed = datetime.date.fromtimestamp(int(line.split()[1]))
        elif line == "\t---":
            in_list = True
        elif in_list and re.match(r"\t#+ +", line):
            days.append(committed)
    return days


def with_days(found, days, today):
    """An announcement speaks about the release, so it goes under today."""
    return [(entry, today if entry.is_announcement else day) for entry, day in zip(found, days, strict=True)]


def blame():
    return subprocess.run(["git", "blame", "-M5", "--line-porcelain", "--", "next.md"], cwd=WEBSITE, check=True,
                          capture_output=True, encoding="utf-8").stdout


def read(name):
    with open(os.path.join(WEBSITE, name), encoding="utf-8") as file:
        return file.read()


def write(name, text):
    with open(os.path.join(WEBSITE, name), "w", encoding="utf-8") as file:
        file.write(text)


def main(arguments):
    today = datetime.date.today()
    match arguments:
        case ["number", *tags]:
            print(next_number(tags, today))
        case ["check"]:
            for entry in entries(split(read("next.md"))[1]):
                print(entry.title)
        case ["move", number]:
            kept, waiting = split(read("next.md"))
            if found := entries(waiting):
                found = with_days(found, heading_days(blame()), today)
                write("whats-new.html", add(read("whats-new.html"), found, number))
                write("next.md", kept)
        case _:
            print(__doc__, file=sys.stderr)
            return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Unreadable as problem:
        print(problem, file=sys.stderr)
        sys.exit(1)
