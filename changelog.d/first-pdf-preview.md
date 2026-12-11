### Fixed
- Preview PDF on a new invoice or quote shows the document the first time you tap it. It used to open a blank white sheet; you had to close it and tap again. The sheet opened before it had been handed the PDF; now the two arrive together.

### Internal
- The QA pre-pass has two new checks, `invoice-preview` and `quote-preview`: build a document, preview it, change it, preview it again and save it from the preview.
