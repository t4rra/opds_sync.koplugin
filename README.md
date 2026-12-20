# OPDS Sync

KOReader plugin for browsing and syncing from OPDS servers.

## Features

| Feature         | Details                                                                 |
| --------------- | ----------------------------------------------------------------------- |
| **Catalogs**    | OPDS v1/2.0 catalogs with covers & metadata.                            |
| **Downloads**   | Manual single-book downloads with progress and folder/filename options. |
| **Sync**        | Downloads all new books from a catalog automatically.                   |
| **Mirror sync** | (Optional) books removed from catalog are removed from device.          |
| **Metadata**    | Saves missing catalog metadata in KOReader for downloaded books.        |

## Install

Search for and install this plugin via [storefront](https://github.com/ultimatejimmy/storefront.koplugin) to automatically keep it updated.

Alternatively:

1. Download `opds_sync.koplugin.zip` from the [releases page](https://github.com/t4rra/opds_sync.koplugin/releases)
2. Extract the folder into KOReader's plugin directory

## Usage

### Setup

1. From KOReader's search tab, open `OPDS Sync` > `Browse Catalogs`
2. Under the top-left menu, set your sync folder with `Set sync folder`
3. Add your server with `Add OPDS catalog`.
   - To download new books on sync, select `Sync catalog`.
   - To automatically delete books removed from the catalog, select `Mirror sync`.
   - To create a collection for this catalog, select `Create collection`.

### Sync

Search tab > `OPDS Sync` > `Sync` to sync all synced catalogs.

To sync an individual catalog:

1. Open Search tab > `OPDS Sync` > `Browse Catalogs`
2. Long-press on the catalog > `Sync`

> [!TIP]
> To re-download everything in a collection, use the `Re-sync all` function

## Security

- Usernames/passwords/custom headers are saved as plain text. Passwords sent over `http` are not encrypted.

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

## Credits

Based off the [opds-plus](https://github.com/greywolf1499/opds_plus.koplugin) plugin.
