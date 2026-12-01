"""Post a release's CHANGELOG.md to the Dukul Discord changelog channel (Dukul, 2026-11-28).

Usage: python3 .github/discord-changelog.py <tag> <changelog file>
Environment:
  DISCORD_WEBHOOK  the channel's webhook URL (repository secret DISCORD_CHANGELOG_WEBHOOK);
                   empty = nothing is posted (forks, a missing secret)
  GITHUB_REPOSITORY  owner/name (set by Actions)
  ADDON_NAME, ADDON_COLOR (hex, no #), ADDON_ICON (image URL), CURSEFORGE_URL, WOWI_URL, WAGO_URL
  (an empty URL = that site is left out)

The card: the changelog's first "# " line as the title (linked to the GitHub release), the rest as
the text with "## " / "### " / "#### " headings turned bold (embeds have no headings), and the download links.
Discord caps the text at 4096 characters: longer notes are cut at a line with a link to the rest.
"""
import json
import os
import re
import sys
import urllib.error
import urllib.request

LIMIT = 3900   # under Discord's 4096, room for the "full notes" line


def card_text(lines):
    out = []
    for line in lines:
        # The "join us on Discord" line at the top of the notes: not in the post
        # that already sits in the Discord
        if "discord.gg/" in line or "discord.com/invite/" in line:
            continue
        if line.startswith("#### "):
            out.append("***" + line[5:].strip() + "***")
        elif line.startswith("### "):
            out.append("**" + line[4:].strip() + "**")
        elif line.startswith("## "):
            out.append("__**" + line[3:].strip() + "**__")
        else:
            out.append(line.rstrip())
    text = re.sub(r"\n{3,}", "\n\n", "\n".join(out)).strip()
    return text


def main():
    tag, path = sys.argv[1], sys.argv[2]
    hook = os.environ.get("DISCORD_WEBHOOK", "").strip()
    if not hook:
        print("No webhook set: nothing posted.")
        return 0
    repo = os.environ.get("GITHUB_REPOSITORY", "")
    name = os.environ.get("ADDON_NAME") or repo.split("/")[-1] or "Addon"
    color = int(os.environ.get("ADDON_COLOR", "3355cc"), 16)
    icon = os.environ.get("ADDON_ICON", "")
    release = "https://github.com/%s/releases/tag/%s" % (repo, tag)

    lines = open(path, encoding="utf-8").read().replace("\r\n", "\n").split("\n")
    title = "%s %s" % (name, tag)
    if lines and lines[0].startswith("# "):
        title = lines[0][2:].strip()
        lines = lines[1:]
    text = card_text(lines)
    if len(text) > LIMIT:
        cut = text.rfind("\n", 0, LIMIT)
        text = text[:cut if cut > 0 else LIMIT].rstrip() + "\n\n[Full notes](%s)" % release

    links = []
    if os.environ.get("CURSEFORGE_URL"):
        links.append("[CurseForge](%s)" % os.environ["CURSEFORGE_URL"])
    if os.environ.get("WOWI_URL"):
        links.append("[WoWInterface](%s)" % os.environ["WOWI_URL"])
    if os.environ.get("WAGO_URL"):
        links.append("[Wago](%s)" % os.environ["WAGO_URL"])
    links.append("[GitHub](%s)" % release)

    embed = {"title": title, "url": release, "description": text, "color": color,
             "fields": [{"name": "Download", "value": " · ".join(links), "inline": False}]}
    if icon:
        embed["thumbnail"] = {"url": icon}
    payload = {"username": name, "embeds": [embed], "allowed_mentions": {"parse": []}}
    if icon:
        payload["avatar_url"] = icon

    req = urllib.request.Request(hook, data=json.dumps(payload).encode("utf-8"), method="POST",
                                 headers={"Content-Type": "application/json",
                                          "User-Agent": "DukulReleaseNotes (GitHub Actions)"})
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            print("Posted %s to Discord (HTTP %d)." % (title, resp.status))
    except urllib.error.HTTPError as e:
        print("Discord said HTTP %d: %s" % (e.code, e.read().decode("utf-8", "replace")[:500]))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
