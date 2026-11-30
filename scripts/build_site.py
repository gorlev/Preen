#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Builds the website's pages, one per language, from site/src.

  site/src/index.template.html   the page, with {{key}} placeholders
  site/src/strings/<lang>.json   the text of each language (en is the source)

writes site/index.html (English), site/<lang>/index.html for the other
languages and site/sitemap.xml. The generated pages are committed, because
GitHub Pages serves the site folder as it is.

Usage:
  scripts/build_site.py           build
  scripts/build_site.py --check   exit 1 if a generated file is out of date
                                  or a translation breaks the page
"""

import argparse
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SITE = os.path.join(ROOT, "site")
SRC = os.path.join(SITE, "src")
BASE_URL = "https://gorlev.github.io/Preen/"

# Same languages as the app, each named in its own language.
LANGUAGES = [
    ("en", "English", "en_US"),
    ("tr", "Türkçe", "tr_TR"),
    ("de", "Deutsch", "de_DE"),
    ("es", "Español", "es_ES"),
    ("fr", "Français", "fr_FR"),
]

GLOBE = ('<svg aria-hidden="true" viewBox="0 0 20 20" width="16" height="16"><circle cx="10" cy="10" r="7.25" '
         'fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M2.9 10h14.2M10 2.75c2 2.1 3 4.5 3 7.25s-1 5.15-3 7.25'
         'M10 2.75c-2 2.1-3 4.5-3 7.25s1 5.15 3 7.25" fill="none" stroke="currentColor" stroke-width="1.5"/></svg>')
CHEVRON = ('<svg aria-hidden="true" viewBox="0 0 12 12" width="10" height="10"><path d="M2.5 4.5 6 8l3.5-3.5" '
           'fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>')
CHECK = ('<svg aria-hidden="true" viewBox="0 0 16 16" width="14" height="14"><path d="M3.5 8.5l3 3 6-7" '
         'fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg>')


def fail(message):
    sys.exit(f"build_site: {message}")


def load_strings():
    strings = {}
    for code, _, _ in LANGUAGES:
        path = os.path.join(SRC, "strings", f"{code}.json")
        if not os.path.exists(path):
            fail(f"missing {os.path.relpath(path, ROOT)}")
        with open(path, encoding="utf-8") as handle:
            strings[code] = json.load(handle)
    return strings


def tags(fragment):
    return sorted(re.findall(r"</?([a-z0-9]+)", fragment))


def validate(strings, template):
    """Every language has every key, keeps the markup of the English text and
    puts nothing into an attribute that could end it."""
    source = strings["en"]
    used = set(re.findall(r"\{\{([a-z0-9_.-]+)\}\}", template))
    problems = []
    for code, values in strings.items():
        missing = sorted(set(source) - set(values))
        extra = sorted(set(values) - set(source))
        if missing:
            problems.append(f"{code}: missing {', '.join(missing[:5])}")
        if extra:
            problems.append(f"{code}: unknown {', '.join(extra[:5])}")
        for key, value in values.items():
            if key not in source:
                continue
            if tags(value) != tags(source[key]):
                problems.append(f"{code}: {key} changes the markup")
            if re.search(r'content="\{\{' + re.escape(key) + r'\}\}"|(alt|aria-label|title)="\{\{'
                         + re.escape(key) + r'\}\}"', template) and ('"' in value or "<" in value):
                problems.append(f"{code}: {key} is an attribute and must not contain \" or <")
            if "{version}" in source[key] and "{version}" not in value:
                problems.append(f"{code}: {key} lost the {{version}} placeholder")
    unknown = sorted(k for k in used if k not in source and k not in PAGE_KEYS)
    if unknown:
        problems.append("template uses keys without text: " + ", ".join(unknown))
    if problems:
        fail("translation problems:\n  " + "\n  ".join(problems))


PAGE_KEYS = {"lang", "url", "locale", "base", "shots", "alternates", "langpicker", "langlinks", "i18njson"}


def page_href(code, base):
    """Relative link from a page (at `base` from the site root) to a language."""
    if code == "en":
        return base or "./"
    return f"{base}{code}/"


def page_url(code):
    return BASE_URL if code == "en" else f"{BASE_URL}{code}/"


def render(template, strings, code):
    values = strings[code]
    base = "" if code == "en" else "../"
    shots_dir = "assets/" if code == "en" else f"assets/{code}/"
    if code != "en" and not os.path.exists(os.path.join(SITE, shots_dir, "shot-sources.webp")):
        shots_dir = "assets/"  # no screenshots in this language yet: use the English ones
    alternates = "\n".join(
        f'  <link rel="alternate" hreflang="{c}" href="{page_url(c)}">' for c, _, _ in LANGUAGES
    ) + f'\n  <link rel="alternate" hreflang="x-default" href="{page_url("en")}">'

    current = next(name for c, name, _ in LANGUAGES if c == code)
    items = "".join(
        f'<li><a role="menuitemradio" aria-checked="{"true" if c == code else "false"}" lang="{c}" hreflang="{c}" '
        f'href="{page_href(c, base)}" data-lang="{c}">'
        f'<span>{name}</span>{CHECK if c == code else ""}</a></li>'
        for c, name, _ in LANGUAGES
    )
    picker = (
        f'<div class="lang-picker" data-lang-picker>'
        f'<button type="button" class="lang-button" aria-haspopup="true" aria-expanded="false" '
        f'aria-label="{values["lang.label"]}: {current}" data-lang-button>{GLOBE}'
        f'<span class="lang-code">{code.upper()}</span>{CHEVRON}</button>'
        f'<ul class="lang-menu" role="menu" aria-label="{values["lang.label"]}" hidden data-lang-menu>{items}</ul>'
        f'</div>'
    )
    current_attr = ' aria-current="page"'
    links = " ".join(
        f'<a lang="{c}" hreflang="{c}" href="{page_href(c, base)}"'
        f'{current_attr if c == code else ""} data-lang="{c}">{name}</a>'
        for c, name, _ in LANGUAGES
    )
    script_strings = {k[3:]: v for k, v in values.items() if k.startswith("js.")}
    script_strings["lang"] = code
    script_strings["suggest"] = {
        c: {"text": strings[c]["suggest.text"], "action": strings[c]["suggest.action"],
            "href": page_href(c, base), "close": strings[c]["js.dismiss"]}
        for c, _, _ in LANGUAGES
    }
    page = {
        "lang": code,
        "url": page_url(code),
        "locale": next(loc for c, _, loc in LANGUAGES if c == code),
        "base": base,
        "shots": base + shots_dir,
        "alternates": alternates,
        "langpicker": picker,
        "langlinks": links,
        # Inside <script type="application/json">: only "</" could end the element.
        "i18njson": json.dumps(script_strings, ensure_ascii=False).replace("</", "<\\/"),
    }

    def substitute(match):
        key = match.group(1)
        if key in page:
            return page[key]
        # A space before a line break keeps words apart where small screens
        # hide the break; at the end of a line the space is invisible.
        return re.sub(r"\s*<br>", " <br>", values[key])

    return re.sub(r"\{\{([a-z0-9_.-]+)\}\}", substitute, template)


def sitemap():
    entries = []
    for code, _, _ in LANGUAGES:
        links = "".join(
            f'\n    <xhtml:link rel="alternate" hreflang="{c}" href="{page_url(c)}"/>' for c, _, _ in LANGUAGES
        )
        entries.append(f"  <url>\n    <loc>{page_url(code)}</loc>{links}\n  </url>")
    return ('<?xml version="1.0" encoding="UTF-8"?>\n'
            '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" '
            'xmlns:xhtml="http://www.w3.org/1999/xhtml">\n' + "\n".join(entries) + "\n</urlset>\n")


def outputs():
    with open(os.path.join(SRC, "index.template.html"), encoding="utf-8") as handle:
        template = handle.read()
    strings = load_strings()
    validate(strings, template)
    files = {}
    for code, _, _ in LANGUAGES:
        path = os.path.join(SITE, "index.html") if code == "en" else os.path.join(SITE, code, "index.html")
        files[path] = render(template, strings, code)
    files[os.path.join(SITE, "sitemap.xml")] = sitemap()
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    files = outputs()
    if args.check:
        stale = []
        for path, text in files.items():
            current = open(path, encoding="utf-8").read() if os.path.exists(path) else None
            if current != text:
                stale.append(os.path.relpath(path, ROOT))
        if stale:
            fail("out of date, run scripts/build_site.py: " + ", ".join(stale))
        print("ok    website pages are up to date")
        return
    for path, text in files.items():
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(text)
        print("wrote", os.path.relpath(path, ROOT))


if __name__ == "__main__":
    main()
