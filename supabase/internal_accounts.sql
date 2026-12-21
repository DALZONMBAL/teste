-- TESTE — comptes internes, numéros mémorisables et transferts atomiques.
-- Ce module permet uniquement des transferts internes entre comptes TESTE.
-- Il ne connecte ni banque, ni Mobile Money, ni carte de paiement réelle.
-- Les soldes restent des unités internes; aucun argent réel n'est créé.

begin;

create table if not exists public.teste_settings (
  id boolean primary key default true check (id),
  opening_usd_cents bigint not null default 0 check (opening_usd_cents >= 0),
  opening_cdf bigint not null default 0 check (opening_cdf >= 0),
  usd_cdf_rate numeric(14,4) not null default 2850 check (usd_cdf_rate > 0),
  updated_at timestamptz not null default now()
);
insert into public.teste_settings(id) values(true) on conflict(id) do nothing;

create table if not exists public.teste_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  account_id text unique not null,
  full_name text not null default 'Utilisateur TESTE',
  email text,
  created_at timestamptz not null default now()
);

create table if not exists public.teste_wallets (
  user_id uuid not null references auth.users(id) on delete cascade,
  currency text not null check(currency in ('USD','CDF')),
  balance_minor bigint not null default 0 check(balance_minor >= 0),
  updated_at timestamptz not null default now(),
  primary key(user_id,currency)
);

create table if not exists public.teste_transfers (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references auth.users(id),
  recipient_id uuid not null references auth.users(id),
  sender_currency text not null check(sender_currency in ('USD','CDF')),
  recipient_currency text not null check(recipient_currency in ('USD','CDF')),
  sender_amount_minor bigint not null check(sender_amount_minor > 0),
  recipient_amount_minor bigint not null check(recipient_amount_minor > 0),
  rate numeric(14,4) not null,
  created_at timestamptz not null default now()
);

create table if not exists public.teste_notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  title text not null,
  body text not null,
  is_read boolean not null default false,
  created_at timestamptz not null default now()
);

create table if not exists public.teste_cards (
  user_id uuid primary key references auth.users(id) on delete cascade,
  last4 text not null,
  status text not null default 'active' check(status in ('active','locked')),
  created_at timestamptz not null default now()
);

alter table public.teste_profiles add column if not exists account_id text;
alter table public.teste_profiles add column if not exists full_name text not null default 'Utilisateur TESTE';
alter table public.teste_profiles add column if not exists email text;
alter table public.teste_transfers add column if not exists sender_account text;
alter table public.teste_transfers add column if not exists recipient_account text;
alter table public.teste_transfers add column if not exists sender_name text;
alter table public.teste_transfers add column if not exists recipient_name text;
alter table public.teste_transfers add column if not exists idempotency_key uuid;

create or replace function public.teste_generate_account_number()
returns text
language plpgsql
security definer
set search_path=public,pg_temp
as $$
declare
  v_number text;
begin
  perform pg_advisory_xact_lock(741852963);
  loop
    v_number := lpad((floor(random()*90000000)::bigint + 10000000)::text,8,'0');
    exit when not exists (
      select 1 from public.teste_profiles where account_id=v_number
    );
  end loop;
  return v_number;
end
$$;

create unique index if not exists teste_profiles_account_id_unique
  on public.teste_profiles(account_id);
create unique index if not exists teste_transfers_idempotency_unique
  on public.teste_transfers(sender_id,idempotency_key)
  where idempotency_key is not null;

-- Convertit les anciens identifiants longs en numéros numériques de 8 chiffres.
do $$
declare r record;
begin
  for r in
    select user_id from public.teste_profiles
    where account_id is null or account_id !~ '^[0-9]{8}$'
    order by user_id
  loop
    update public.teste_profiles
      set account_id=public.teste_generate_account_number()
      where user_id=r.user_id;
  end loop;
end
$$;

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
  values(new.id,'Bienvenue sur TESTE','Votre compte TESTE et votre numéro personnel sont prêts.');

  return new;
end
$$;

drop trigger if exists teste_v2_auth_created on auth.users;
drop trigger if exists teste_auth_user_created on auth.users;
create trigger teste_v2_auth_created
after insert on auth.users
for each row execute function public.teste_create_user_data();

-- Prépare aussi les comptes qui existaient avant l'installation.
do $$
declare
  u record;
  s public.teste_settings%rowtype;
  aid text;
  v_name text;
begin
  select * into s from public.teste_settings where id=true;
  for u in select id,email,raw_user_meta_data from auth.users loop
    select account_id into aid from public.teste_profiles where user_id=u.id;
    if aid is null then
      aid := public.teste_generate_account_number();
      v_name := coalesce(
        u.raw_user_meta_data->>'full_name',
        u.raw_user_meta_data->>'name',
        nullif(split_part(coalesce(u.email,''),'@',1),''),
        'Utilisateur TESTE'
      );
      insert into public.teste_profiles(user_id,account_id,full_name,email)
      values(u.id,aid,v_name,u.email)
      on conflict(user_id) do nothing;
    else
      update public.teste_profiles
      set full_name=coalesce(
        nullif(full_name,''),
        u.raw_user_meta_data->>'full_name',
        u.raw_user_meta_data->>'name',
        'Utilisateur TESTE'
      ), email=u.email
      where user_id=u.id;
    end if;

    insert into public.teste_wallets(user_id,currency,balance_minor)
    values
      (u.id,'USD',coalesce(s.opening_usd_cents,0)),
      (u.id,'CDF',coalesce(s.opening_cdf,0))
    on conflict(user_id,currency) do nothing;

    insert into public.teste_cards(user_id,last4,status)
    values(u.id,right(aid,4),'active')
    on conflict(user_id) do update
      set last4=excluded.last4;
  end loop;
end
$$;

create or replace function public.teste_lookup_account(p_account_number text)
returns jsonb
language plpgsql
security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_account text := regexp_replace(coalesce(p_account_number,''),'[[:space:]]','','g');
  v_result jsonb;
begin
  if auth.uid() is null then raise exception 'Connectez-vous pour continuer.'; end if;
  if v_account !~ '^[0-9]{8}$' then raise exception 'Saisissez un numéro de compte TESTE à 8 chiffres.'; end if;

  select jsonb_build_object('account_id',account_id,'full_name',full_name)
    into v_result
    from public.teste_profiles
    where account_id=v_account;

  if v_result is null then raise exception 'Numéro de compte TESTE introuvable.'; end if;
  return v_result;
end
$$;

drop function if exists public.teste_demo_send(text,numeric,text,text);
create or replace function public.teste_demo_send(
  p_recipient_account text,
  p_amount numeric,
  p_sender_currency text,
  p_recipient_currency text,
  p_idempotency_key uuid
)
returns jsonb
language plpgsql
security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_sender uuid := auth.uid();
  v_recipient uuid;
  v_requested_account text := regexp_replace(coalesce(p_recipient_account,''),'[[:space:]]','','g');
  v_recipient_account text;
  v_sender_account text;
  v_sender_name text;
  v_recipient_name text;
  v_rate numeric(14,4);
  v_sender_minor bigint;
  v_recipient_minor bigint;
  v_sender_balance bigint;
  v_transfer uuid;
  v_existing public.teste_transfers%rowtype;
begin
  if v_sender is null then raise exception 'Connectez-vous pour continuer.'; end if;
  if p_idempotency_key is null then raise exception 'Référence de sécurité manquante.'; end if;
  if p_sender_currency not in ('USD','CDF') or p_recipient_currency not in ('USD','CDF') then
    raise exception 'Devise invalide.';
  end if;
  if p_amount is null or p_amount<=0 or p_amount>1000000 then
    raise exception 'Montant invalide ou supérieur à la limite autorisée.';
  end if;
  if v_requested_account !~ '^[0-9]{8}
    raise exception 'Saisissez un numéro de compte TESTE à 8 chiffres.';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_sender::text || p_idempotency_key::text,0));
  select * into v_existing
  from public.teste_transfers
  where sender_id=v_sender and idempotency_key=p_idempotency_key;
  if found then
    return jsonb_build_object(
      'transfer_id',v_existing.id,
      'sender_amount_minor',v_existing.sender_amount_minor,
      'recipient_amount_minor',v_existing.recipient_amount_minor,
      'sender_currency',v_existing.sender_currency,
      'recipient_currency',v_existing.recipient_currency,
      'recipient_name',v_existing.recipient_name,
      'recipient_account',v_existing.recipient_account,
      'already_processed',true
    );
  end if;

  select user_id,account_id,full_name
    into v_recipient,v_recipient_account,v_recipient_name
    from public.teste_profiles
    where account_id=v_requested_account;

  if v_recipient is null then raise exception 'Numéro de compte TESTE introuvable.'; end if;
  if v_recipient=v_sender then raise exception 'Vous ne pouvez pas vous envoyer de l’argent à vous-même.'; end if;

  select account_id,full_name into v_sender_account,v_sender_name
  from public.teste_profiles where user_id=v_sender;
  if v_sender_account is null then raise exception 'Votre compte TESTE est introuvable.'; end if;

  select usd_cdf_rate into v_rate from public.teste_settings where id=true;
  if v_rate is null or v_rate<=0 then raise exception 'Taux de conversion indisponible.'; end if;

  v_sender_minor := case
    when p_sender_currency='USD' then round(p_amount*100)::bigint
    else round(p_amount)::bigint
  end;
  if v_sender_minor<=0 then raise exception 'Montant trop petit.'; end if;

  v_recipient_minor := case
    when p_sender_currency=p_recipient_currency then v_sender_minor
    when p_sender_currency='USD' then round((v_sender_minor::numeric/100)*v_rate)::bigint
    else round((v_sender_minor::numeric/v_rate)*100)::bigint
  end;
  if v_recipient_minor<=0 then raise exception 'Montant reçu trop petit.'; end if;

  -- Crée les lignes manquantes puis verrouille les deux portefeuilles dans
  -- un ordre stable afin d'éviter les doubles dépenses concurrentes.
  insert into public.teste_wallets(user_id,currency,balance_minor)
  values(v_sender,'USD',0),(v_sender,'CDF',0),(v_recipient,'USD',0),(v_recipient,'CDF',0)
  on conflict(user_id,currency) do nothing;

  perform 1
  from public.teste_wallets
  where (user_id=v_sender and currency=p_sender_currency)
     or (user_id=v_recipient and currency=p_recipient_currency)
  order by user_id,currency
  for update;

  select balance_minor into v_sender_balance
  from public.teste_wallets
  where user_id=v_sender and currency=p_sender_currency
  for update;

  if coalesce(v_sender_balance,0)<v_sender_minor then
    raise exception 'Solde TESTE insuffisant pour effectuer cet envoi.';
  end if;

  update public.teste_wallets
  set balance_minor=balance_minor-v_sender_minor,updated_at=now()
  where user_id=v_sender and currency=p_sender_currency;

  update public.teste_wallets
  set balance_minor=balance_minor+v_recipient_minor,updated_at=now()
  where user_id=v_recipient and currency=p_recipient_currency;

  insert into public.teste_transfers(
    sender_id,recipient_id,sender_currency,recipient_currency,
    sender_amount_minor,recipient_amount_minor,rate,
    sender_account,recipient_account,sender_name,recipient_name,idempotency_key
  )
  values(
    v_sender,v_recipient,p_sender_currency,p_recipient_currency,
    v_sender_minor,v_recipient_minor,v_rate,
    v_sender_account,v_recipient_account,v_sender_name,v_recipient_name,p_idempotency_key
  )
  returning id into v_transfer;

  insert into public.teste_notifications(user_id,title,body)
  values
    (v_sender,'Envoi effectué','Votre transfert interne TESTE vers '||v_recipient_name||' a été enregistré.'),
    (v_recipient,'Argent reçu','Vous avez reçu un transfert interne TESTE de '||v_sender_name||'.');

  return jsonb_build_object(
    'transfer_id',v_transfer,
    'sender_amount_minor',v_sender_minor,
    'recipient_amount_minor',v_recipient_minor,
    'sender_currency',p_sender_currency,
    'recipient_currency',p_recipient_currency,
    'recipient_name',v_recipient_name,
    'recipient_account',v_recipient_account,
    'rate',v_rate,
    'already_processed',false
  );
end
$$;

create or replace function public.teste_get_wallet_rate()
returns numeric
language plpgsql
security definer
set search_path=public,auth,pg_temp
as $$
declare v_rate numeric(14,4);
begin
  if auth.uid() is null then raise exception 'Connectez-vous.'; end if;
  select usd_cdf_rate into v_rate from public.teste_settings where id=true;
  return v_rate;
end
$$;

create or replace function public.teste_demo_toggle_card(p_locked boolean)
returns text
language plpgsql
security definer
set search_path=public,auth,pg_temp
as $$
declare v_status text;
begin
  if auth.uid() is null then raise exception 'Connectez-vous.'; end if;
  update public.teste_cards
  set status=case when p_locked then 'locked' else 'active' end
  where user_id=auth.uid()
  returning status into v_status;
  if v_status is null then raise exception 'Carte TESTE introuvable.'; end if;
  insert into public.teste_notifications(user_id,title,body)
  values(auth.uid(),'Carte mise à jour',case when p_locked then 'Votre carte TESTE est verrouillée.' else 'Votre carte TESTE est activée.' end);
  return v_status;
end
$$;

alter table public.teste_profiles enable row level security;
alter table public.teste_wallets enable row level security;
alter table public.teste_transfers enable row level security;
alter table public.teste_notifications enable row level security;
alter table public.teste_cards enable row level security;
alter table public.teste_settings enable row level security;

drop policy if exists teste_profile_read on public.teste_profiles;
create policy teste_profile_read on public.teste_profiles
for select to authenticated using(user_id=auth.uid());

drop policy if exists teste_wallet_read on public.teste_wallets;
create policy teste_wallet_read on public.teste_wallets
for select to authenticated using(user_id=auth.uid());

drop policy if exists teste_transfer_read on public.teste_transfers;
create policy teste_transfer_read on public.teste_transfers
for select to authenticated using(sender_id=auth.uid() or recipient_id=auth.uid());

drop policy if exists teste_notification_read on public.teste_notifications;
create policy teste_notification_read on public.teste_notifications
for select to authenticated using(user_id=auth.uid());

drop policy if exists teste_notification_update on public.teste_notifications;
create policy teste_notification_update on public.teste_notifications
for update to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());

drop policy if exists teste_card_read on public.teste_cards;
create policy teste_card_read on public.teste_cards
for select to authenticated using(user_id=auth.uid());

revoke all on public.teste_settings,public.teste_profiles,public.teste_wallets,
  public.teste_transfers,public.teste_cards,public.teste_notifications
from public,anon,authenticated;

grant select on public.teste_profiles,public.teste_wallets,
  public.teste_transfers,public.teste_cards to authenticated;
grant select,update on public.teste_notifications to authenticated;

revoke all on function public.teste_generate_account_number() from public,anon,authenticated;
revoke all on function public.teste_create_user_data() from public,anon,authenticated;
revoke all on function public.teste_lookup_account(text) from public,anon,authenticated;
revoke all on function public.teste_demo_send(text,numeric,text,text,uuid) from public,anon,authenticated;
revoke all on function public.teste_get_wallet_rate() from public,anon,authenticated;
revoke all on function public.teste_demo_toggle_card(boolean) from public,anon,authenticated;

grant execute on function public.teste_lookup_account(text) to authenticated;
grant execute on function public.teste_demo_send(text,numeric,text,text,uuid) to authenticated;
grant execute on function public.teste_get_wallet_rate() to authenticated;
grant execute on function public.teste_demo_toggle_card(boolean) to authenticated;

do $realtime$
declare t text;
begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime') then
    foreach t in array array['teste_wallets','teste_transfers','teste_notifications','teste_cards'] loop
      if not exists(
        select 1 from pg_publication_tables
        where pubname='supabase_realtime' and schemaname='public' and tablename=t
      ) then
        execute format('alter publication supabase_realtime add table public.%I',t);
      end if;
    end loop;
  end if;
end
$realtime$;

commit;

-- Les comptes existants conservent leurs soldes. Les nouveaux comptes reçoivent
-- les soldes d'ouverture configurés dans teste_settings (zéro par défaut).
-- Aucun solde n'est crédité artificiellement par cette migration.
 then
    raise exception 'Saisissez un numéro de compte TESTE à 8 chiffres.';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_sender::text || p_idempotency_key::text,0));
  select * into v_existing
  from public.teste_transfers
  where sender_id=v_sender and idempotency_key=p_idempotency_key;
  if found then
    return jsonb_build_object(
      'transfer_id',v_existing.id,
      'sender_amount_minor',v_existing.sender_amount_minor,
      'recipient_amount_minor',v_existing.recipient_amount_minor,
      'sender_currency',v_existing.sender_currency,
      'recipient_currency',v_existing.recipient_currency,
      'recipient_name',v_existing.recipient_name,
      'recipient_account',v_existing.recipient_account,
      'already_processed',true
    );
  end if;

  select user_id,account_id,full_name
    into v_recipient,v_recipient_account,v_recipient_name
    from public.teste_profiles
    where account_id=v_requested_account;

  if v_recipient is null then raise exception 'Numéro de compte TESTE introuvable.'; end if;
  if v_recipient=v_sender then raise exception 'Vous ne pouvez pas vous envoyer de l’argent à vous-même.'; end if;

  select account_id,full_name into v_sender_account,v_sender_name
  from public.teste_profiles where user_id=v_sender;
  if v_sender_account is null then raise exception 'Votre compte TESTE est introuvable.'; end if;

  select usd_cdf_rate into v_rate from public.teste_settings where id=true;
  if v_rate is null or v_rate<=0 then raise exception 'Taux de conversion indisponible.'; end if;

  v_sender_minor := case
    when p_sender_currency='USD' then round(p_amount*100)::bigint
    else round(p_amount)::bigint
  end;
  if v_sender_minor<=0 then raise exception 'Montant trop petit.'; end if;

  v_recipient_minor := case
    when p_sender_currency=p_recipient_currency then v_sender_minor
    when p_sender_currency='USD' then round((v_sender_minor::numeric/100)*v_rate)::bigint
    else round((v_sender_minor::numeric/v_rate)*100)::bigint
  end;
  if v_recipient_minor<=0 then raise exception 'Montant reçu trop petit.'; end if;

  -- Crée les lignes manquantes puis verrouille les deux portefeuilles dans
  -- un ordre stable afin d'éviter les doubles dépenses concurrentes.
  insert into public.teste_wallets(user_id,currency,balance_minor)
  values(v_sender,'USD',0),(v_sender,'CDF',0),(v_recipient,'USD',0),(v_recipient,'CDF',0)
  on conflict(user_id,currency) do nothing;

  perform 1
  from public.teste_wallets
  where (user_id=v_sender and currency=p_sender_currency)
     or (user_id=v_recipient and currency=p_recipient_currency)
  order by user_id,currency
  for update;

  select balance_minor into v_sender_balance
  from public.teste_wallets
  where user_id=v_sender and currency=p_sender_currency
  for update;

  if coalesce(v_sender_balance,0)<v_sender_minor then
    raise exception 'Solde TESTE insuffisant pour effectuer cet envoi.';
  end if;

  update public.teste_wallets
  set balance_minor=balance_minor-v_sender_minor,updated_at=now()
  where user_id=v_sender and currency=p_sender_currency;

  update public.teste_wallets
  set balance_minor=balance_minor+v_recipient_minor,updated_at=now()
  where user_id=v_recipient and currency=p_recipient_currency;

  insert into public.teste_transfers(
    sender_id,recipient_id,sender_currency,recipient_currency,
    sender_amount_minor,recipient_amount_minor,rate,
    sender_account,recipient_account,sender_name,recipient_name,idempotency_key
  )
  values(
    v_sender,v_recipient,p_sender_currency,p_recipient_currency,
    v_sender_minor,v_recipient_minor,v_rate,
    v_sender_account,v_recipient_account,v_sender_name,v_recipient_name,p_idempotency_key
  )
  returning id into v_transfer;

  insert into public.teste_notifications(user_id,title,body)
  values
    (v_sender,'Envoi effectué','Votre transfert interne TESTE vers '||v_recipient_name||' a été enregistré.'),
    (v_recipient,'Argent reçu','Vous avez reçu un transfert interne TESTE de '||v_sender_name||'.');

  return jsonb_build_object(
    'transfer_id',v_transfer,
    'sender_amount_minor',v_sender_minor,
    'recipient_amount_minor',v_recipient_minor,
    'sender_currency',p_sender_currency,
    'recipient_currency',p_recipient_currency,
    'recipient_name',v_recipient_name,
    'recipient_account',v_recipient_account,
    'rate',v_rate,
    'already_processed',false
  );
end
$$;

create or replace function public.teste_get_wallet_rate()
returns numeric
language plpgsql
security definer
set search_path=public,auth,pg_temp
as $$
declare v_rate numeric(14,4);
begin
  if auth.uid() is null then raise exception 'Connectez-vous.'; end if;
  select usd_cdf_rate into v_rate from public.teste_settings where id=true;
  return v_rate;
end
$$;

create or replace function public.teste_demo_toggle_card(p_locked boolean)
returns text
language plpgsql
security definer
set search_path=public,auth,pg_temp
as $$
declare v_status text;
begin
  if auth.uid() is null then raise exception 'Connectez-vous.'; end if;
  update public.teste_cards
  set status=case when p_locked then 'locked' else 'active' end
  where user_id=auth.uid()
  returning status into v_status;
  if v_status is null then raise exception 'Carte TESTE introuvable.'; end if;
  insert into public.teste_notifications(user_id,title,body)
  values(auth.uid(),'Carte mise à jour',case when p_locked then 'Votre carte TESTE est verrouillée.' else 'Votre carte TESTE est activée.' end);
  return v_status;
end
$$;

alter table public.teste_profiles enable row level security;
alter table public.teste_wallets enable row level security;
alter table public.teste_transfers enable row level security;
alter table public.teste_notifications enable row level security;
alter table public.teste_cards enable row level security;
alter table public.teste_settings enable row level security;

drop policy if exists teste_profile_read on public.teste_profiles;
create policy teste_profile_read on public.teste_profiles
for select to authenticated using(user_id=auth.uid());

drop policy if exists teste_wallet_read on public.teste_wallets;
create policy teste_wallet_read on public.teste_wallets
for select to authenticated using(user_id=auth.uid());

drop policy if exists teste_transfer_read on public.teste_transfers;
create policy teste_transfer_read on public.teste_transfers
for select to authenticated using(sender_id=auth.uid() or recipient_id=auth.uid());

drop policy if exists teste_notification_read on public.teste_notifications;
create policy teste_notification_read on public.teste_notifications
for select to authenticated using(user_id=auth.uid());

drop policy if exists teste_notification_update on public.teste_notifications;
create policy teste_notification_update on public.teste_notifications
for update to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());

drop policy if exists teste_card_read on public.teste_cards;
create policy teste_card_read on public.teste_cards
for select to authenticated using(user_id=auth.uid());

revoke all on public.teste_settings,public.teste_profiles,public.teste_wallets,
  public.teste_transfers,public.teste_cards,public.teste_notifications
from public,anon,authenticated;

grant select on public.teste_profiles,public.teste_wallets,
  public.teste_transfers,public.teste_cards to authenticated;
grant select,update on public.teste_notifications to authenticated;

revoke all on function public.teste_generate_account_number() from public,anon,authenticated;
revoke all on function public.teste_create_user_data() from public,anon,authenticated;
revoke all on function public.teste_lookup_account(text) from public,anon,authenticated;
revoke all on function public.teste_demo_send(text,numeric,text,text,uuid) from public,anon,authenticated;
revoke all on function public.teste_get_wallet_rate() from public,anon,authenticated;
revoke all on function public.teste_demo_toggle_card(boolean) from public,anon,authenticated;

grant execute on function public.teste_lookup_account(text) to authenticated;
grant execute on function public.teste_demo_send(text,numeric,text,text,uuid) to authenticated;
grant execute on function public.teste_get_wallet_rate() to authenticated;
grant execute on function public.teste_demo_toggle_card(boolean) to authenticated;

do $realtime$
declare t text;
begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime') then
    foreach t in array array['teste_wallets','teste_transfers','teste_notifications','teste_cards'] loop
      if not exists(
        select 1 from pg_publication_tables
        where pubname='supabase_realtime' and schemaname='public' and tablename=t
      ) then
        execute format('alter publication supabase_realtime add table public.%I',t);
      end if;
    end loop;
  end if;
end
$realtime$;

commit;

-- Les comptes existants conservent leurs soldes. Les nouveaux comptes reçoivent
-- les soldes d'ouverture configurés dans teste_settings (zéro par défaut).
-- Aucun solde n'est crédité artificiellement par cette migration.
