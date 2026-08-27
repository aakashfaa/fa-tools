-- The iOS model declares FieldReportItem.levelName as optional (String?), but
-- this column was NOT NULL with no default.
--
-- Any item created without a floor -- the "+" button in the Unclosed Items
-- section, or dragging an item into it -- produced an INSERT that violated the
-- constraint. The item was parked in .failed sync state and retried the same
-- doomed insert forever. Because photo upload is gated on the parent item
-- having synced, every photo on such an item was also blocked from uploading
-- indefinitely.
--
-- Relaxing the constraint (rather than defaulting it) keeps the database
-- honest about what the app actually models: an item may legitimately have no
-- floor yet. Existing rows are unaffected -- all of them already have a value.
alter table public.field_report_items
  alter column level_name drop not null;
