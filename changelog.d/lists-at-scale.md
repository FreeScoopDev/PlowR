### Added
- The Clients list has an "Owes Money" filter: clients with a balance above zero.
- The Clients list remembers its sort, filter and tag between launches. A tag no client has any more falls back to all tags.

### Changed
- Clients sort A to Z the same way on every screen that lists them by name (the Clients list, Add Visit, Select Client, a new document's client list, Client Stats, route building, the Expense and Mileage client pickers, the storm card, Bill Unbilled Work, the clients export file, and the Season Report's clients with equal visits and money): capitals and accents don't change the order, "de Vries" no longer comes after "Zimmer", and "Client 2" comes before "Client 10". Two clients with the same name keep a steady order.
- The Clients list filters about a quarter of a second after typing stops, instead of on every keystroke; clearing the search shows everyone at once. What a search finds is unchanged.

### Fixed
- A client's balance is the same number on the Clients list, the client's page and Client Stats: all three count only this business's documents.
- Editing a repeating visit with "This & all future" no longer rewrites later visits already completed, cancelled or skipped: those are records and keep what they were. The visit being edited is saved as before.

### Internal
- Screens that did work in proportion to everything on file on every redraw do less. The Clients list works out each client's balance and overdue flag in one pass over the documents when they change, not by scanning every document for every row. Home loads only the signed-in business's rows of each table. The route screen keeps its "work already recorded here" and Below Trigger answers until something they depend on changes, so a GPS fix doesn't read the database. Contract payments due are worked out with one read of the invoices instead of one per contract. Every figure shown is the same as before. None of this was measured on a device.
