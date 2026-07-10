create or replace function public.link_project_member_invite()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  matched_profile_id uuid;
begin
  if new.user_id is null and new.invited_email is not null then
    select id into matched_profile_id
    from public.profiles
    where lower(email) = lower(new.invited_email)
    limit 1;

    if matched_profile_id is not null then
      new.user_id := matched_profile_id;
      new.status := 'active';
    end if;
  end if;

  return new;
end;
$$;

create trigger project_members_link_invite
before insert or update of invited_email, user_id on public.project_members
for each row execute function public.link_project_member_invite();
