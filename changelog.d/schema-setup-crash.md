### Internal
- Debug builds: Set Up iCloud Schema no longer stops the app a few seconds after it finishes. It removed its throwaway store while iCloud's background import was still saving into it; it now keeps that store until the app quits and deletes old ones at the next run. The schema was always set up before the stop. Release builds never had this tool.
