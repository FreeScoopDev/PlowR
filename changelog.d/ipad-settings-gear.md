### Fixed
- Settings can be opened on an iPad held upright. The tab bar shares the top row with a tab's buttons there, so only two of them fit and the rest move into the "…" menu; that menu lists a button by its title, and Settings, Help, and + had a picture and no title, so they were left out (on Home the menu had nothing in it and didn't open). They have titles now, and the menu shows them. Nothing changes on an iPhone or on an iPad held sideways, where every button fits.

### Internal
- `TabToolbarTests` (UI) opens Settings from every tab, upright and sideways, and on an iPad held upright opens Help from every tab and + on Clients and Schedule, from the bar or the "…" menu, whichever holds them. Search from the menu was checked by hand. The iPad test is skipped on an iPhone, which is what `scripts/test.sh --ui` uses: run it on an iPad with `PLOWR_UI_TEST_SIM`.
