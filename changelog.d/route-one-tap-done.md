### Changed
- Complete Stop (and "Done:") completes the stop at once. It used to open the text to the next client first, and nothing was recorded until that sheet's Send or Complete Without Text, which was one more step per stop for a driver with the phone on the dash. The text is now offered afterwards, completes nothing, and is optional; it isn't offered when the client doesn't want texts, has no number, or the device can't text. The button no longer promises a text ("Complete · Text Next Client" is now "Complete Stop"). The text offer shows "Completed <client>" with Undo while Undo is still possible, because the Undo bar sits under it. A completion gives one success buzz and a brief check over the stop card (a plain fade with Reduce Motion).
- The main button (and Complete Without Services) is pinned to the bottom of the route screen, above the Undo bar, so it's always on screen whatever the map, notes or text size. It used to scroll away under the map.
- Navigate, Record Services and a new Camera button come right after who and where on the stop card, before the notes. Navigate remembers the map app picked in "Open in Maps" and stops asking at every stop; touch and hold it for Choose Map App… to pick again. A remembered app that's no longer installed asks again.
- Camera on the stop card saves an after photo on the stop's record straight away, through the same save as Record Services (the stop's notes and services are left as they are), and shows how many photos the stop has. A failed save says so and doesn't keep the photo.
- Record Services' Save is one full-width button at the bottom, not a menu in the navigation bar. Where invoices are offered, an Invoice row (None, Draft, Mark Sent; None every time the sheet opens, so an invoice is never made by habit) sets what it does, and the button says it. Can't Service's Save & Move On is full width at the bottom too.
- End Route from the recap, with stops not done yet, says how many and names up to three of their clients before ending.

### Fixed
- Undo after completing a stop where a Below Trigger check had been kept brings the check and its photos back. Completing deleted them for good; now they go only once Undo is no longer possible.
- A failed Record Services save that marked an invoice sent now also puts back the client's "Awaiting Response" state, and leaves no invoice line items behind.
- A failed Record Services save for a visit off a route now takes back everything it did: the visit's completion, the next visit of its series, the record, the invoice and its sent mark, not only the photos. Try Again then saves what's on screen.

### Internal
- A test fails if a stored field is added to the Service Log record without being added to what Undo puts back (`ServiceRecord.Fields`).
