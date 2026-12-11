# Third-party components

The exact npm resolution is kept in `package-lock.json`; `npm ci` installs that graph. The app bundle includes available upstream license texts next to the web resources under `Licenses/`. System frameworks and fonts are provided by macOS and are not redistributed.

| Component | Version | License / basis |
|---|---|---|
| `@codemirror/view`, `@codemirror/state` | 6.44.3, 6.7.6 | MIT, upstream package notices |
| `@codemirror/language`, `@codemirror/lang-markdown`, `@codemirror/language-data` | 6.13.1, 6.5.3, 6.5.2 | MIT, upstream package notices; language code is loaded on demand |
| `@codemirror/commands`, `@codemirror/search` | 6.11.2, 6.7.3 | MIT, upstream package notices |
| `@lezer/markdown`, `@lezer/highlight` | 1.8.3, 1.2.5 | MIT, upstream package notices |
| `@replit/codemirror-minimap` | 0.5.2 | npm metadata: MIT, author Brady Madden <brady@repl.it>, Replit; upstream repository contains no LICENSE file. Used with local geometry/rendering adjustments. |
| `yaml` | 2.9.1 | ISC, upstream package notice |
| `esbuild` (build only) | 0.28.2 | MIT, upstream package notice |

`@atomic-editor/editor` is evaluated in preflight, not distributed with Aluminum.
