### Fixed
- New Proposal, New Invoice, contracts, Schedule Visit, New Route and properties no longer lose what you typed to a stray swipe down. Once something's changed, the swipe is off and Cancel asks "Discard Changes?" first; with nothing changed they close at once, as before.
- Cancel on Edit Route really cancels: dragging stops used to reorder the route straight away, so Cancel left it reordered. Save now deletes only the stops you removed, so a stop added on another device while the sheet was open stays (after the others), and one deleted there meanwhile is left alone. Edit Route asks before discarding too.
- Two stops with the same place in a route's order (two devices each adding one) no longer swap places on screen; they sort the same way everywhere.
- Business Profile asks before Back drops your edits, and says when Save is off because the business has no name.
- Record Services at a route stop saves before it says done. It buzzed "success" and closed before anything was saved; now, if the save fails, it says so and stays open with your work. Adding a photo to a client's page saves straight away too.
- A photo that couldn't be added (a library photo that didn't load, or one that couldn't be stored) is reported before Record Services or Below Trigger closes, instead of vanishing. The rest saves as usual.
- When a text to the next client fails to send, the prompt says "Text Didn't Send" with Try Again; it used to look like a Cancel.

### Changed
- Sign Out asks first and says your data stays, and Delete Account & Data has moved to its own section at the bottom of Settings, away from Sign Out. The Account row that only said "Apple ID" is gone.
- Settings has a Done button.
