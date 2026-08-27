-- Let a project use a custom letter prefix for its auto-assigned report
-- numbers (e.g. "ABC" -> ABC001, ABC002...) instead of the hardcoded "F".
alter table public.projects
  add column report_number_prefix text not null default 'F';

-- Let a specific report's printed number be freely renamed (e.g. "ABC007")
-- overriding the prefix+sequence computation entirely for that one report.
-- Item numbers on that report inherit it automatically since they're always
-- formatted as "<report display number>-NN", not stored separately.
alter table public.field_reports
  add column display_number_override text;
