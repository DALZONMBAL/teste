-- TESTE — lecture sécurisée des badges de certification pour les noms affichés.
begin;
create or replace function public.teste_get_certified_user_ids(p_user_ids uuid[])
returns table(user_id uuid)
language sql stable security definer
set search_path=public,auth,pg_temp
as $$
  select c.user_id
  from public.teste_certified_accounts c
  where auth.uid() is not null
    and c.user_id = any(coalesce(p_user_ids, array[]::uuid[]));
$$;
revoke all on function public.teste_get_certified_user_ids(uuid[]) from public, anon;
grant execute on function public.teste_get_certified_user_ids(uuid[]) to authenticated;
create or replace function public.teste_is_account_certified(p_account_id text)
returns boolean
language sql stable security definer
set search_path=public,auth,pg_temp
as $
  select exists (
    select 1
    from public.teste_profiles p
    join public.teste_certified_accounts c on c.user_id=p.user_id
    where auth.uid() is not null
      and p.account_id=regexp_replace(coalesce(p_account_id,''),'[[:space:]]','','g')
  );
$;
revoke all on function public.teste_is_account_certified(text) from public, anon;
grant execute on function public.teste_is_account_certified(text) to authenticated;
commit;
