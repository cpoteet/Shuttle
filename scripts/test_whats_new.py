"""Tests for whats_new.py. Run: python3 scripts/test_whats_new.py"""
import contextlib
import datetime
import io
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import whats_new
from whats_new import Entry

TODAY = datetime.date(2026, 12, 29)
PAGE = """  <div class="wrap">
    <div class="dates">
      <section class="date" data-date>
        <h2><time datetime="2026-12-28">December 28</time></h2>
        <div class="entries">
          <article data-for="both"><h3>Older</h3><p>Text.</p></article>
        </div>
      </section>
    </div>
"""


class NumberTests(unittest.TestCase):
    def test_counts_within_the_month(self):
        for tags, expected in (([], "2026.12.1"), (["2026.12.1"], "2026.12.2"), (["2026.12.9", "2026.12.10"], "2026.12.11"),
                               (["2026.11.4", "2025.12.7", "v1.0", "test"], "2026.12.1")):
            self.assertEqual(whats_new.next_number(tags, TODAY), expected, tags)

    def test_a_new_year_starts_over(self):
        self.assertEqual(whats_new.next_number(["2026.12.4"], datetime.date(2027, 1, 2)), "2027.1.1")


class ListTests(unittest.TestCase):
    def test_reads_titles_texts_and_agents(self):
        found = whats_new.entries("\n## One\nFirst line\nsecond line.\n\n### Two\nText.\n\nCodex only\n")
        self.assertEqual(found, [Entry("One", "First line second line."), Entry("Two", "Text.", "codex")])

    def test_reads_an_announcement(self):
        found = whats_new.entries("## One\nText.\n\nAnnouncement\n\n## Two\nText.\n\nCodex only\nAnnouncement\n")
        self.assertEqual(found, [Entry("One", "Text.", "both", True), Entry("Two", "Text.", "codex", True)])

    def test_an_empty_list_is_fine(self):
        self.assertEqual(whats_new.entries("\n\n"), [])

    def test_an_unfinished_list_is_refused(self):
        for text in ("## Title only\n", "A stray line\n## One\nText.\n"):
            with self.assertRaises(whats_new.Unreadable):
                whats_new.entries(text)
        with self.assertRaises(whats_new.Unreadable):
            whats_new.split("no line here")

    def test_the_committed_list_can_be_read(self):
        titles = [entry.title for entry in whats_new.entries(whats_new.split(whats_new.read("next.md"))[1])]
        with contextlib.redirect_stdout(io.StringIO()) as printed:
            self.assertEqual(whats_new.main(["check"]), 0)
        self.assertEqual(printed.getvalue().splitlines(), titles)


class PageTests(unittest.TestCase):
    def test_a_new_day_goes_on_top(self):
        page = whats_new.add(PAGE, [Entry("It's <new>", "Run `ls` & go.", "claude")], "2026.12.1", TODAY)
        self.assertIn('<time datetime="2026-12-29">December 29</time>', page)
        self.assertIn('<article data-for="claude" data-release="2026.12.1"><h3>It’s &lt;new&gt;</h3>'
                      '<p>Run <code>ls</code> &amp; go.</p><span class="only">Claude Code only</span></article>', page)
        self.assertLess(page.index("December 29"), page.index("December 28"))
        self.assertEqual(page.count("<section"), page.count("</section>"))

    def test_a_second_release_that_day_joins_its_section(self):
        page = whats_new.add(PAGE, [Entry("First", "Text.")], "2026.12.1", TODAY)
        page = whats_new.add(page, [Entry("Second", "Text.")], "2026.12.2", TODAY)
        self.assertEqual(page.count("December 29"), 1)
        self.assertLess(page.index("Second"), page.index("First"))

    def test_an_announcement_comes_first_that_day(self):
        page = whats_new.add(PAGE, [Entry("News", "Text."), Entry("Big", "Text.", is_announcement=True)], "2026.12.1", TODAY)
        self.assertIn('<article class="announcement" data-for="both" data-release="2026.12.1"><h3>Big</h3>', page)
        page = whats_new.add(page, [Entry("Later", "Text."), Entry("Bigger", "Text.", is_announcement=True)], "2026.12.2", TODAY)
        places = [page.index(f"<h3>{title}</h3>") for title in ("Bigger", "Big", "Later", "News", "Older")]
        self.assertEqual(places, sorted(places))

    def test_a_command_keeps_its_quotes(self):
        self.assertEqual(whats_new.written("It's `git log --format='%h <x>'`, isn't it"),
                         "It’s <code>git log --format='%h &lt;x&gt;'</code>, isn’t it")

    def test_the_real_page_takes_an_entry(self):
        page = whats_new.read("whats-new.html")
        added = whats_new.add(page, [Entry("Title", "Text.")], "2026.12.1", datetime.date(2030, 1, 1))
        self.assertEqual(added.count("<section"), page.count("<section") + 1)


if __name__ == "__main__":
    unittest.main()
