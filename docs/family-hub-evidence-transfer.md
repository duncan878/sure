# Family hub evidence transfer

Sure's normal family export ZIP includes `evidence/manifest.json` and original
receipt, transaction attachment, account statement and locally retained family
document files under `evidence/`. The manifest carries financial entities,
account ownership, account activity defaults, transaction assignments, receipt
categories, notes, dates and source links.
The ZIP also includes `receipts.csv`, `entity_transactions.csv` and
`property_allocations.csv` for review.
`entity_transactions.csv` shows payment account ownership, activity entity,
related property, July–June financial year and paths to original evidence. Sure's
`transactions.csv` remains in its importable format. For receipts without a
confirmed purchase date, the exported financial year follows the suggested
date or the upload date in the family's
time zone; the suggested date still needs review.
`property_allocations.csv` lists each linked property's dated legal ownership
share, gross receipt or direct transaction amount and amount at the recorded use percentage. A directly linked transaction without a property receipt is marked as a transaction row, with any supporting attachment paths. Blank
owner amounts and the split status show where dates, ownership shares or AUD
totals still need review. These are evidence calculations, not tax claims. Each row
links to any original receipt or attachment in the same ZIP.
The evidence manifest also retains direct transaction-to-property links so a
later import can reconnect them after account and transaction IDs change.
Keep the ZIP private because it contains financial data and documents.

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

The command verifies every available evidence file before writing records. It
reuses financial entities with the same name and type and can be rerun without
duplicating identical evidence. The target user becomes a receipt's uploader
when the original user ID is absent. A completed Sure import session reconnects
account ownership and activity defaults, transaction allocations, receipt
matches, transaction attachments and statement account links after Sure assigns
new IDs. Without those mappings,
the command reports unresolved IDs and keeps receipts unmatched for later review.
Conflicting evidence or entity assignments stop the import.

Imported family documents retain their files and statement links but start in
`pending` status because vector search indexes and provider file IDs are not
portable. Older statement-backed documents without a local file use their
statement's original upload. Older direct vector uploads whose original bytes
were never retained are listed under `family_documents_unavailable`; those
files cannot be recovered from the export and must be sourced separately.
