# Family hub evidence transfer

Sure's normal family export ZIP now includes `evidence/manifest.json` and each
receipt's original bytes under `evidence/receipts/`. The manifest carries
financial entities, account and transaction entity assignments, receipt notes,
dates and source links. Keep the ZIP private because it contains financial data.

To move records between isolated installations:

1. Back up both installations. Apply the family hub migrations to the target.
2. Create a normal family export in **Settings → Exports** on the source and copy
   its ZIP to the target container.
3. If accounts or transactions also need moving, import the ZIP's `all.ndjson`
   through Sure's normal import flow first. Record the completed import session ID.
4. In the target container, run:

   ```sh
   bin/import-family-evidence TARGET_FAMILY_ID TARGET_USER_ID /path/to/sure_export.zip [SURE_IMPORT_SESSION_ID]
   ```

The command verifies every receipt file before writing records. It reuses
financial entities with the same name and type, preserves receipt bytes and
dates, and can be rerun without duplicating identical receipts. The target user
becomes the uploader when the original user ID is absent. A completed Sure import
session lets the command reconnect account allocations, transaction allocations
and receipt matches after Sure assigns new IDs. Without those mappings, the
command reports unresolved source IDs and keeps receipts unmatched for later review.
Conflicting entity types, assignments or receipt IDs stop the import.
