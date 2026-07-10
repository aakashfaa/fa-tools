create or replace function public.set_project_created_by()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is not null then
    new.created_by := auth.uid();
  end if;
  return new;
end;
$$;

drop trigger if exists projects_set_created_by on public.projects;
create trigger projects_set_created_by
before insert on public.projects
for each row execute function public.set_project_created_by();

drop policy if exists projects_insert_any_user on public.projects;
create policy projects_insert_any_user
on public.projects
for insert
to authenticated
with check (true);
