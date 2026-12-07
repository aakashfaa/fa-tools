-- Per-report photo print size (Small / Medium / Large), chosen on the preview
-- screen and applied to both the PDF and the .docx export.
--
-- Additive with a default, so app builds that predate the column keep working:
-- they never send it and the default fills in. Deploy BEFORE shipping the app
-- build that sends the field.
alter table public.field_reports
  add column if not exists photo_size text not null default 'medium';

alter table public.field_reports
  drop constraint if exists field_reports_photo_size_check;
alter table public.field_reports
  add constraint field_reports_photo_size_check
  check (photo_size in ('small', 'medium', 'large'));
