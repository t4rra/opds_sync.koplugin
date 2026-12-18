# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

OPDS Sync v2. Big codebase/doc cleanup + removing unnecessary features.

### Added

- Per-catalog **Create collection** toggle that lazily creates/reuses a KOReader collection named after the catalog for synced and manually downloaded books (backfilled on next sync).

### Changed

- Renamed the plugin/repo from OPDS Sync.
- Parallel/round-robin downloading system to increase download speed.
	- Improved download progress indicator to reflect parallel downloads.
- Massive codebase + test suite + docs reduction.
- Unified per-catalog book tracking for regular and mirror sync.

### Removed

- Removed page streaming, in-app updates, authentication document discovery, search and facets, default catalogs, appearance settings and the manual download queue.
- Removed sync size, file type and server filename options

### Fixed

- Mirror removal keeps a file still used by another catalog/collection and only removes the book from that catalog's collection.
- Live indicator on Android systems now update as expected.

## [1.7.0-t4rra.1] - 2026-11-14

First release of the t4rra fork of [opds-plus](https://github.com/greywolf1499/opds_plus.koplugin) based on upstream 1.6.0.

### Added

- **Mirror Sync**: per-catalog option to delete locally downloaded files that disappear
  from the server catalog, using a `.opds_sync_mirror.lua` manifest in the sync folder.
  Only tracked files inside the sync folder are removed; empty or unreadable feeds and
  symlinks are handled safely.
- **Catalog metadata with downloads**: save catalog title, authors, series, series index,
  language and description as KOReader custom metadata for downloaded books, filling only
  missing fields. Downloading also invalidates the stale book-information cache entry so
  the saved metadata appears on the next view.
- **Live download progress and sync summary**: show progress during downloads and present
  sync results in one compact summary dialog, with truncated notice titles.
- **Search-tab menu and sync shortcut**: the main menu entry now appears in the search
  tab, alongside a shortcut to sync all catalogs.

### Changed

- **Sync queue cleanup**: remove entries for catalogs no longer marked for sync, drop
  duplicate queue entries keeping the newest, and forget mirror manifests for catalogs
  with Mirror Sync disabled while leaving their files untouched.
- **Documentation and versioning**: fork-specific README and changelog, fork version
  numbering, and release metadata updates.

[Unreleased]: https://github.com/t4rra/opds_sync.koplugin/compare/v2.0.0...HEAD
[2.0.0]: https://github.com/t4rra/opds_sync.koplugin/releases/tag/v2.0.0
[1.7.0-t4rra.1]: https://github.com/t4rra/opds_sync.koplugin/releases/tag/v1.7.0-t4rra.1
