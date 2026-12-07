-- Restore member-only access.
--
-- At some point the live policies were loosened to `USING (true)` / bare
-- `created_by = auth.uid()` checks: any signed-in account (and anyone can sign
-- up) could read every project, report, item, photo row, floor plan, profile
-- and Storage object through the API, and insert items/photos/references/files
-- into projects it doesn't belong to. The app only *showed* member projects
-- because SyncService filters client-side - which is not a security boundary.
--
-- Every query the app makes is already scoped to member projects
-- (SyncService.memberProjectIDs, ProjectMembersService, ProjectNumberingService),
-- so tightening these changes nothing for legitimate use.

-- projects: creator or member (creator clause covers the instant between the
-- INSERT and the on_project_created trigger adding the owner membership).
drop policy if exists projects_select_all on public.projects;
drop policy if exists projects_select_member on public.projects;
create policy projects_select_member on public.projects
  for select to authenticated
  using (created_by = auth.uid() or public.is_project_member(id));

-- field_reports
drop policy if exists field_reports_select_all on public.field_reports;
drop policy if exists field_reports_select_member on public.field_reports;
create policy field_reports_select_member on public.field_reports
  for select to authenticated
  using (public.is_project_member(project_id));

drop policy if exists field_reports_insert_any_member on public.field_reports;
drop policy if exists field_reports_insert_member on public.field_reports;
create policy field_reports_insert_member on public.field_reports
  for insert to authenticated
  with check (reporter_id = auth.uid() and public.is_project_member(project_id));

-- field_report_items
drop policy if exists field_report_items_select_all on public.field_report_items;
drop policy if exists field_report_items_select_member on public.field_report_items;
create policy field_report_items_select_member on public.field_report_items
  for select to authenticated
  using (exists (
    select 1 from public.field_reports fr
    where fr.id = report_id and public.is_project_member(fr.project_id)
  ));

drop policy if exists field_report_items_insert_any_member on public.field_report_items;
drop policy if exists field_report_items_insert_member on public.field_report_items;
create policy field_report_items_insert_member on public.field_report_items
  for insert to authenticated
  with check (created_by = auth.uid() and exists (
    select 1 from public.field_reports fr
    where fr.id = report_id and public.is_project_member(fr.project_id)
  ));

-- field_report_item_photos
drop policy if exists field_report_item_photos_select_all on public.field_report_item_photos;
drop policy if exists field_report_item_photos_select_member on public.field_report_item_photos;
create policy field_report_item_photos_select_member on public.field_report_item_photos
  for select to authenticated
  using (exists (
    select 1 from public.field_report_items fri
    join public.field_reports fr on fr.id = fri.report_id
    where fri.id = item_id and public.is_project_member(fr.project_id)
  ));

drop policy if exists field_report_item_photos_insert_any_member on public.field_report_item_photos;
drop policy if exists field_report_item_photos_insert_member on public.field_report_item_photos;
create policy field_report_item_photos_insert_member on public.field_report_item_photos
  for insert to authenticated
  with check (created_by = auth.uid() and exists (
    select 1 from public.field_report_items fri
    join public.field_reports fr on fr.id = fri.report_id
    where fri.id = item_id and public.is_project_member(fr.project_id)
  ));

-- field_report_item_references
drop policy if exists field_report_item_references_select_all on public.field_report_item_references;
drop policy if exists field_report_item_references_select_member on public.field_report_item_references;
create policy field_report_item_references_select_member on public.field_report_item_references
  for select to authenticated
  using (exists (
    select 1 from public.field_reports fr
    where fr.id = report_id and public.is_project_member(fr.project_id)
  ));

drop policy if exists field_report_item_references_insert_any_member on public.field_report_item_references;
drop policy if exists field_report_item_references_insert_member on public.field_report_item_references;
create policy field_report_item_references_insert_member on public.field_report_item_references
  for insert to authenticated
  with check (created_by = auth.uid() and exists (
    select 1 from public.field_reports fr
    where fr.id = report_id and public.is_project_member(fr.project_id)
  ));

-- project_floor_plans
drop policy if exists project_floor_plans_select_all on public.project_floor_plans;
drop policy if exists project_floor_plans_select_member on public.project_floor_plans;
create policy project_floor_plans_select_member on public.project_floor_plans
  for select to authenticated
  using (public.is_project_member(project_id));

-- profiles: yourself, or people you share a project with (the members screen
-- and "Report By" names need co-members' names/emails, nothing more).
drop policy if exists profiles_select_all on public.profiles;
drop policy if exists profiles_select_project_visible on public.profiles;
create policy profiles_select_project_visible on public.profiles
  for select to authenticated
  using (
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

-- Storage: objects live under "<project_id>/...".
drop policy if exists field_report_assets_select_all on storage.objects;
drop policy if exists field_report_assets_select_member on storage.objects;
create policy field_report_assets_select_member on storage.objects
  for select to authenticated
  using (
    bucket_id = 'field-report-assets'
    and public.is_project_member(((storage.foldername(name))[1])::uuid)
  );

drop policy if exists field_report_assets_insert_any_authenticated on storage.objects;
drop policy if exists field_report_assets_insert_member on storage.objects;
create policy field_report_assets_insert_member on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'field-report-assets'
    and public.is_project_member(((storage.foldername(name))[1])::uuid)
  );
