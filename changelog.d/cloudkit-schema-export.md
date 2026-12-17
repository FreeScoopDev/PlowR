### Internal
- The Production CloudKit schema export is committed as `cloudkit/production-schema.ckdb` (exported 2026-12-17), so the ship check can confirm before every upload that Production has every field the app's models need. It must be exported again after any schema deploy to Production.
