-- DALZON ENTREPRISE — activer le compte officiel comme Super Admin TESTE.
-- À exécuter par le propriétaire du projet dans Supabase SQL Editor.
-- Ne modifie aucun solde et ne crée aucun compte.

begin;

do $$
declare
  v_user_id uuid;
begin
  select id into v_user_id
  from auth.users
  where lower(email) = 'dalzonmbal@gmail.com'
    and email_confirmed_at is not null
  limit 1;

  if v_user_id is null then
    raise exception 'Le compte TESTE dalzonmbal@gmail.com est introuvable ou son e-mail n’est pas confirmé.';
  end if;

  update auth.users
  set raw_app_meta_data = jsonb_set(
    coalesce(raw_app_meta_data, '{}'::jsonb),
    '{role}',
    '"super_admin"'::jsonb,
    true
  )
  where id = v_user_id;
end
$$;

commit;

select id, email, raw_app_meta_data->>'role' as role, email_confirmed_at
from auth.users
where lower(email) = 'dalzonmbal@gmail.com';
