# Cloud environment scripts

`docs-and-visuals-setup.sh` is the setup script for a claude.ai cloud environment named Docs & Visuals. Paste it into the environment's Setup script box (Settings, Cloud environments). It runs once as root on Ubuntu 24.04, before Claude Code starts, and holds no secret.

## What it installs

- General Sans from Fontshare, into the system font folder.
- python-pptx.
- ONLYOFFICE Document Builder v10.0.0 from its GitHub release archive, checked against a pinned sha256, as `docbuilder` in `/usr/local/bin`. Every render carries an "Unregistered Version" watermark.
- poppler-utils, so `pdftoppm` turns a saved PDF into one PNG per slide.
- A headless browser: the Chrome for Testing that cloud sessions already ship, or a download of it if none is found.
- The diagram skill's renderer: `rsvg-convert` from librsvg, installed with the apt package `librsvg2-bin`.

## Environment settings

Set network access to "Limited" with package managers allowed. Add these domains:

- `api.fontshare.com`
- `cdn.fontshare.com`
- `notes.runeknowledge.de`, for the vault connector.

The GitHub release hosts, npm, PyPI and Google storage are already on the default allowlist.

## Behavior

The script checks for each result before it installs, so a second run takes seconds. It exits zero even when one step fails and logs which one. A fresh run took under a minute in a plain Ubuntu 24.04 container, well inside the five minutes after which cloud environments are not cached.

## Render a slide deck to PNG

Write a `.docbuilder` script that ends with `builder.SaveFile("pdf", "/tmp/out.pdf")`, run `docbuilder script.docbuilder`, then `pdftoppm -png -r 100 /tmp/out.pdf /tmp/slide`. The line `license is invalid` in the output is expected.
