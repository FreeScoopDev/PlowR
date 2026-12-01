### Fixed
- The overdue-invoice reminder says what will be true when it arrives. It used to be one 9 AM reminder repeating every day with the count from the last time Home appeared, so an invoice that fell due while PlowR was closed was never mentioned and a paid one kept being counted. Now each of the next seven mornings has its own reminder, counted for that morning, and all of PlowR's reminders (follow-ups and overdue) are worked out afresh whenever PlowR opens, goes to the background, a business signs in or out, or iCloud brings changes from another device. Overdue reminders now cover the 7 mornings after PlowR was last opened: if PlowR isn't opened for a week, they stop until it is.
- Signing out, or switching to another business, clears PlowR's follow-up and overdue reminders, including those already in Notification Center, since they name clients. A launch that finds no one signed in clears them too.
- Tapping a reminder opens what it's about: a follow-up opens that client's page, an overdue reminder the Documents tab's Overdue filter, and a weather alert Home. A client deleted since says so.
- Reminders show while PlowR is open, instead of arriving silently.
- The link in each PlowR calendar event opens that visit in PlowR, over whatever is open (a half-written proposal stays as it was). A visit deleted since, or not on this device, says so.
- With a route running, a tapped reminder or calendar link waits until the route ends rather than opening under or over the route screen (and is dropped if more than an hour old by then).

### Internal
- PlowR keeps at most 60 notifications pending (iOS keeps 64): the overdue mornings, the weather alert, and the soonest follow-ups in the rest.
