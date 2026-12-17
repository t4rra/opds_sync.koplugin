# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

First release of OPDS Sync v2. Massive codebase/doc cleanup, and removing features 

### Changed

- Renamed the plugin and repository from OPDS Plus to OPDS Sync.
- Parallel/round-robin downloading system to increase download speed.
	- Improved download progress indicator to reflect parallel downloads.
- Massive codebase + test suite + docs reduction.

### Removed

- Removed page streaming, in-app updates, authentication document discovery, search and facets, default catalogs, appearance settings, the manual download queue and global sync shortcuts.
- Removed sync size, file type and server filename options; per-catalog Sync new, Re-sync all and Mirror Sync remain.

### Fixed

- Live indicator on Android systems now update as normal.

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
