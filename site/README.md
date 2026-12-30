# The Wolfmux website

The public site at <https://ammarfarooqi.github.io/wolfmux/>. It is built from this
directory and served by GitHub Pages from the `gh-pages` branch.

## Publish

```bash
site/deploy/publish.sh    # from a clean checkout of main
```

The publish script runs the tests, builds, and replaces the `gh-pages` branch
with the result. From the repository root, build the same output locally with
`bash site/deploy/build-release.sh`. This uses the Git tag named by
`site/RELEASED_VERSION` for reference docs and diagrams. The wiki and release
notes come from the checkout. To serve the built output on an available
localhost port, run `PORT=0 node site/preview.mjs`.

The optional `deploy/pages.workflow.yml` template uses the checkout's reference
docs. Its first lines say how to turn it on.

| Part | Where it comes from |
|------|---------------------|
| Home page | `pages/home.mjs` |
| Wiki (`/wiki/`) | one Markdown file per page in `wiki/` |
| Reference (`/docs/`) | the repository's own `docs/*.md`, `docs/adr/*.md` and the two files in `config/wolfmux/`, rendered as they are; the list is in `config.mjs` |
| Version in the header | `site/RELEASED_VERSION` |

After publishing a stable Wolfmux release on GitHub, refresh the recorded
version from the repository root and commit the resulting file.

```bash
node site/deploy/sync-released-version.mjs
```

When the release has a new Wolfmux Map disk image, also set its version and
SHA-256 in `site/map-download.json`. The build makes `/download/` and
`/download/version.txt` from it; the app reads that file for **Check for Updates**.

Both publish paths run this script with `--check`. The check reads GitHub's
latest published stable release and fails if GitHub cannot supply it or the
recorded version differs. Normal builds and tests run offline.

## Work on it

```bash
cd site
npm ci
npm test          # content, links, layout, screenshot guard and size budgets
npm run preview   # builds, then serves http://127.0.0.1:4173/wolfmux/
```

The build fails when a link inside the site leads nowhere, and warns about an anchor
that no heading has.

## Prepare a release

Once the release version and date are set, fill them into the release notes in
one command from the repository root. Pass the tag and the date in ISO format.

    node site/deploy/finalize-release-notes.mjs vMAJOR.MINOR.PATCH YYYY-MM-DD

Commit the updated notes. Both publish paths check the built site before
publishing and reject the placeholders or a **DRAFT** marker. Use
`<!-- DRAFT reason -->` for copy that still needs to be cleared for release.

Set the release features in `features.mjs`. Turning off the Map also removes
the screen and question flow. Typing requires the live screen. Settings only
appears with the Mac app and replaces its screenshot.

After `npm ci` in `site/`, run `node site/deploy/prepare-screenshots.mjs <source-folder>`
from the repository root. It reads the five PNG captures listed below, keeps their
original names in `site/screenshots/`, and writes 1× and 2× AVIF and WebP variants.
The website build copies only the variants for visible slots. Run
`node deploy/check-screenshots.mjs` from `site/` for a dry check of the source captures.
The `screenshotSizes` object in `lib/screenshots.mjs` sets the required pixel
dimensions for both the check and the page. If the final phone captures use
different dimensions, update the `phone` entry there.

| View | Desktop | Phone |
| --- | --- | --- |
| Live screen | `agent.png` | `agent-phone.png` |
| Team map | `overview.png` | `overview-phone.png` |
| Mac app | `mac-app.png` | Uses desktop |
| Settings | `settings.png` | Uses desktop |

Check the alt text in `lib/screenshots.mjs` against the final captures.
For a private preview only, run `WOLFMUX_ROUGH_DIR=/path/to/rough npm run preview`.
This uses `agent-light.png` and `overview-light.png` when the corresponding
desktop files are absent. Never commit rough pictures. Unset the variable and
rebuild to clear preview files from `dist/`. Publishing checks for the variable
and for missing or invalid final files before building.

Replace the draft in `release-notes.md` and set `draft: false` when approved.
Until then, `/release-notes/` is available for review with no incoming links,
a noindex directive and no sitemap entry. The release link goes to GitHub.

## Add a wiki page

Create `wiki/<slug>.md`:

```markdown
---
title: At most 60 characters
description: One sentence of 140 to 160 characters; it is the search result text.
order: 55
---

An opening paragraph, then sections from `##` down. No `#` heading: the title is it.
```

Link to other pages with a root-absolute path that ends in a slash (`/wiki/faq/`,
`/docs/usage/`). `order` places the page in the lists.

## What is here for search engines

A title, description and canonical address per page, Open Graph tags, structured data
(`SoftwareApplication`, `TechArticle`, `BreadcrumbList`, and `FAQPage` on the FAQ),
`sitemap.xml`, and pages that are plain HTML with one stylesheet and one small script.
`robots.txt` only takes effect at the root of a host, so on `github.io/wolfmux/` it is
ignored; it is there for a custom domain. Submit `sitemap.xml` in Google Search Console.

A file in `static/` is served from the site root as it is. `google25b54b7a3601b52c.html`
there proves ownership to Google Search Console; removing it ends the verification.

The social image `assets/img/og.png` is the social preview picture, 1280x640. It is not made
from `docs/diagrams/hero.svg`; to change it, replace the file and keep it at 1280x640.

Moving to a custom domain: set `SITE_ORIGIN` and `SITE_BASE=""` for the build in the
workflow, and add a `CNAME` file to `dist`.
