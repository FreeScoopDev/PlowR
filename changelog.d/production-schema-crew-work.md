### Internal
- The Production CloudKit schema export (`cloudkit/production-schema.ckdb`) is refreshed after a deploy on 2026-12-26 that added the record type `CD_MissedStop` and the crew work fields on `CD_ServiceRecord`, `CD_TriggerCheck`, and `CD_StopPhoto`, ahead of the release that uses them. Releases already out ignore them.
