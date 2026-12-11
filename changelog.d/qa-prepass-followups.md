### Fixed
- PlowR no longer freezes on an invoice's page when text in its PDF is
  selected and the PDF then changes, as with Mark Sent. The new PDF was put
  in place during a screen update, which made the screen update again without
  end; it now goes in just after. The new pre-pass check below found it.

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
