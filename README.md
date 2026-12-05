# org-hedgedoc

[![CI](https://github.com/dev-hartmann/org-hedgedoc/actions/workflows/ci.yml/badge.svg)](https://github.com/dev-hartmann/org-hedgedoc/actions/workflows/ci.yml)

Publish Org files to [HedgeDoc](https://hedgedoc.org) from Emacs.

`M-x org-hedgedoc-publish` exports the current Org buffer to GitHub Flavored
Markdown and creates a new note from it on your HedgeDoc instance. The note's
URL is copied to the kill ring and opened in your browser.

- Publishes the whole buffer, or just the subtree at point (`C-u`).
- Uses the Org `#+TITLE` (or the subtree's heading) as the note title.
- Uploads linked local images to HedgeDoc, so they show up in the note.
- Remembers each note's URL in the Org file, so you can find and reopen it.
- Sensible export defaults for HedgeDoc (no table of contents, no accidental
  subscripts), which your file's `#+OPTIONS` can override.
- No external tools: it uses Emacs's built-in `url.el`, not curl.
- Clear errors for HTTP failures, timeouts and servers that don't allow
  anonymous notes.

## Requirements

- Emacs 27.2 or newer
- Org 9.4 or newer (bundled with Emacs 27.2+)
- [ox-gfm](https://github.com/larstvei/ox-gfm)
- A HedgeDoc 1.x instance that allows anonymous note creation
  (`CMD_ALLOW_ANONYMOUS=true`, the default)

## Installation

All methods need `ox-gfm`; package.el and straight.el install it for you.

### package-vc (Emacs 29+)

```elisp
(package-vc-install "https://github.com/dev-hartmann/org-hedgedoc")
```

Or with `use-package` on Emacs 30+:

```elisp
(use-package org-hedgedoc
  :vc (:url "https://github.com/dev-hartmann/org-hedgedoc" :rev :newest)
  :commands (org-hedgedoc-publish)
  :custom
  (org-hedgedoc-base-url "https://hedgedoc.example.com"))
```

### straight.el

```elisp
(use-package org-hedgedoc
  :straight (org-hedgedoc :host github :repo "dev-hartmann/org-hedgedoc")
  :commands (org-hedgedoc-publish)
  :custom
  (org-hedgedoc-base-url "https://hedgedoc.example.com"))
```

### straight.el / use-package, from a local checkout

```elisp
(use-package ox-gfm
  :after org)

(use-package org-hedgedoc
  :straight (org-hedgedoc :type nil
                          :local-repo "~/projects/org-hedgedoc")
  :after (org ox-gfm)
  :commands (org-hedgedoc-publish)
  :custom
  (org-hedgedoc-base-url "http://localhost:3000"))
```

After pulling changes, run `M-x straight-rebuild-package RET org-hedgedoc`.

### Manually

Install `ox-gfm`, put `org-hedgedoc.el` on your `load-path`, and add:

```elisp
(require 'org-hedgedoc)
(setq org-hedgedoc-base-url "https://hedgedoc.example.com")
```

## Usage

| Command                          | What it does                                      |
|----------------------------------|---------------------------------------------------|
| `M-x org-hedgedoc-publish`       | Publish the whole buffer as a new note.           |
| `C-u M-x org-hedgedoc-publish`   | Publish only the subtree at point.                |
| `M-x org-hedgedoc-browse`        | Open the buffer's published note.                 |
| `C-u M-x org-hedgedoc-browse`    | Open the published note of the subtree at point.  |

Bind them to keys if you use them often:

```elisp
(with-eval-after-load 'org
  (define-key org-mode-map (kbd "C-c h p") #'org-hedgedoc-publish)
  (define-key org-mode-map (kbd "C-c h o") #'org-hedgedoc-browse))
```

### Note title

- **Whole buffer:** the `#+TITLE` keyword. Without one, HedgeDoc uses the first
  heading.
- **Subtree:** the subtree's heading, without TODO keyword, priority or tags.

The title is sent as YAML front matter (`title: "..."`), which HedgeDoc reads as
the note title.

### Saved note URL

After publishing, the note's URL is written into the Org buffer:

```org
#+TITLE: Meeting notes
#+HEDGEDOC_URL: https://hedgedoc.example.com/Xa8b0wRSTi2c6kMRPpVqEw

* Agenda
:PROPERTIES:
:HEDGEDOC_URL: https://hedgedoc.example.com/q2L1c0QmT3uKt7fyz9u1Ew
:END:
```

- Publishing the whole buffer sets the `#+HEDGEDOC_URL` keyword, added below the
  other keywords at the top of the file.
- Publishing a subtree sets that heading's `HEDGEDOC_URL` property.
- The buffer is changed but not saved; save it as usual to keep the URL.
- Neither the keyword nor the property appears in the published note.
- `org-hedgedoc-browse` opens the saved note.

HedgeDoc can't update notes, so publishing again creates a new note. The saved
URL is replaced, and the message names the previous note, for example
`Published to …/new-id (copied to kill ring); previous version: …/old-id`.

Turn this off with `(setq org-hedgedoc-save-url nil)`.

### Images

Local images linked from the document are uploaded to HedgeDoc before the note
is created, and the note links to the uploaded copies:

```org
[[file:diagram.png]]                  inline image
[[./screenshots/login.png]]           relative paths work
[[file:diagram.png][The diagram]]     a link to the image
```

- Supported types: PNG, JPEG, GIF, SVG, BMP, TIFF, WebP and AVIF (the server
  may accept fewer).
- Each file is uploaded once, even if it is linked several times.
- Relative paths are resolved against the Org file's directory.
- Images in `:noexport:` or commented-out sections are not uploaded.
- Links to missing files, remote files and online images are left as they are.
- If an upload fails, no note is created, and the error names the image.

Turn this off with `(setq org-hedgedoc-upload-images nil)`.

## Configuration

| Variable                          | Default                   | Meaning                                         |
|-----------------------------------|---------------------------|-------------------------------------------------|
| `org-hedgedoc-base-url`           | `"http://localhost:3000"` | Base URL of the HedgeDoc instance.              |
| `org-hedgedoc-open-after-publish` | `t`                       | Open the new note in a browser after publishing.|
| `org-hedgedoc-timeout`            | `30`                      | Seconds to wait for each request; `nil` waits forever. |
| `org-hedgedoc-upload-images`      | `t`                       | Upload linked local images.                     |
| `org-hedgedoc-save-url`           | `t`                       | Save the note URL in the Org buffer.            |
| `org-hedgedoc-export-options`     | `"toc:nil ^:{}"`          | Default export options (see below).             |

### Export options

The Markdown comes from ox-gfm, so the usual Org export options apply.
`org-hedgedoc-export-options` sets defaults for HedgeDoc, written like an
`#+OPTIONS` line:

- `toc:nil` leaves out the table of contents (HedgeDoc has its own `[TOC]`).
- `^:{}` stops `snake_case` from turning into subscripts; `a_{b}` still works.

Your file's `#+OPTIONS` lines, and a subtree's `EXPORT_OPTIONS` property, take
precedence. For example, `#+OPTIONS: toc:t` brings the table of contents back
for that file. To add more defaults, extend the string:

```elisp
(setq org-hedgedoc-export-options "toc:nil ^:{} H:4 todo:nil tags:nil")
```

- `H:4` exports four heading levels as headings instead of list items.
- `todo:nil tags:nil` leave out TODO keywords and tags.

Set it to `nil` to use Org's own defaults.

## Limitations

- **Every publish creates a new note.** HedgeDoc 1.x has no API to update an
  existing note; the saved URL always points to the latest one.
- **Only images are uploaded.** Links to other local files, such as PDFs,
  still point to a path on your disk.
- **Every publish uploads its images again**, creating new copies on the
  server.
- **Anonymous note creation must be allowed.** If the server requires a login,
  HedgeDoc redirects to its start page and org-hedgedoc reports
  "does the server allow anonymous notes?".
- Some Org constructs have no Markdown equivalent and are exported as HTML
  (center and verse blocks, footnotes) or as plain text (TODO keywords, tags).

## How it works

First, each local image is POSTed to `<base-url>/uploadimage` as
`multipart/form-data`; HedgeDoc answers with JSON like
`{"link": "<base-url>/uploads/<id>.png"}`. During export, image links carry
placeholders, which are then replaced with these links.

Then `org-hedgedoc-publish` POSTs the Markdown to `<base-url>/new` with
`Content-Type: text/markdown; charset=utf-8`. HedgeDoc answers with a
`302 Found` to the new note. `url.el` follows the redirect, and its final
address is the note URL. A redirect to the start page (`/`) means the note
was not created.

## Local HedgeDoc for testing

The repository includes a `docker-compose.yaml` with HedgeDoc 1.10 and Postgres:

```sh
docker compose up -d        # HedgeDoc on http://localhost:3000
docker compose down         # stop it (data stays in Docker volumes)
```

The database password defaults to `password`. To change it, put
`POSTGRES_PASSWORD=...` in a `.env` file next to `docker-compose.yaml` before the
first start. This setup is meant for local use, not for hosting.

## Development

```sh
make test               # unit + integration tests (no network or Docker needed)
make test-unit          # unit tests only
make test-integration   # full publish flow against a mock HTTP server in Emacs
make test-live          # against a real HedgeDoc (default http://localhost:3000)
make compile            # byte-compile, warnings are errors
make lint               # package-lint and checkdoc
make clean              # remove .deps/ and compiled files
```

On first run, the test helper installs `ox-gfm` (and `package-lint` for
`make lint`) from MELPA into `.deps/`. To use packages you already have
instead, pass their directories:

```sh
make test EXTRA_LOAD_PATH="-L ~/.emacs.d/straight/build/ox-gfm"
```

`make test-live` creates real notes on the target server. Point it elsewhere
with `ORG_HEDGEDOC_LIVE_URL=https://hedgedoc.example.com make test-live`.

GitHub Actions (`.github/workflows/ci.yml`) runs `make compile test` on
Emacs 27.2, 28.2, 29.4, 30.2 and 31.1 (plus a development snapshot that is
allowed to fail), `make lint`, and `make test-live` against HedgeDoc started
from `docker-compose.yaml`.

`test.org` is a manual test document covering most Org constructs; publish it
and check the result in HedgeDoc.

## License

Copyright (C) 2026 Ben Hartmann

GPL-3.0-or-later. See [LICENSE](LICENSE).
