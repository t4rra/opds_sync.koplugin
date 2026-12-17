# OPDS Sync

KOReader plugin for browsing and syncing from OPDS servers.

## Features

| Feature | Details |
| --- | --- |
| **Catalogs** | OPDS 1/Atom and OPDS 2.0 catalogs with covers, metadata and pagination. |
| **Cover & Metadata** | Fixed list layout displaying covers and book metadata. |
| **Downloads** | Manual single-book downloads with progress and folder/filename options. |
| **Sync** | Top-level Sync (enabled catalogs) plus per-catalog Sync and Re-sync all. |
| **Mirror sync** | Optional sync mode where books removed from catalog are removed from device. |
| **Metadata** | Saves missing catalog metadata in KOReader for downloaded books. |
| **Auth** | Per-catalog username/password and custom HTTP headers (for example Cloudflare Access). OAuth is not supported. |
| **Search tab** | OPDS Sync appears in KOReader's search tab with a catalog shortcut. |

## Install

Download `opds_sync.koplugin.zip` from the
[releases page](https://github.com/t4rra/opds_sync.koplugin/releases) and extract it into
KOReader's plugin directory (`koreader/plugins/` on Kindle, Kobo and PocketBook;
`~/.config/koreader/plugins/` on Linux, or the platform equivalent). The zip contains one
`opds_sync.koplugin` folder; keep the folder name and restart KOReader.

## Usage

Open **OPDS Sync Catalog** from KOReader's search tab or a configured gesture. Pick a
catalog, browse folders and books, and tap a book for details and download options.
Long-press a catalog to edit, delete, Sync or Re-sync all. An existing catalog can be
given custom `Name: value` headers in its edit dialog. Tick **Mirror Sync** in the edit
dialog to remove locally synced files that disappear from the catalog.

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
