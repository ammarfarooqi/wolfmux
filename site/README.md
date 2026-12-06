# The Wolfmux website

The public site at <https://ammarfarooqi.github.io/wolfmux/>. It is built from this
directory and published by `.github/workflows/pages.yml` on every push to `main` that
touches the site or the docs.

| Part | Where it comes from |
|------|---------------------|
| Home page | `pages/home.mjs` |
| Wiki (`/wiki/`) | one Markdown file per page in `wiki/` |
| Reference (`/docs/`) | the repository's own `docs/*.md`, `docs/adr/*.md` and the two files in `config/wolfmux/`, rendered as they are; the list is in `config.mjs` |
| Version in the header | `WOLFMUX_VERSION` in `config/wolfmux/lib/common.sh` |

## Work on it

```bash
cd site
npm ci
npm test          # the Markdown and link helpers
npm run preview   # builds, then serves http://127.0.0.1:4173/wolfmux/
```

The build fails when a link inside the site leads nowhere, and warns about an anchor
that no heading has.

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

The social image `assets/img/og.png` is a 1280x640 picture of `docs/diagrams/hero.svg`.
Make it again after the hero changes (any browser's screenshot of the SVG at that size).

Moving to a custom domain: set `SITE_ORIGIN` and `SITE_BASE=""` for the build in the
workflow, and add a `CNAME` file to `dist`.
