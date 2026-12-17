# Changelog

Fork-only changes for the t4rra fork of OPDS Sync, starting from upstream 1.6.0.
For upstream history before 1.6.0, see
[greywolf1499/opds_plus.koplugin](https://github.com/greywolf1499/opds_plus.koplugin).

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## [Unreleased]

### Changed

- Renamed the plugin and repository from OPDS Plus to OPDS Sync.
- Download batches for sync and the queue fetch up to three books in parallel from a
  shared live queue, stage each file as `.part`, and rename it into place only on success.
- Live batch progress shows one aggregate line with completed count, total bytes and
  transfer speed, with the current book underneath. Progress state is stored under
  KOReader's data directory so it works where `/tmp` is unavailable.

## [1.7.0-t4rra.1] - 2026-11-14

First release of the t4rra fork, based on upstream 1.6.0.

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

[Unreleased]: https://github.com/t4rra/opds_sync.koplugin/compare/v1.7.0-t4rra.1...HEAD
[1.7.0-t4rra.1]: https://github.com/t4rra/opds_sync.koplugin/releases/tag/v1.7.0-t4rra.1
