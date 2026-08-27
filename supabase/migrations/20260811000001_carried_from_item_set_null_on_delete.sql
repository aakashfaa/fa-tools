-- field_report_items.carried_from_item_id had no ON DELETE clause (defaulted
-- to NO ACTION), which blocks deleting a report whose items are cited by a
-- later "Resolved" follow-up item on a different report. The client already
-- unlinks these before deleting (SyncService.deleteReport), but SET NULL at
-- the DB level makes any deletion path (direct SQL, a future admin tool)
-- safe by default too - strictly safer than NO ACTION, never breaks anything
-- that worked before.
alter table public.field_report_items
  drop constraint if exists field_report_items_carried_from_item_id_fkey;

alter table public.field_report_items
  add constraint field_report_items_carried_from_item_id_fkey
  foreign key (carried_from_item_id)
  references public.field_report_items(id)
  on delete set null;
