### Internal
- The Production CloudKit schema export (`cloudkit/production-schema.ckdb`) is refreshed after a deploy on 2026-12-19 that added one field, `CD_sharedWithCrew` on `CD_PlowRoute`, ahead of the code that uses it. Releases already out ignore the field.
