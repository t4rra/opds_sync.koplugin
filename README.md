# OPDS Sync

KOReader plugin for browsing and syncing from OPDS servers. 

## Features

| Feature | Details |
| --- | --- |
| **Catalogs** | OPDS 1/2.0 catalogs with covers & metadata. |
| **Downloads** | Manual single-book downloads with progress and folder/filename options. |
| **Sync** | Downloads new books from a catalog automatically; per-catalog tracking (shared with mirror sync) lives in a manifest in the sync folder. |
| **Mirror sync** | (Optional) books removed from catalog are removed from device, unless another catalog or collection still uses the file. |
| **Collections** | (Optional) per-catalog **Create collection** toggle adds downloaded and synced books to a KOReader collection named after the catalog. |
| **Metadata** | Saves missing catalog metadata in KOReader for downloaded books. |
| **Auth** | Username/password and custom HTTP headers. |
| **Search tab** | OPDS Sync appears in KOReader's search tab with a catalog shortcut. |

## Install

I recommend using the [storefront plugin](https://github.com/ultimatejimmy/storefront.koplugin) to automatically update this plugin.

Alternatively, download `opds_sync.koplugin.zip` from the [releases page](https://github.com/t4rra/opds_sync.koplugin/releases) and extract it into KOReader's plugin directory (`koreader/plugins/` on Kindle, Kobo and PocketBook; `~/.config/koreader/plugins/` on Linux, or the platform equivalent). 

## Usage

Open **OPDS Sync** from KOReader's search tab or a configured gesture. Pick a
catalog, browse folders and books, and tap a book for details and download options.
Long-press a catalog to edit, delete, Sync or Re-sync all. An existing catalog can be
given custom `Name: value` headers in its edit dialog. Tick **Mirror sync** in the edit
dialog to remove locally synced files that disappear from the catalog. New and edited
catalogs can also tick **Create collection** to lazily create or reuse a KOReader
collection named after the catalog: existing tracked books are added on the next sync,
and manual downloads are added too while the toggle is on.

Settings live in `<KOReader data dir>/settings/opdssync.lua`. Covers and temporary
download progress files are stored under the KOReader data directory.

## Security notes

- Catalog usernames, passwords and custom headers are saved as plain text in
  `opdssync.lua`. Passwords sent over `http://` are not encrypted.
- Credentials and custom headers are scoped to the catalog's origin (scheme, host and
  port) and are not inherited by redirects or foreign links.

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
