# OPDS Plus

OPDS Plus is a KOReader plugin that browses OPDS catalogs with book covers, list and grid
views, search, downloads, queueing and catalog sync. It supports both Atom (OPDS 1) and
JSON (OPDS 2.0) feeds, plus Kavita and Komga libraries.

This is the `t4rra` fork of
[greywolf1499/opds_plus.koplugin](https://github.com/greywolf1499/opds_plus.koplugin),
starting from upstream 1.6.0.

## Fork highlights

- **Mirror sync**: a per-catalog option that removes locally downloaded files when their
  catalog entries disappear on the server. Only files tracked in the sync folder's
  `.opds_plus_mirror.lua` manifest are touched; an empty or unreadable feed deletes nothing.
- **Parallel downloads and live progress**: sync batches and queue downloads use up to
  three background workers with aggregate progress (`done of total · MB downloaded · speed`).
  Files are staged as `.part` and renamed only when complete.
- **Catalog metadata with downloads**: options and series details from the catalog are saved
  as KOReader custom metadata for downloaded books, filling only missing fields. Stale
  book-information cache entries are invalidated after download.
- **Search-tab menu**: the OPDS Plus entry lives in KOReader's search tab, with a sync-all
  shortcut and the existing gesture actions.

## Features

- Browse OPDS 1/Atom and OPDS 2.0 catalogs with automatic format detection, shelves,
  groups, facets, pagination and OpenSearch.
- List and grid views with cover size, grid columns, border and font customization.
- Disk-backed cover cache, configurable cache size/TTL, optional large-cover preference,
  parallel cover loading, navigation-entry thumbnails and optional neighbor prefetch.
- Book info dialog with cover preview, author, series, publisher, date, language, formats,
  description and download/stream actions.
- Synchronization with per-catalog sync/force options, sync folder, maximum download count,
  filetype filtering, optional mirror sync and an end-of-sync summary.
- Page streaming for Kavita and Komga with local resume positions and opt-in two-way
  progress synchronization on per-catalog consent.
- Per-catalog username/password, custom HTTP headers (for example Cloudflare Access
  gateways) and authentication document discovery. OAuth login is not supported.
- Built-in update checker with weekly checks, release notes, rollback and checksum/size
  verification. Automatic checks never enable Wi-Fi or install without confirmation.
- Default catalogs include Project Gutenberg, Standard Ebooks, ManyBooks, Internet Archive,
  textos.info and Gallica.
- Requires KOReader v2025.10 or newer.

## Install and update

Download `opds_plus.koplugin.zip` from the
[releases page](https://github.com/t4rra/opds_plus.koplugin/releases) and extract it into
KOReader's plugin directory, for example `koreader/plugins/` on Kindle, Kobo and
PocketBook, `~/.config/koreader/plugins/` on Linux, or the platform equivalent. The zip
contains one `opds_plus.koplugin` folder; keep that folder name intact and restart
KOReader.

To update from inside KOReader, open **OPDS Plus Catalog → Settings → Updates** and tap
**Check for updates**. From upstream 1.4.0 onward, updates install themselves and can be
rolled back. A linked directory or `.git` checkout is treated as a development install:
update it with `git pull` or enable the development-install option in settings.

## Quick usage

Open **OPDS Plus Catalog** from KOReader's search tab (or a configured gesture). Pick a
catalog, browse folders/books, and tap a book for details and download choices. Long-press
a catalog to edit, delete, sync or force-sync it. Settings cover default catalog, cover
size/cache, view layout, fonts, text size, sync folder and filetypes, and updates. An
existing catalog can be opened as a subcatalog or have custom `Name: value` headers added
in its edit dialog.

Settings live in `<KOReader data dir>/settings/opdsplus.lua`; cached covers and temporary
download progress files live under the KOReader data directory.

## Security notes

- Catalog usernames, passwords, Kavita API keys in addresses and custom headers are saved
  as plain text in `opdsplus.lua`. Treat that file like a password; passwords sent over
  `http://` are not encrypted.
- Credentials and custom headers are scoped to the catalog's origin (scheme, host and
  port) and are not inherited by redirects or foreign links. Linked authentication-document
  discovery is anonymous over same-origin HTTPS without catalog credentials or headers.
- Update checks contact GitHub (`api.github.com`) with the plugin version in `User-Agent`.
  Downloads must come from this repository's GitHub releases over verified HTTPS, match
  GitHub's published size and SHA-256 checksum, pass archive/version validation, and are
  swapped in without modifying the installed copy on failure.

## Development

The plugin runs under LuaJIT inside KOReader. Tests use Busted and a project-local LuaJIT
toolchain; no KOReader install is required for the default suite.

```bash
scripts/setup_test_env.sh                 # build .lua_env with busted and tools
scripts/test.sh                           # run specs from .busted
luacheck . --config .luacheckrc           # static checks
python3 -m unittest discover -s scripts   # release-build script tests
python3 scripts/build_release.py --tag vX.Y.Z   # build dist/ zip and checksum
```

The release archive ships only runtime plugin files plus `LICENSE`, `README.md` and
`CHANGELOG.md`; development directories such as `spec` and `scripts` are excluded.
CI lints, runs the specs, builds the archive and runs the specs against the packaged copy.

## Credits and license

Thanks to the KOReader developers, the original OPDS plugin authors and greywolf1499 for
the upstream OPDS Plus project. Built for [KOReader](https://github.com/koreader/koreader).

Licensed under the GNU Affero General Public License v3.0 (AGPL-3.0), the same license as
KOReader. See [LICENSE](LICENSE) and [CHANGELOG.md](CHANGELOG.md).
