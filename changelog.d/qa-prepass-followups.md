### Fixed
- PlowR no longer freezes when you hold on text in an invoice to select it and
  then tap Mark Sent, or do anything else that redraws the invoice. The new
  page was put in place while the screen was still updating, which made it
  update again without end; it now goes in just after.

### Internal
- QA pre-pass: a new check, `invoice-page`, sends an invoice and records its
  payment from the invoice's own page. Until now only the row's menu in
  Documents was pressed, so those buttons were worked by hand before every
  release. The checks wait for the page's PDF to be ready instead of sleeping.
- The pre-pass keeps its newest 3 run folders and deletes older ones, which
  used to pile up at about 30 MB each. It touches only folders it named
  itself; renaming one keeps it. `scripts/qa_prepass.sh --prune` does only that.
- Help screenshots: the spreadsheet import's preview and "Notify Next Client?"
  are now taken by the script, leaving one by hand (Apple's Messages sheet).
  Two Debug-only launch arguments make that possible; a release build has
  neither. Both images are retaken: the old ones showed wording the app has
  since changed.
