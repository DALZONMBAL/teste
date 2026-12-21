-- TESTE : demandes Mobile Money avec réservation et restitution atomique du solde.
-- À exécuter dans Supabase SQL Editor après la migration internal_accounts.sql.
begin;

create table if not exists public.teste_mobile_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete restrict,
  operator text not null check (operator in ('mpesa','airtel','orange','afrimoney')),
  phone_number text not null check (phone_number ~ '^\+?[0-9]{9,15}),
  currency text not null check (currency in ('USD','CDF')),
  amount_minor bigint not null check (amount_minor > 0),
  status text not null default 'pending'
    check (status in ('pending','processing','completed','rejected','cancelled')),
  idempotency_key uuid not null,
  external_reference text,
  admin_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  processed_at timestamptz,
  unique(user_id,idempotency_key)
);
create index if not exists teste_mobile_requests_user_created_idx
  on public.teste_mobile_requests(user_id,created_at desc);
create index if not exists teste_mobile_requests_status_created_idx
  on public.teste_mobile_requests(status,created_at);

alter table public.teste_mobile_requests enable row level security;
drop policy if exists teste_mobile_request_read_own on public.teste_mobile_requests;
create policy teste_mobile_request_read_own on public.teste_mobile_requests
  for select to authenticated using (user_id=auth.uid());
revoke all on public.teste_mobile_requests from public,anon,authenticated;
grant select on public.teste_mobile_requests to authenticated;

create or replace function public.teste_mobile_request_create(
  p_operator text,
  p_phone_number text,
  p_amount numeric,
  p_currency text,
  p_idempotency_key uuid
) returns jsonb
language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_user uuid := auth.uid();
  v_phone text := regexp_replace(coalesce(p_phone_number,''),'[[:space:]().-]','','g');
  v_minor bigint;
  v_balance bigint;
  v_existing public.teste_mobile_requests%rowtype;
  v_request public.teste_mobile_requests%rowtype;
begin
  if v_user is null then raise exception 'Connectez-vous pour continuer.'; end if;
  if p_operator not in ('mpesa','airtel','orange','afrimoney') then raise exception 'Opérateur invalide.'; end if;
  if v_phone !~ '^\\+?[0-9]{9,15}$' then raise exception 'Numéro de portefeuille mobile invalide.'; end if;
  if p_currency not in ('USD','CDF') then raise exception 'Devise invalide.'; end if;
  if p_amount is null or p_amount<=0 or p_amount>1000000 then raise exception 'Montant invalide.'; end if;
  if p_idempotency_key is null then raise exception 'Clé de sécurité manquante.'; end if;
  if p_currency='USD' and p_amount*100<>round(p_amount*100) then raise exception 'Maximum deux décimales pour USD.'; end if;
  if p_currency='CDF' and p_amount<>round(p_amount) then raise exception 'Le montant CDF doit être entier.'; end if;
  v_minor := case when p_currency='USD' then round(p_amount*100)::bigint else round(p_amount)::bigint end;
  perform pg_advisory_xact_lock(hashtextextended(v_user::text||p_idempotency_key::text,0));
  select * into v_existing from public.teste_mobile_requests
    where user_id=v_user and idempotency_key=p_idempotency_key;
  if found then
    return jsonb_build_object('request_id',v_existing.id,'amount_minor',v_existing.amount_minor,
      'currency',v_existing.currency,'status',v_existing.status,'already_processed',true);
  end if;
  insert into public.teste_wallets(user_id,currency,balance_minor)
    values(v_user,p_currency,0) on conflict(user_id,currency) do nothing;
  select balance_minor into v_balance from public.teste_wallets
    where user_id=v_user and currency=p_currency for update;
  if coalesce(v_balance,0)<v_minor then raise exception 'Solde disponible insuffisant.'; end if;
  update public.teste_wallets set balance_minor=balance_minor-v_minor,updated_at=now()
    where user_id=v_user and currency=p_currency;
  insert into public.teste_mobile_requests(user_id,operator,phone_number,currency,amount_minor,idempotency_key)
    values(v_user,p_operator,v_phone,p_currency,v_minor,p_idempotency_key)
    returning * into v_request;
  insert into public.teste_notifications(user_id,title,body)
    values(v_user,'Demande Mobile Money reçue','Votre demande a été enregistrée. Le montant est réservé pendant son traitement.');
  return jsonb_build_object('request_id',v_request.id,'amount_minor',v_request.amount_minor,
    'currency',v_request.currency,'status',v_request.status,'already_processed',false);
end $$;

create or replace function public.teste_mobile_request_cancel(p_request_id uuid)
returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_user uuid := auth.uid();
  v_req public.teste_mobile_requests%rowtype;
begin
  if v_user is null then raise exception 'Connectez-vous.'; end if;
  select * into v_req from public.teste_mobile_requests
    where id=p_request_id and user_id=v_user for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if v_req.status<>'pending' then raise exception 'Cette demande ne peut plus être annulée depuis votre espace.'; end if;
  update public.teste_mobile_requests set status='cancelled',updated_at=now(),processed_at=now()
    where id=v_req.id and status='pending';
  if not found then raise exception 'La demande a déjà changé de statut.'; end if;
  update public.teste_wallets set balance_minor=balance_minor+v_req.amount_minor,updated_at=now()
    where user_id=v_user and currency=v_req.currency;
  insert into public.teste_notifications(user_id,title,body)
    values(v_user,'Demande annulée','Le montant réservé a été restitué à votre solde.');
  return jsonb_build_object('request_id',v_req.id,'status','cancelled','refunded_minor',v_req.amount_minor);
end $$;

create or replace function public.teste_mobile_admin_list()
returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare v_result jsonb;
begin
  if coalesce(auth.jwt()->'app_metadata'->>'role','') not in ('admin','super_admin') then
    raise exception 'Accès administrateur requis.';
  end if;
  select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc),'[]'::jsonb) into v_result
  from (
    select r.id,r.operator,r.phone_number,r.currency,r.amount_minor,r.status,r.external_reference,
      r.created_at,p.full_name
    from public.teste_mobile_requests r
    left join public.teste_profiles p on p.user_id=r.user_id
    where r.status in ('pending','processing')
    order by r.created_at asc limit 200
  ) q;
  return v_result;
end $$;

create or replace function public.teste_mobile_admin_update(
  p_request_id uuid,
  p_status text,
  p_external_reference text default null
) returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_req public.teste_mobile_requests%rowtype;
  v_ref text := nullif(trim(coalesce(p_external_reference,'')),'');
begin
  if coalesce(auth.jwt()->'app_metadata'->>'role','') not in ('admin','super_admin') then
    raise exception 'Accès administrateur requis.';
  end if;
  if p_status not in ('processing','completed','rejected') then raise exception 'Statut invalide.'; end if;
  select * into v_req from public.teste_mobile_requests where id=p_request_id for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if p_status='processing' and v_req.status<>'pending' then raise exception 'Cette demande n’est plus en attente.'; end if;
  if p_status='completed' and v_req.status<>'processing' then raise exception 'La demande doit être en traitement.'; end if;
  if p_status='completed' and v_ref is null then raise exception 'La référence opérateur est obligatoire pour confirmer.'; end if;
  if p_status='rejected' and v_req.status not in ('pending','processing') then raise exception 'Cette demande est déjà clôturée.'; end if;
  update public.teste_mobile_requests
    set status=p_status,external_reference=case when p_status='completed' then v_ref else external_reference end,
        updated_at=now(),processed_at=case when p_status in ('completed','rejected') then now() else processed_at end
    where id=v_req.id;
  if p_status='rejected' then
    update public.teste_wallets set balance_minor=balance_minor+v_req.amount_minor,updated_at=now()
      where user_id=v_req.user_id and currency=v_req.currency;
    insert into public.teste_notifications(user_id,title,body)
      values(v_req.user_id,'Demande refusée','La demande n’a pas abouti. Le montant réservé a été restitué à votre solde.');
  elsif p_status='completed' then
    insert into public.teste_notifications(user_id,title,body)
      values(v_req.user_id,'Transfert confirmé','Votre transfert Mobile Money est confirmé. Référence : '||v_ref);
  else
    insert into public.teste_notifications(user_id,title,body)
      values(v_req.user_id,'Demande en traitement','Votre demande Mobile Money est prise en charge.');
  end if;
  return jsonb_build_object('request_id',v_req.id,'status',p_status);
end $$;

revoke all on function public.teste_mobile_request_create(text,text,numeric,text,uuid) from public,anon,authenticated;
revoke all on function public.teste_mobile_request_cancel(uuid) from public,anon,authenticated;
revoke all on function public.teste_mobile_admin_list() from public,anon,authenticated;
revoke all on function public.teste_mobile_admin_update(uuid,text,text) from public,anon,authenticated;
grant execute on function public.teste_mobile_request_create(text,text,numeric,text,uuid) to authenticated;
grant execute on function public.teste_mobile_request_cancel(uuid) to authenticated;
grant execute on function public.teste_mobile_admin_list() to authenticated;
grant execute on function public.teste_mobile_admin_update(uuid,text,text) to authenticated;

do $realtime$
begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime')
     and not exists(select 1 from pg_publication_tables where pubname='supabase_realtime'
       and schemaname='public' and tablename='teste_mobile_requests') then
    alter publication supabase_realtime add table public.teste_mobile_requests;
  end if;
end
$realtime$;
commit;
),
  currency text not null check (currency in ('USD','CDF')),
  amount_minor bigint not null check (amount_minor > 0),
  status text not null default 'pending'
    check (status in ('pending','processing','completed','rejected','cancelled')),
  idempotency_key uuid not null,
  external_reference text,
  admin_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  processed_at timestamptz,
  unique(user_id,idempotency_key)
);
create index if not exists teste_mobile_requests_user_created_idx
  on public.teste_mobile_requests(user_id,created_at desc);
create index if not exists teste_mobile_requests_status_created_idx
  on public.teste_mobile_requests(status,created_at);

alter table public.teste_mobile_requests enable row level security;
drop policy if exists teste_mobile_request_read_own on public.teste_mobile_requests;
create policy teste_mobile_request_read_own on public.teste_mobile_requests
  for select to authenticated using (user_id=auth.uid());
revoke all on public.teste_mobile_requests from public,anon,authenticated;
grant select on public.teste_mobile_requests to authenticated;

create or replace function public.teste_mobile_request_create(
  p_operator text,
  p_phone_number text,
  p_amount numeric,
  p_currency text,
  p_idempotency_key uuid
) returns jsonb
language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_user uuid := auth.uid();
  v_phone text := regexp_replace(coalesce(p_phone_number,''),'[[:space:]().-]','','g');
  v_minor bigint;
  v_balance bigint;
  v_existing public.teste_mobile_requests%rowtype;
  v_request public.teste_mobile_requests%rowtype;
begin
  if v_user is null then raise exception 'Connectez-vous pour continuer.'; end if;
  if p_operator not in ('mpesa','airtel','orange','afrimoney') then raise exception 'Opérateur invalide.'; end if;
  if v_phone !~ '^\+?[0-9]{9,15} then raise exception 'Numéro de portefeuille mobile invalide.'; end if;
  if p_currency not in ('USD','CDF') then raise exception 'Devise invalide.'; end if;
  if p_amount is null or p_amount<=0 or p_amount>1000000 then raise exception 'Montant invalide.'; end if;
  if p_idempotency_key is null then raise exception 'Clé de sécurité manquante.'; end if;
  if p_currency='USD' and p_amount*100<>round(p_amount*100) then raise exception 'Maximum deux décimales pour USD.'; end if;
  if p_currency='CDF' and p_amount<>round(p_amount) then raise exception 'Le montant CDF doit être entier.'; end if;
  v_minor := case when p_currency='USD' then round(p_amount*100)::bigint else round(p_amount)::bigint end;
  perform pg_advisory_xact_lock(hashtextextended(v_user::text||p_idempotency_key::text,0));
  select * into v_existing from public.teste_mobile_requests
    where user_id=v_user and idempotency_key=p_idempotency_key;
  if found then
    return jsonb_build_object('request_id',v_existing.id,'amount_minor',v_existing.amount_minor,
      'currency',v_existing.currency,'status',v_existing.status,'already_processed',true);
  end if;
  insert into public.teste_wallets(user_id,currency,balance_minor)
    values(v_user,p_currency,0) on conflict(user_id,currency) do nothing;
  select balance_minor into v_balance from public.teste_wallets
    where user_id=v_user and currency=p_currency for update;
  if coalesce(v_balance,0)<v_minor then raise exception 'Solde disponible insuffisant.'; end if;
  update public.teste_wallets set balance_minor=balance_minor-v_minor,updated_at=now()
    where user_id=v_user and currency=p_currency;
  insert into public.teste_mobile_requests(user_id,operator,phone_number,currency,amount_minor,idempotency_key)
    values(v_user,p_operator,v_phone,p_currency,v_minor,p_idempotency_key)
    returning * into v_request;
  insert into public.teste_notifications(user_id,title,body)
    values(v_user,'Demande Mobile Money reçue','Votre demande a été enregistrée. Le montant est réservé pendant son traitement.');
  return jsonb_build_object('request_id',v_request.id,'amount_minor',v_request.amount_minor,
    'currency',v_request.currency,'status',v_request.status,'already_processed',false);
end $$;

create or replace function public.teste_mobile_request_cancel(p_request_id uuid)
returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_user uuid := auth.uid();
  v_req public.teste_mobile_requests%rowtype;
begin
  if v_user is null then raise exception 'Connectez-vous.'; end if;
  select * into v_req from public.teste_mobile_requests
    where id=p_request_id and user_id=v_user for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if v_req.status<>'pending' then raise exception 'Cette demande ne peut plus être annulée depuis votre espace.'; end if;
  update public.teste_mobile_requests set status='cancelled',updated_at=now(),processed_at=now()
    where id=v_req.id and status='pending';
  if not found then raise exception 'La demande a déjà changé de statut.'; end if;
  update public.teste_wallets set balance_minor=balance_minor+v_req.amount_minor,updated_at=now()
    where user_id=v_user and currency=v_req.currency;
  insert into public.teste_notifications(user_id,title,body)
    values(v_user,'Demande annulée','Le montant réservé a été restitué à votre solde.');
  return jsonb_build_object('request_id',v_req.id,'status','cancelled','refunded_minor',v_req.amount_minor);
end $$;

create or replace function public.teste_mobile_admin_list()
returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare v_result jsonb;
begin
  if coalesce(auth.jwt()->'app_metadata'->>'role','') not in ('admin','super_admin') then
    raise exception 'Accès administrateur requis.';
  end if;
  select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc),'[]'::jsonb) into v_result
  from (
    select r.id,r.operator,r.phone_number,r.currency,r.amount_minor,r.status,r.external_reference,
      r.created_at,p.full_name
    from public.teste_mobile_requests r
    left join public.teste_profiles p on p.user_id=r.user_id
    where r.status in ('pending','processing')
    order by r.created_at asc limit 200
  ) q;
  return v_result;
end $$;

create or replace function public.teste_mobile_admin_update(
  p_request_id uuid,
  p_status text,
  p_external_reference text default null
) returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_req public.teste_mobile_requests%rowtype;
  v_ref text := nullif(trim(coalesce(p_external_reference,'')),'');
begin
  if coalesce(auth.jwt()->'app_metadata'->>'role','') not in ('admin','super_admin') then
    raise exception 'Accès administrateur requis.';
  end if;
  if p_status not in ('processing','completed','rejected') then raise exception 'Statut invalide.'; end if;
  select * into v_req from public.teste_mobile_requests where id=p_request_id for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if p_status='processing' and v_req.status<>'pending' then raise exception 'Cette demande n’est plus en attente.'; end if;
  if p_status='completed' and v_req.status<>'processing' then raise exception 'La demande doit être en traitement.'; end if;
  if p_status='completed' and v_ref is null then raise exception 'La référence opérateur est obligatoire pour confirmer.'; end if;
  if p_status='rejected' and v_req.status not in ('pending','processing') then raise exception 'Cette demande est déjà clôturée.'; end if;
  update public.teste_mobile_requests
    set status=p_status,external_reference=case when p_status='completed' then v_ref else external_reference end,
        updated_at=now(),processed_at=case when p_status in ('completed','rejected') then now() else processed_at end
    where id=v_req.id;
  if p_status='rejected' then
    update public.teste_wallets set balance_minor=balance_minor+v_req.amount_minor,updated_at=now()
      where user_id=v_req.user_id and currency=v_req.currency;
    insert into public.teste_notifications(user_id,title,body)
      values(v_req.user_id,'Demande refusée','La demande n’a pas abouti. Le montant réservé a été restitué à votre solde.');
  elsif p_status='completed' then
    insert into public.teste_notifications(user_id,title,body)
      values(v_req.user_id,'Transfert confirmé','Votre transfert Mobile Money est confirmé. Référence : '||v_ref);
  else
    insert into public.teste_notifications(user_id,title,body)
      values(v_req.user_id,'Demande en traitement','Votre demande Mobile Money est prise en charge.');
  end if;
  return jsonb_build_object('request_id',v_req.id,'status',p_status);
end $$;

revoke all on function public.teste_mobile_request_create(text,text,numeric,text,uuid) from public,anon,authenticated;
revoke all on function public.teste_mobile_request_cancel(uuid) from public,anon,authenticated;
revoke all on function public.teste_mobile_admin_list() from public,anon,authenticated;
revoke all on function public.teste_mobile_admin_update(uuid,text,text) from public,anon,authenticated;
grant execute on function public.teste_mobile_request_create(text,text,numeric,text,uuid) to authenticated;
grant execute on function public.teste_mobile_request_cancel(uuid) to authenticated;
grant execute on function public.teste_mobile_admin_list() to authenticated;
grant execute on function public.teste_mobile_admin_update(uuid,text,text) to authenticated;

do $realtime$
begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime')
     and not exists(select 1 from pg_publication_tables where pubname='supabase_realtime'
       and schemaname='public' and tablename='teste_mobile_requests') then
    alter publication supabase_realtime add table public.teste_mobile_requests;
  end if;
end
$realtime$;
commit;
 then raise exception 'Numéro de portefeuille mobile invalide.'; end if;
  if p_currency not in ('USD','CDF') then raise exception 'Devise invalide.'; end if;
  if p_amount is null or p_amount<=0 or p_amount>1000000 then raise exception 'Montant invalide.'; end if;
  if p_idempotency_key is null then raise exception 'Clé de sécurité manquante.'; end if;
  if p_currency='USD' and p_amount*100<>round(p_amount*100) then raise exception 'Maximum deux décimales pour USD.'; end if;
  if p_currency='CDF' and p_amount<>round(p_amount) then raise exception 'Le montant CDF doit être entier.'; end if;
  v_minor := case when p_currency='USD' then round(p_amount*100)::bigint else round(p_amount)::bigint end;
  perform pg_advisory_xact_lock(hashtextextended(v_user::text||p_idempotency_key::text,0));
  select * into v_existing from public.teste_mobile_requests
    where user_id=v_user and idempotency_key=p_idempotency_key;
  if found then
    return jsonb_build_object('request_id',v_existing.id,'amount_minor',v_existing.amount_minor,
      'currency',v_existing.currency,'status',v_existing.status,'already_processed',true);
  end if;
  insert into public.teste_wallets(user_id,currency,balance_minor)
    values(v_user,p_currency,0) on conflict(user_id,currency) do nothing;
  select balance_minor into v_balance from public.teste_wallets
    where user_id=v_user and currency=p_currency for update;
  if coalesce(v_balance,0)<v_minor then raise exception 'Solde disponible insuffisant.'; end if;
  update public.teste_wallets set balance_minor=balance_minor-v_minor,updated_at=now()
    where user_id=v_user and currency=p_currency;
  insert into public.teste_mobile_requests(user_id,operator,phone_number,currency,amount_minor,idempotency_key)
    values(v_user,p_operator,v_phone,p_currency,v_minor,p_idempotency_key)
    returning * into v_request;
  insert into public.teste_notifications(user_id,title,body)
    values(v_user,'Demande Mobile Money reçue','Votre demande a été enregistrée. Le montant est réservé pendant son traitement.');
  return jsonb_build_object('request_id',v_request.id,'amount_minor',v_request.amount_minor,
    'currency',v_request.currency,'status',v_request.status,'already_processed',false);
end $$;

create or replace function public.teste_mobile_request_cancel(p_request_id uuid)
returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_user uuid := auth.uid();
  v_req public.teste_mobile_requests%rowtype;
begin
  if v_user is null then raise exception 'Connectez-vous.'; end if;
  select * into v_req from public.teste_mobile_requests
    where id=p_request_id and user_id=v_user for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if v_req.status<>'pending' then raise exception 'Cette demande ne peut plus être annulée depuis votre espace.'; end if;
  update public.teste_mobile_requests set status='cancelled',updated_at=now(),processed_at=now()
    where id=v_req.id and status='pending';
  if not found then raise exception 'La demande a déjà changé de statut.'; end if;
  update public.teste_wallets set balance_minor=balance_minor+v_req.amount_minor,updated_at=now()
    where user_id=v_user and currency=v_req.currency;
  insert into public.teste_notifications(user_id,title,body)
    values(v_user,'Demande annulée','Le montant réservé a été restitué à votre solde.');
  return jsonb_build_object('request_id',v_req.id,'status','cancelled','refunded_minor',v_req.amount_minor);
end $$;

create or replace function public.teste_mobile_admin_list()
returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare v_result jsonb;
begin
  if coalesce(auth.jwt()->'app_metadata'->>'role','') not in ('admin','super_admin') then
    raise exception 'Accès administrateur requis.';
  end if;
  select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc),'[]'::jsonb) into v_result
  from (
    select r.id,r.operator,r.phone_number,r.currency,r.amount_minor,r.status,r.external_reference,
      r.created_at,p.full_name
    from public.teste_mobile_requests r
    left join public.teste_profiles p on p.user_id=r.user_id
    where r.status in ('pending','processing')
    order by r.created_at asc limit 200
  ) q;
  return v_result;
end $$;

create or replace function public.teste_mobile_admin_update(
  p_request_id uuid,
  p_status text,
  p_external_reference text default null
) returns jsonb language plpgsql security definer
set search_path=public,auth,pg_temp
as $$
declare
  v_req public.teste_mobile_requests%rowtype;
  v_ref text := nullif(trim(coalesce(p_external_reference,'')),'');
begin
  if coalesce(auth.jwt()->'app_metadata'->>'role','') not in ('admin','super_admin') then
    raise exception 'Accès administrateur requis.';
  end if;
  if p_status not in ('processing','completed','rejected') then raise exception 'Statut invalide.'; end if;
  select * into v_req from public.teste_mobile_requests where id=p_request_id for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if p_status='processing' and v_req.status<>'pending' then raise exception 'Cette demande n’est plus en attente.'; end if;
  if p_status='completed' and v_req.status<>'processing' then raise exception 'La demande doit être en traitement.'; end if;
  if p_status='completed' and v_ref is null then raise exception 'La référence opérateur est obligatoire pour confirmer.'; end if;
  if p_status='rejected' and v_req.status not in ('pending','processing') then raise exception 'Cette demande est déjà clôturée.'; end if;
  update public.teste_mobile_requests
    set status=p_status,external_reference=case when p_status='completed' then v_ref else external_reference end,
        updated_at=now(),processed_at=case when p_status in ('completed','rejected') then now() else processed_at end
    where id=v_req.id;
  if p_status='rejected' then
    update public.teste_wallets set balance_minor=balance_minor+v_req.amount_minor,updated_at=now()
      where user_id=v_req.user_id and currency=v_req.currency;
    insert into public.teste_notifications(user_id,title,body)
      values(v_req.user_id,'Demande refusée','La demande n’a pas abouti. Le montant réservé a été restitué à votre solde.');
  elsif p_status='completed' then
    insert into public.teste_notifications(user_id,title,body)
      values(v_req.user_id,'Transfert confirmé','Votre transfert Mobile Money est confirmé. Référence : '||v_ref);
  else
    insert into public.teste_notifications(user_id,title,body)
      values(v_req.user_id,'Demande en traitement','Votre demande Mobile Money est prise en charge.');
  end if;
  return jsonb_build_object('request_id',v_req.id,'status',p_status);
end $$;

revoke all on function public.teste_mobile_request_create(text,text,numeric,text,uuid) from public,anon,authenticated;
revoke all on function public.teste_mobile_request_cancel(uuid) from public,anon,authenticated;
revoke all on function public.teste_mobile_admin_list() from public,anon,authenticated;
revoke all on function public.teste_mobile_admin_update(uuid,text,text) from public,anon,authenticated;
grant execute on function public.teste_mobile_request_create(text,text,numeric,text,uuid) to authenticated;
grant execute on function public.teste_mobile_request_cancel(uuid) to authenticated;
grant execute on function public.teste_mobile_admin_list() to authenticated;
grant execute on function public.teste_mobile_admin_update(uuid,text,text) to authenticated;

do $realtime$
begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime')
     and not exists(select 1 from pg_publication_tables where pubname='supabase_realtime'
       and schemaname='public' and tablename='teste_mobile_requests') then
    alter publication supabase_realtime add table public.teste_mobile_requests;
  end if;
end
$realtime$;
commit;
