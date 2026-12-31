# Kindle plugins

Update files for a small set of KOReader plugins. The updater plugin reads
this page by itself, so there is nothing to download here by hand.

- `testing.txt`: the version being tried out
- `stable.txt`: the version everyone gets
- `zips/`: the plugins, as source code
- `src/`: the source of the updater, Reading insights, WPM Tracker and Sleep screen clock, for working on them. Shelfmark's is in the `shelfmark` repository

The updater only updates plugins you already have. To add or remove some, open
**Plugin updates → Choose plugins** in KOReader.

Each update is signed, and the updater refuses anything that isn't.

The zips include a modified copy of
[Reading Insights](https://github.com/peterboda236/readinginsights.koplugin)
(GPL-3.0; its license is inside).

## Tests

`luajit tests/run.lua` checks the updater, the published update files, WPM Tracker,
Reading insights and the sleep screen clock on a computer, without KOReader. It
needs LuaJIT (`brew install luajit` or `apt install luajit`) and `unzip`.
Run it before publishing an update.
