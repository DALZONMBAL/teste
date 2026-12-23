-- DALZON ENTREPRISE — autoriser le compte officiel à créditer un membre TESTE.
-- À exécuter dans le SQL Editor du projet Supabase TESTE après vérification
-- que le compte dalzonmbal@gmail.com est confirmé et porte le rôle super_admin.
-- Les crédits restent des transferts internes TESTE, pas des paiements externes.

begin;

create or replace function public.dalzon_company_send(
  p_recipient_account text,
  p_amount numeric,
  p_currency text,
  p_idempotency_key uuid
)
returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_user uuid := auth.uid();
  v_email text;
  v_role text;
  v_result jsonb;
begin
  if v_user is null then
    raise exception 'Connectez-vous avec le compte officiel.';
  end if;

  select lower(email), coalesce(raw_app_meta_data->>'role','')
    into v_email, v_role
  from auth.users
  where id = v_user;

  if coalesce(v_email,'') <> 'dalzonmbal@gmail.com' or coalesce(v_role,'') <> 'super_admin' then
    raise exception 'Accès réservé au compte officiel Super Admin de DALZON ENTREPRISE.';
  end if;

  if p_currency not in ('USD','CDF') then
    raise exception 'Devise non prise en charge.';
  end if;

  -- La fonction TESTE existante débite le compte connecté, crédite le bénéficiaire,
  -- écrit le transfert et notifie les deux comptes dans une seule transaction.
  select public.teste_demo_send(
    p_recipient_account,
    p_amount,
    p_currency,
    p_currency,
    p_idempotency_key
  ) into v_result;

  return v_result;
end;
$$;

revoke all on function public.dalzon_company_send(text,numeric,text,uuid) from public, anon;
grant execute on function public.dalzon_company_send(text,numeric,text,uuid) to authenticated;

commit;
