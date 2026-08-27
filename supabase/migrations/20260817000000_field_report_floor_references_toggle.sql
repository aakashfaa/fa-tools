-- Adds the per-report "show floor references" export toggle, mirroring the
-- existing include_general_notes / include_location_photos switches.
--
-- Additive with a default, so rows written by app builds that predate the
-- column keep working: PostgREST simply omits it from their insert payload and
-- the default fills in. Deploy this BEFORE shipping the app build that sends
-- the field.
alter table public.field_reports
  add column if not exists include_floor_references boolean not null default true;
