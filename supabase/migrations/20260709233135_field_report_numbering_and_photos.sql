-- Sequential, atomically-assigned report numbering per project
alter table public.projects
  add column next_report_number int not null default 1;

alter table public.field_reports
  add column report_number int,
  add column copies text,
  add column next_item_number int not null default 1;

create unique index field_reports_project_report_number_key
  on public.field_reports (project_id, report_number)
  where report_number is not null;

create or replace function public.assign_report_number()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if new.report_number is null then
    update public.projects
       set next_report_number = next_report_number + 1
     where id = new.project_id
    returning next_report_number - 1 into new.report_number;
  end if;
  return new;
end;
$$;

create trigger field_reports_assign_report_number
  before insert on public.field_reports
  for each row
  execute function public.assign_report_number();

-- Sequential, atomically-assigned item numbering per report
alter table public.field_report_items
  add column item_number int,
  add column location_detail text,
  add column description text,
  add column status text check (status in ('open', 'resolved')),
  add column carried_from_item_id uuid references public.field_report_items(id);

alter table public.field_report_items drop column notes;

create unique index field_report_items_report_item_number_key
  on public.field_report_items (report_id, item_number)
  where item_number is not null;

create index field_report_items_open_status_idx
  on public.field_report_items (report_id)
  where status = 'open';

create or replace function public.assign_item_number()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $$
begin
  if new.item_number is null then
    update public.field_reports
       set next_item_number = next_item_number + 1
     where id = new.report_id
    returning next_item_number - 1 into new.item_number;
  end if;
  return new;
end;
$$;

create trigger field_report_items_assign_item_number
  before insert on public.field_report_items
  for each row
  execute function public.assign_item_number();

-- Photos: real table instead of smuggling paths through notes text
create table public.field_report_item_photos (
  id uuid primary key default gen_random_uuid(),
  item_id uuid not null references public.field_report_items(id) on delete cascade,
  slot text not null check (slot in ('location', 'description')),
  storage_path text not null,
  sort_order int not null default 0,
  gps_lat double precision,
  gps_lng double precision,
  floor_level text,
  floor_x double precision,
  floor_y double precision,
  created_by uuid not null references public.profiles(id),
  created_at timestamptz not null default now()
);

alter table public.field_report_item_photos enable row level security;

create policy field_report_item_photos_select_member
  on public.field_report_item_photos for select
  using (exists (
    select 1 from public.field_report_items fri
    join public.field_reports fr on fr.id = fri.report_id
    where fri.id = field_report_item_photos.item_id
      and is_project_member(fr.project_id)
  ));

create policy field_report_item_photos_insert_member
  on public.field_report_item_photos for insert
  with check (
    created_by = auth.uid()
    and exists (
      select 1 from public.field_report_items fri
      join public.field_reports fr on fr.id = fri.report_id
      where fri.id = field_report_item_photos.item_id
        and is_project_member(fr.project_id)
    )
  );

create policy field_report_item_photos_update_member
  on public.field_report_item_photos for update
  using (exists (
    select 1 from public.field_report_items fri
    join public.field_reports fr on fr.id = fri.report_id
    where fri.id = field_report_item_photos.item_id
      and is_project_member(fr.project_id)
  ));

create policy field_report_item_photos_delete_member
  on public.field_report_item_photos for delete
  using (exists (
    select 1 from public.field_report_items fri
    join public.field_reports fr on fr.id = fri.report_id
    where fri.id = field_report_item_photos.item_id
      and is_project_member(fr.project_id)
  ));

create index field_report_item_photos_item_id_idx on public.field_report_item_photos(item_id);
