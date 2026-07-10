create extension if not exists pgcrypto;

create type public.app_role as enum ('admin', 'member');
create type public.project_member_role as enum ('owner', 'member');
create type public.project_member_status as enum ('active', 'invited');
create type public.report_status as enum ('draft', 'published');

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text not null unique,
  full_name text,
  role public.app_role not null default 'member',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.projects (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  number text,
  client_name text,
  location text,
  levels text[] not null default '{}',
  created_by uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.project_members (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  user_id uuid references public.profiles(id) on delete cascade,
  invited_email text,
  role public.project_member_role not null default 'member',
  status public.project_member_status not null default 'active',
  invited_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  unique(project_id, user_id),
  unique(project_id, invited_email),
  constraint project_members_identity_check check (user_id is not null or invited_email is not null)
);

create table public.field_report_setups (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null unique references public.projects(id) on delete cascade,
  pdf_path text,
  map_snapshot_path text,
  selected_pdf_page integer not null default 1 check (selected_pdf_page > 0),
  overlay_offset_x double precision not null default 0,
  overlay_offset_y double precision not null default 0,
  overlay_scale double precision not null default 1 check (overlay_scale > 0),
  overlay_rotation_degrees double precision not null default 0,
  updated_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table public.field_reports (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  report_date date not null default current_date,
  title text not null,
  reporter_id uuid not null references public.profiles(id) on delete restrict,
  weather_summary text,
  start_time timestamptz not null default now(),
  status public.report_status not null default 'draft',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.field_report_items (
  id uuid primary key default gen_random_uuid(),
  report_id uuid not null references public.field_reports(id) on delete cascade,
  level_name text not null,
  title text not null default 'New item',
  notes text,
  sort_order integer not null default 0,
  created_by uuid not null references public.profiles(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index project_members_project_id_idx on public.project_members(project_id);
create index project_members_user_id_idx on public.project_members(user_id);
create index field_reports_project_id_idx on public.field_reports(project_id);
create index field_report_items_report_id_idx on public.field_report_items(report_id);

create or replace function public.touch_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create trigger profiles_touch_updated_at before update on public.profiles for each row execute function public.touch_updated_at();
create trigger projects_touch_updated_at before update on public.projects for each row execute function public.touch_updated_at();
create trigger field_reports_touch_updated_at before update on public.field_reports for each row execute function public.touch_updated_at();
create trigger field_report_items_touch_updated_at before update on public.field_report_items for each row execute function public.touch_updated_at();

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id, email, full_name)
  values (new.id, new.email, coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1)))
  on conflict (id) do update set email = excluded.email;

  update public.project_members
     set user_id = new.id,
         status = 'active'
   where user_id is null
     and lower(invited_email) = lower(new.email);

  return new;
end;
$$;

create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

create or replace function public.add_project_owner_member()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.project_members (project_id, user_id, role, status, invited_by)
  values (new.id, new.created_by, 'owner', 'active', new.created_by)
  on conflict do nothing;
  return new;
end;
$$;

create trigger on_project_created after insert on public.projects for each row execute function public.add_project_owner_member();

create or replace function public.is_project_member(check_project_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.project_members pm
    where pm.project_id = check_project_id
      and pm.user_id = auth.uid()
      and pm.status = 'active'
  );
$$;

create or replace function public.is_project_owner(check_project_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.project_members pm
    where pm.project_id = check_project_id
      and pm.user_id = auth.uid()
      and pm.status = 'active'
      and pm.role = 'owner'
  );
$$;

alter table public.profiles enable row level security;
alter table public.projects enable row level security;
alter table public.project_members enable row level security;
alter table public.field_report_setups enable row level security;
alter table public.field_reports enable row level security;
alter table public.field_report_items enable row level security;

create policy profiles_select_project_visible on public.profiles for select to authenticated using (
  id = auth.uid()
  or exists (
    select 1
    from public.project_members mine
    join public.project_members theirs on theirs.project_id = mine.project_id
    where mine.user_id = auth.uid()
      and mine.status = 'active'
      and theirs.user_id = profiles.id
  )
);
create policy profiles_insert_self on public.profiles for insert to authenticated with check (id = auth.uid());
create policy profiles_update_self on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

create policy projects_select_member on public.projects for select to authenticated using (public.is_project_member(id));
create policy projects_insert_any_user on public.projects for insert to authenticated with check (created_by = auth.uid());
create policy projects_update_owner on public.projects for update to authenticated using (public.is_project_owner(id)) with check (public.is_project_owner(id));
create policy projects_delete_owner on public.projects for delete to authenticated using (public.is_project_owner(id));

create policy project_members_select_member on public.project_members for select to authenticated using (public.is_project_member(project_id));
create policy project_members_insert_owner on public.project_members for insert to authenticated with check (public.is_project_owner(project_id));
create policy project_members_update_owner on public.project_members for update to authenticated using (public.is_project_owner(project_id)) with check (public.is_project_owner(project_id));
create policy project_members_delete_owner on public.project_members for delete to authenticated using (public.is_project_owner(project_id));

create policy field_report_setups_select_member on public.field_report_setups for select to authenticated using (public.is_project_member(project_id));
create policy field_report_setups_insert_member on public.field_report_setups for insert to authenticated with check (public.is_project_member(project_id));
create policy field_report_setups_update_member on public.field_report_setups for update to authenticated using (public.is_project_member(project_id)) with check (public.is_project_member(project_id));
create policy field_report_setups_delete_owner on public.field_report_setups for delete to authenticated using (public.is_project_owner(project_id));

create policy field_reports_select_member on public.field_reports for select to authenticated using (public.is_project_member(project_id));
create policy field_reports_insert_member on public.field_reports for insert to authenticated with check (public.is_project_member(project_id) and reporter_id = auth.uid());
create policy field_reports_update_member on public.field_reports for update to authenticated using (public.is_project_member(project_id)) with check (public.is_project_member(project_id));
create policy field_reports_delete_member on public.field_reports for delete to authenticated using (public.is_project_member(project_id));

create policy field_report_items_select_member on public.field_report_items for select to authenticated using (
  exists (select 1 from public.field_reports fr where fr.id = report_id and public.is_project_member(fr.project_id))
);
create policy field_report_items_insert_member on public.field_report_items for insert to authenticated with check (
  created_by = auth.uid() and exists (select 1 from public.field_reports fr where fr.id = report_id and public.is_project_member(fr.project_id))
);
create policy field_report_items_update_member on public.field_report_items for update to authenticated using (
  exists (select 1 from public.field_reports fr where fr.id = report_id and public.is_project_member(fr.project_id))
) with check (
  exists (select 1 from public.field_reports fr where fr.id = report_id and public.is_project_member(fr.project_id))
);
create policy field_report_items_delete_member on public.field_report_items for delete to authenticated using (
  exists (select 1 from public.field_reports fr where fr.id = report_id and public.is_project_member(fr.project_id))
);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'field-report-assets',
  'field-report-assets',
  false,
  52428800,
  array['application/pdf', 'image/jpeg', 'image/png', 'image/heic', 'image/heif']
)
on conflict (id) do nothing;

create policy field_report_assets_select_member on storage.objects for select to authenticated using (
  bucket_id = 'field-report-assets'
  and public.is_project_member(((storage.foldername(name))[1])::uuid)
);
create policy field_report_assets_insert_member on storage.objects for insert to authenticated with check (
  bucket_id = 'field-report-assets'
  and public.is_project_member(((storage.foldername(name))[1])::uuid)
);
create policy field_report_assets_update_member on storage.objects for update to authenticated using (
  bucket_id = 'field-report-assets'
  and public.is_project_member(((storage.foldername(name))[1])::uuid)
) with check (
  bucket_id = 'field-report-assets'
  and public.is_project_member(((storage.foldername(name))[1])::uuid)
);
create policy field_report_assets_delete_member on storage.objects for delete to authenticated using (
  bucket_id = 'field-report-assets'
  and public.is_project_member(((storage.foldername(name))[1])::uuid)
);
