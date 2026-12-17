# OPDS Sync

KOReader plugin for browsing OPDS 1/Atom and OPDS 2.0 catalogs, including Kavita and
Komga libraries. Supports covers, list/grid views, search, downloads, queues and catalog
sync.

This is the `t4rra` fork of
[greywolf1499/opds_plus.koplugin](https://github.com/greywolf1499/opds_plus.koplugin),
based on upstream 1.6.0.

## Features

- **Browse**: automatic format detection, shelves, groups, facets, pagination and
  OpenSearch.
- **Views**: list and grid layouts with cover size, columns, border and font options.
- **Covers**: disk-backed cache with configurable size/TTL, parallel loading,
  navigation-entry thumbnails and optional neighbor prefetch.
- **Book info**: cover preview, author, series, publisher, date, language, formats,
  description and download/stream actions.
- **Downloads and sync**: per-catalog sync/force options, sync folder, download limit,
  filetype filter and end-of-sync summary. Sync and queue downloads run up to three
  background workers with aggregate progress; files are staged as `.part` and renamed
  when complete.
- **Mirror sync**: optional per-catalog removal of local files whose catalog entries
  disappear. Only files tracked in the sync folder's `.opds_sync_mirror.lua` manifest
  are touched, and an empty or unreadable feed deletes nothing.
- **Metadata**: catalog options and series details are saved as KOReader custom metadata
  for downloaded books, filling missing fields only. Stale book-information cache entries
  are invalidated after download.
- **Streaming**: page streaming for Kavita and Komga with local resume positions and
  opt-in two-way progress sync per catalog.
- **Auth**: per-catalog username/password, custom HTTP headers (for example Cloudflare
  Access) and authentication document discovery. OAuth is not supported.
- **Updates**: weekly update checks with release notes, rollback and checksum/size
  verification. Checks never enable Wi-Fi or install without confirmation.
- **Default catalogs**: Project Gutenberg, Standard Ebooks, ManyBooks, Internet Archive,
  textos.info and Gallica.
- **Search tab**: OPDS Sync appears in KOReader's search tab with a sync-all shortcut and
  existing gesture actions.
- Requires KOReader v2025.10 or newer.

## Install and update

Download `opds_sync.koplugin.zip` from the
[releases page](https://github.com/t4rra/opds_sync.koplugin/releases) and extract it into
KOReader's plugin directory (`koreader/plugins/` on Kindle, Kobo and PocketBook;
`~/.config/koreader/plugins/` on Linux, or the platform equivalent). The zip contains one
`opds_sync.koplugin` folder; keep the folder name and restart KOReader.

In KOReader, open **OPDS Sync Catalog → Settings → Updates** and tap **Check for
updates**. From upstream 1.4.0 onward, updates install themselves and can be rolled back.
A linked directory or `.git` checkout is treated as a development install: update it with
`git pull` or enable the development-install option in settings.

## Usage

Open **OPDS Sync Catalog** from KOReader's search tab or a configured gesture. Pick a
catalog, browse folders and books, and tap a book for details and download options.
Long-press a catalog to edit, delete, sync or force-sync it. An existing catalog can be
opened as a subcatalog or given custom `Name: value` headers in its edit dialog.

Settings live in `<KOReader data dir>/settings/opdssync.lua`. Covers and temporary
download progress files are stored under the KOReader data directory.

## Security notes

- Catalog usernames, passwords, Kavita API keys in addresses and custom headers are saved
  as plain text in `opdssync.lua`. Passwords sent over `http://` are not encrypted.
- Credentials and custom headers are scoped to the catalog's origin (scheme, host and
  port) and are not inherited by redirects or foreign links. Authentication-document
  discovery is anonymous over same-origin HTTPS without catalog credentials or headers.
- Update checks contact GitHub (`api.github.com`) with the plugin version in `User-Agent`.
  Downloads come from this repository's GitHub releases over HTTPS and must match
  GitHub's published size, SHA-256 checksum and archive/version validation. The installed
  copy is not modified if an update fails.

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
`CHANGELOG.md`; development directories such as `spec` and `scripts` are excluded. CI
lints, runs the specs, builds the archive and runs the specs against the packaged copy.

## Credits and license

Thanks to the KOReader developers, the original OPDS plugin authors and greywolf1499 for
the upstream OPDS Plus project. Built for [KOReader](https://github.com/koreader/koreader).

Licensed under the GNU Affero General Public License v3.0 (AGPL-3.0), the same license as
KOReader. See [LICENSE](LICENSE) and [CHANGELOG.md](CHANGELOG.md).
