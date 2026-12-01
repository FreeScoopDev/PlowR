### Fixed
- Deleting a contract payment's draft invoice makes the payment due again, with Make Invoice on the contract's page and in the Dashboard's count. It used to stay "made" for good, so the payment could never be billed. A payment another invoice that isn't void still bills (a copy made on a second device, or a revision's original) stays billed, so nothing is billed twice.
- A contract's Payments list shows the invoice that stands for each payment. After a void it showed the voided invoice, hiding the live one or the Make Invoice button; now a voided payment says so and offers Make Invoice, since it's due again.
- On a document's Edit screen, a client's Default Discount follows the line amounts: raise a $400 draft to $600 and a 10% client's $40 becomes $60, shown as "10% client discount". Only while the discount is still exactly that percent of what the screen opened with; a discount you typed, or one that never matched, is left alone.
- Edit's line amounts say when they can't be read, as the other money fields do, instead of quietly putting the old amount back. An amount typed and followed straight by Done is saved, and the Total follows as you type. An amount emptied counts as $0, as the Discount field does, so a line cleared to comp it isn't billed.
- A contract payment whose invoice was deleted before this version ("Invoice deleted" on the contract's page) gets a Make Invoice button that asks first. A payment an invoice that isn't void still bills is never shown as due or invoiced again, even when it was billed from two devices at once.
- Revise on an invoice whose client was deleted (records kept) did nothing. It now shows Void, saying the invoice can't be revised without its client.
- Bill Unbilled Work lists completed jobs with no services recorded ("2 Jobs Need Services"), each opening the job to record them. They were left out unseen, so that work was never billed.
- Bill Unbilled Work's button says "before tax" when any of the invoices will charge tax, since its total doesn't include it.
- Exported spreadsheets no longer put an apostrophe before a phone number written with its country code ("+1 603 555 0100"); it came back with the number when the file was imported elsewhere. Anything else that a spreadsheet could run as a formula is still guarded.

### Changed
- Deleting a service from the Service Catalog asks first. When signed contracts, clients, route stops or coming visits use it, it says how many and offers Turn Off Instead: a deleted service can't be recorded any more, so new jobs under those contracts would be billed as extras.
