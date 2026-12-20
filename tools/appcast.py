#!/usr/bin/env python3
"""Write Sparkle's appcast.xml for one release (the latest; Sparkle only needs the newest item).

    python3 -I tools/appcast.py --version 1.0.0 --build 202612191200 --url <dmg url> \
        --signature '<sign_update output>' --notes docs/release-notes/1.0.0.md > appcast.xml

--signature is the line `sign_update` prints: sparkle:edSignature="…" length="…".
The release notes window shows the English part of the notes file (above the `---` line).
"""
import argparse, datetime, html, re, sys

def notes_html(path):
    # Same rule as release.sh: the English part ends at the first line of three or more dashes.
    text = re.split(r"^-{3,}[ \t]*$", open(path, encoding="utf-8").read(), maxsplit=1, flags=re.M)[0]
    out, in_list = [], False
    def inline(s):
        s = html.escape(s, quote=False)
        s = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", s)
        s = re.sub(r"`(.+?)`", r"<code>\1</code>", s)
        return s
    for line in text.splitlines():
        line = line.rstrip()
        if line.startswith("- "):
            if not in_list: out.append("<ul>"); in_list = True
            out.append("<li>%s</li>" % inline(line[2:]))
            continue
        if in_list: out.append("</ul>"); in_list = False
        if line.startswith("### "): out.append("<h3>%s</h3>" % inline(line[4:]))
        elif line: out.append("<p>%s</p>" % inline(line))
    if in_list: out.append("</ul>")
    return "\n".join(out)

def main():
    a = argparse.ArgumentParser()
    for k in ("version", "build", "url", "signature", "notes"): a.add_argument("--" + k, required=True)
    a.add_argument("--min-system", default="13.0")
    a.add_argument("--changelog", default="https://sweeper.chind.app/changelog")
    o = a.parse_args()
    if not re.fullmatch(r"\d+\.\d+\.\d+", o.version): sys.exit("version must be x.y.z")
    if not re.fullmatch(r"\d+", o.build): sys.exit("build must be a number (CFBundleVersion)")
    if not o.url.startswith("https://"): sys.exit("url must be https")
    m = re.fullmatch(r'\s*sparkle:edSignature="([A-Za-z0-9+/=]+)"\s+length="(\d+)"\s*', o.signature)
    if not m: sys.exit("signature must be the line sign_update prints")
    sig, length = m.groups()
    date = datetime.datetime.now(datetime.timezone.utc).strftime("%a, %d %b %Y %H:%M:%S +0000")
    notes = notes_html(o.notes).replace("]]>", "]]&gt;")
    print(f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Agent Sweeper</title>
    <link>https://sweeper.chind.app</link>
    <item>
      <title>Agent Sweeper {o.version}</title>
      <pubDate>{date}</pubDate>
      <sparkle:version>{o.build}</sparkle:version>
      <sparkle:shortVersionString>{o.version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{html.escape(o.min_system)}</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>{html.escape(o.changelog)}</sparkle:fullReleaseNotesLink>
      <description><![CDATA[{notes}]]></description>
      <enclosure url="{html.escape(o.url)}" type="application/octet-stream" sparkle:edSignature="{sig}" length="{length}"/>
    </item>
  </channel>
</rss>""")

if __name__ == "__main__":
    main()
