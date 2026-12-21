-- TESTE — désigner le compte Super Admin unique.
-- À exécuter dans Supabase > SQL Editor avec un compte propriétaire du projet.
-- IMPORTANT : remplacez l'adresse ci-dessous par l'adresse EMAIL exacte
-- du compte TESTE déjà créé et confirmé. Ne partagez jamais de clé service_role.

begin;

do $$
declare
  v_email text := lower(trim('REMPLACER_PAR_EMAIL_DU_SUPER_ADMIN'));
  v_user_id uuid;
begin
  if v_email = '' or v_email = 'remplacer_par_email_du_super_admin' then
    raise exception 'Remplacez d’abord REMPLACER_PAR_EMAIL_DU_SUPER_ADMIN par l’adresse du compte.';
  end if;

  select id into v_user_id
  from auth.users
  where lower(email) = v_email
    and email_confirmed_at is not null
  limit 1;

  if v_user_id is null then
    raise exception 'Compte confirmé introuvable. Créez le compte TESTE, confirmez son email, puis relancez ce script.';
  end if;

  -- Garantit un seul Super Admin : les anciens Super Admin deviennent admin.
  update auth.users
  set raw_app_meta_data = jsonb_set(
    coalesce(raw_app_meta_data, '{}'::jsonb),
    '{role}',
    '"admin"'::jsonb,
    true
  )
  where raw_app_meta_data->>'role' = 'super_admin'
    and id <> v_user_id;

  -- Le rôle est stocké dans app_metadata, non modifiable par l'utilisateur.
  update auth.users
  set raw_app_meta_data = jsonb_set(
    coalesce(raw_app_meta_data, '{}'::jsonb),
    '{role}',
    '"super_admin"'::jsonb,
    true
  )
  where id = v_user_id;

  raise notice 'Super Admin TESTE configuré pour %.', v_email;
end
$$;

commit;

-- Vérification : cette requête doit retourner une seule ligne.
select id, email, raw_app_meta_data->>'role' as role, email_confirmed_at
from auth.users
where raw_app_meta_data->>'role' = 'super_admin';
