-- Phase 2: floor plan georeferencing, one row per project level (not one per
-- project like the old field_report_setups slider design it replaces).
-- Stores a geodesic calibration transform (center lat/lng + meters-per-pixel
-- + rotation) captured via gesture-based alignment, not manual offset sliders.
create table public.project_floor_plans (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  level_name text not null,
  source_path text not null,
  source_type text not null check (source_type in ('pdf', 'image')),
  selected_page int,
  rendered_image_path text,
  image_width_px double precision,
  image_height_px double precision,
  center_lat double precision,
  center_lng double precision,
  meters_per_pixel double precision,
  rotation_degrees double precision not null default 0,
  calibrated_at timestamptz,
  updated_by uuid references public.profiles(id),
  updated_at timestamptz not null default now(),
  unique (project_id, level_name)
);

alter table public.project_floor_plans enable row level security;

create policy project_floor_plans_select_member
  on public.project_floor_plans for select
  using (is_project_member(project_id));

create policy project_floor_plans_insert_member
  on public.project_floor_plans for insert
  with check (is_project_member(project_id));

create policy project_floor_plans_update_member
  on public.project_floor_plans for update
  using (is_project_member(project_id))
  with check (is_project_member(project_id));

create policy project_floor_plans_delete_owner
  on public.project_floor_plans for delete
  using (is_project_owner(project_id));

create trigger project_floor_plans_touch_updated_at
  before update on public.project_floor_plans
  for each row
  execute function public.touch_updated_at();
