-- LOKA DZ / TESTE: isolate LOKA registrations from TESTE account provisioning.
-- Run this SQL once in the existing shared Supabase project's SQL Editor.
-- Existing TESTE accounts, profiles, wallets and balances are not modified.

create or replace function public.teste_create_user_data()
returns trigger
language plpgsql
security definer
set search_path=public,auth,pg_temp
as $$
declare
  s public.teste_settings%rowtype;
  aid text;
  v_name text;
begin
  if coalesce(new.raw_app_meta_data->>'app','') = 'loka' then
    return new;
  end if;

  select * into s from public.teste_settings where id=true;
  aid := public.teste_generate_account_number();
  v_name := coalesce(
    new.raw_user_meta_data->>'full_name',
    new.raw_user_meta_data->>'name',
    nullif(split_part(coalesce(new.email,''),'@',1),''),
    'Utilisateur TESTE'
  );
  insert into public.teste_profiles(user_id,account_id,full_name,email)
  values(new.id,aid,v_name,new.email)
  on conflict(user_id) do nothing;
  insert into public.teste_wallets(user_id,currency,balance_minor)
  values
    (new.id,'USD',coalesce(s.opening_usd_cents,0)),
    (new.id,'CDF',coalesce(s.opening_cdf,0))
  on conflict(user_id,currency) do nothing;
  insert into public.teste_cards(user_id,last4,status)
  values(new.id,right(aid,4),'active')
  on conflict(user_id) do nothing;
  insert into public.teste_notifications(user_id,title,body)
  values(new.id,'Bienvenue sur TESTE','Votre numéro de compte personnel est prêt.');
  return new;
end
$$;

drop trigger if exists teste_v2_auth_created on auth.users;
drop trigger if exists teste_auth_user_created on auth.users;
create trigger teste_v2_auth_created
after insert on auth.users
for each row execute function public.teste_create_user_data();
