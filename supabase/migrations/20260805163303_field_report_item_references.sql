-- Lets a user "import" a specific line item from a PAST field report into the
-- current one as a citation, displayed with the ORIGIN item's own report/item
-- numbering (never renumbered as if it were new in the current report). This
-- is deliberately a separate reference table, not a duplicated
-- field_report_items row: a duplicated row would (a) consume a fresh
-- item_number from assign_item_number() regardless, forcing a trigger change,
-- (b) render as a full two-photo item block in the docx/preview instead of a
-- lightweight citation, and (c) drift from the origin's content over time.
-- No trigger, no numbering column - a reference row is purely "report X also
-- cites item Y", rendered alongside the existing "open items from prior
-- visits" table.
create table public.field_report_item_references (
  id uuid primary key default gen_random_uuid(),
  report_id uuid not null references public.field_reports(id) on delete cascade,
  item_id uuid not null references public.field_report_items(id) on delete cascade,
  note text,
  sort_order int not null default 0,
  created_by uuid not null references public.profiles(id),
  created_at timestamptz not null default now(),
  unique (report_id, item_id)
);

create index field_report_item_references_report_id_idx
  on public.field_report_item_references(report_id);

alter table public.field_report_item_references enable row level security;

create policy field_report_item_references_select_member
  on public.field_report_item_references for select
  using (exists (
    select 1 from public.field_reports fr
    where fr.id = field_report_item_references.report_id
      and public.is_project_member(fr.project_id)
  ));

create policy field_report_item_references_insert_member
  on public.field_report_item_references for insert
  with check (
    created_by = auth.uid()
    and exists (
      select 1 from public.field_reports fr
      where fr.id = field_report_item_references.report_id
        and public.is_project_member(fr.project_id)
    )
  );

create policy field_report_item_references_update_member
  on public.field_report_item_references for update
  using (exists (
    select 1 from public.field_reports fr
    where fr.id = field_report_item_references.report_id
      and public.is_project_member(fr.project_id)
  ));

create policy field_report_item_references_delete_member
  on public.field_report_item_references for delete
  using (exists (
    select 1 from public.field_reports fr
    where fr.id = field_report_item_references.report_id
      and public.is_project_member(fr.project_id)
  ));
