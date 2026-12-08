# The perf lane's pages

Real pages, frozen: each saved once by `node tests/pages/save.mjs` with its
stylesheets (and their `@import`s), images and fonts, their links rewritten
to local files (`files/`), scripts, iframes, objects, event handlers,
`srcset` and `<source>` dropped. helder and Chromium load the same bytes,
offline, every run (tests/perf). Each folder's `page.json` has the page's
URL, the date it was saved and each local file's source URL; a file that
could not be fetched keeps its URL and is loaded by neither.

**Third-party content, kept here for local measurement only**, under its
own licence:

| page | source | licence |
| --- | --- | --- |
| html-spec | https://html.spec.whatwg.org/ (one page, 16 MB: kept in `bin/pages`, saved the first time it is missing) | CC BY 4.0, WHATWG |
| kitesurfing | https://en.wikipedia.org/wiki/Kitesurfing | CC BY-SA 4.0, Wikipedia's authors; images their own (Wikimedia Commons) |
| united-states | https://en.wikipedia.org/wiki/United_States (long, many images) | CC BY-SA 4.0; images their own |
| ar-main | https://ar.wikipedia.org/wiki/الصفحة_الرئيسية (right to left) | CC BY-SA 4.0; images their own |
| zen-221 | https://www.csszengarden.com/221/ | CC BY-NC-SA 3.0, CSS Zen Garden (Dave Shea) and the design's author |
| zen-214 | https://www.csszengarden.com/214/ (images, Google Fonts) | CC BY-NC-SA 3.0; fonts SIL OFL |
| hacker-news | https://news.ycombinator.com/ | Y Combinator's; titles their posters' |
| mdn-grid | https://developer.mozilla.org/en-US/docs/Web/CSS/Reference/Properties/grid-template-columns | CC BY-SA 2.5, MDN's contributors; code CC0 |
| codeurs | https://codeurs.be/ | Codeurs' |
| rows | made by save.mjs: 1,000 rows, `:hover` styles, a search field, a sticky header and sidebar | MIT |

Saved on 2026-12-01. `node tests/pages/save.mjs <name>` saves one again
(its numbers then move: say so in the push that does it).
