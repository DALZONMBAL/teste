-- TESTE — Récompenses promotionnelles, parrainage, codes promo et demandes de certification.
-- Les crédits ci-dessous sont des bonus internes NON RETIRABLES. Ils ne sont pas des dépôts
-- bancaires, ne représentent pas de l'argent liquide et ne peuvent pas être transférés.
begin;

create table if not exists public.teste_reward_ledger (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references auth.users(id) on delete cascade,
 amount_units bigint not null check(amount_units > 0),
 reason text not null check(reason in ('referral','referral_welcome','promo','identity')),
 status text not null default 'credited' check(status in ('credited','reversed')),
 reference text not null unique,
 created_at timestamptz not null default now()
);
create index if not exists teste_reward_ledger_user_created on public.teste_reward_ledger(user_id,created_at desc);

create table if not exists public.teste_referrals (
 id uuid primary key default gen_random_uuid(),
 referrer_id uuid not null references auth.users(id) on delete cascade,
 referred_id uuid not null unique references auth.users(id) on delete cascade,
 status text not null default 'qualified' check(status in ('qualified','rejected')),
 created_at timestamptz not null default now(),
 check(referrer_id <> referred_id)
);

create table if not exists public.teste_promo_codes (
 code text primary key check(code ~ '^[A-Z0-9_-]{4,40}$'),
 amount_units bigint not null default 100 check(amount_units > 0),
 max_redemptions integer not null default 100 check(max_redemptions between 1 and 10000),
 redemption_count integer not null default 0 check(redemption_count >= 0),
 active boolean not null default true,
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now()
);
create table if not exists public.teste_promo_redemptions (
 id uuid primary key default gen_random_uuid(),
 code text not null references public.teste_promo_codes(code),
 user_id uuid not null references auth.users(id) on delete cascade,
 created_at timestamptz not null default now(),
 unique(code,user_id)
);

create table if not exists public.teste_identity_requests (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references auth.users(id) on delete cascade,
 document_type text not null check(document_type in ('national_id','voter_card','passport','driving_license','other')),
 status text not null default 'pending' check(status in ('pending','approved','rejected')),
 created_at timestamptz not null default now(),
 reviewed_at timestamptz,
 reviewed_by uuid references auth.users(id)
);
create unique index if not exists teste_identity_one_pending_per_user on public.teste_identity_requests(user_id) where status='pending';

create table if not exists public.teste_certified_accounts (
 user_id uuid primary key references auth.users(id) on delete cascade,
 certified_at timestamptz not null default now(),
 certified_by uuid not null references auth.users(id),
 identity_request_id uuid not null unique references public.teste_identity_requests(id)
);

alter table public.teste_reward_ledger enable row level security;
alter table public.teste_referrals enable row level security;
alter table public.teste_promo_codes enable row level security;
alter table public.teste_promo_redemptions enable row level security;
alter table public.teste_identity_requests enable row level security;
alter table public.teste_certified_accounts enable row level security;

drop policy if exists teste_reward_own_read on public.teste_reward_ledger;
create policy teste_reward_own_read on public.teste_reward_ledger for select to authenticated using(user_id=auth.uid() or (auth.jwt()->'app_metadata'->>'role')='super_admin');
drop policy if exists teste_referrals_admin_read on public.teste_referrals;
create policy teste_referrals_admin_read on public.teste_referrals for select to authenticated using(referrer_id=auth.uid() or referred_id=auth.uid() or (auth.jwt()->'app_metadata'->>'role')='super_admin');
drop policy if exists teste_identity_own_read on public.teste_identity_requests;
create policy teste_identity_own_read on public.teste_identity_requests for select to authenticated using(user_id=auth.uid() or (auth.jwt()->'app_metadata'->>'role')='super_admin');
drop policy if exists teste_certified_own_read on public.teste_certified_accounts;
create policy teste_certified_own_read on public.teste_certified_accounts for select to authenticated using(user_id=auth.uid() or (auth.jwt()->'app_metadata'->>'role')='super_admin');
revoke all on public.teste_reward_ledger,public.teste_referrals,public.teste_promo_codes,public.teste_promo_redemptions,public.teste_identity_requests,public.teste_certified_accounts from public,anon,authenticated;
grant select on public.teste_reward_ledger,public.teste_referrals,public.teste_identity_requests,public.teste_certified_accounts to authenticated;

create or replace function public.teste_register_referral(p_referral_code text)
returns text language plpgsql security definer set search_path=public,auth,pg_temp as $$
declare v_user uuid:=auth.uid(); v_referrer uuid; v_existing uuid;
begin
 if v_user is null then raise exception 'Connectez-vous.'; end if;
 select user_id into v_referrer from public.teste_profiles where account_id=regexp_replace(coalesce(p_referral_code,''),'\s','','g');
 if v_referrer is null then raise exception 'Code de parrainage introuvable.'; end if;
 if v_referrer=v_user then raise exception 'Vous ne pouvez pas vous parrainer vous-même.'; end if;
 select referrer_id into v_existing from public.teste_referrals where referred_id=v_user;
 if v_existing is not null then return 'Parrainage déjà enregistré.'; end if;
 insert into public.teste_referrals(referrer_id,referred_id) values(v_referrer,v_user) on conflict(referred_id) do nothing;
 if found then
   insert into public.teste_reward_ledger(user_id,amount_units,reason,reference)
   values(v_referrer,100,'referral','REFERRAL-PARRAIN-'||v_user::text),
         (v_user,100,'referral_welcome','REFERRAL-FILLEUL-'||v_user::text)
   on conflict(reference) do nothing;
 end if;
 return 'Parrainage enregistré.';
end $$;

create or replace function public.teste_redeem_promo(p_code text)
returns text language plpgsql security definer set search_path=public,auth,pg_temp as $$
declare v_user uuid:=auth.uid(); v_code public.teste_promo_codes%rowtype;
begin
 if v_user is null then raise exception 'Connectez-vous.'; end if;
 select * into v_code from public.teste_promo_codes where code=upper(trim(coalesce(p_code,''))) for update;
 if not found or not v_code.active then raise exception 'Code promo invalide ou désactivé.'; end if;
 if v_code.redemption_count>=v_code.max_redemptions then raise exception 'Ce code a atteint sa limite.'; end if;
 insert into public.teste_promo_redemptions(code,user_id) values(v_code.code,v_user);
 update public.teste_promo_codes set redemption_count=redemption_count+1 where code=v_code.code;
 insert into public.teste_reward_ledger(user_id,amount_units,reason,reference)
 values(v_user,v_code.amount_units,'promo','PROMO-'||v_code.code||'-'||v_user::text);
 return 'Code utilisé.';
exception when unique_violation then raise exception 'Vous avez déjà utilisé ce code.';
end $$;

create or replace function public.teste_submit_identity_request(p_document_type text)
returns uuid language plpgsql security definer set search_path=public,auth,pg_temp as $$
declare v_id uuid;
begin
 if auth.uid() is null then raise exception 'Connectez-vous.'; end if;
 if p_document_type not in ('national_id','voter_card','passport','driving_license','other') then raise exception 'Type de document invalide.'; end if;
 insert into public.teste_identity_requests(user_id,document_type) values(auth.uid(),p_document_type) returning id into v_id;
 return v_id;
end $$;

create or replace function public.teste_admin_create_promo(p_code text,p_max_redemptions integer)
returns text language plpgsql security definer set search_path=public,auth,pg_temp as $$
declare v_code text:=upper(trim(coalesce(p_code,'')));
begin
 if auth.uid() is null or coalesce(auth.jwt()->'app_metadata'->>'role','')<>'super_admin' then raise exception 'Accès réservé au Super Admin.'; end if;
 if v_code !~ '^[A-Z0-9_-]{4,40}$' then raise exception 'Code invalide : 4 à 40 caractères A-Z, 0-9, tiret ou souligné.'; end if;
 if p_max_redemptions not between 1 and 10000 then raise exception 'Limite invalide.'; end if;
 insert into public.teste_promo_codes(code,amount_units,max_redemptions,created_by) values(v_code,100,p_max_redemptions,auth.uid());
 return v_code;
exception when unique_violation then raise exception 'Ce code existe déjà.';
end $$;

create or replace function public.teste_admin_review_identity(p_request_id uuid,p_decision text)
returns text language plpgsql security definer set search_path=public,auth,pg_temp as $$
declare v_request public.teste_identity_requests%rowtype;
begin
 if auth.uid() is null or coalesce(auth.jwt()->'app_metadata'->>'role','')<>'super_admin' then raise exception 'Accès réservé au Super Admin.'; end if;
 if p_decision not in ('approved','rejected') then raise exception 'Décision invalide.'; end if;
 select * into v_request from public.teste_identity_requests where id=p_request_id for update;
 if not found or v_request.status<>'pending' then raise exception 'Demande introuvable ou déjà traitée.'; end if;
 update public.teste_identity_requests set status=p_decision,reviewed_at=now(),reviewed_by=auth.uid() where id=p_request_id;
 if p_decision='approved' then
   insert into public.teste_certified_accounts(user_id,certified_by,identity_request_id) values(v_request.user_id,auth.uid(),v_request.id) on conflict(user_id) do nothing;
   insert into public.teste_reward_ledger(user_id,amount_units,reason,reference) values(v_request.user_id,200,'identity','IDENTITY-'||v_request.user_id::text) on conflict(reference) do nothing;
   insert into public.teste_notifications(user_id,title,body) values(v_request.user_id,'Compte certifié','Votre compte TESTE a été certifié après vérification administrative. Un bonus promotionnel de 2 USD a été ajouté.');
 else
   insert into public.teste_notifications(user_id,title,body) values(v_request.user_id,'Demande de certification refusée','Votre demande de certification n’a pas été approuvée. Contactez le support TESTE pour connaître la suite.');
 end if;
 return p_decision;
end $$;

revoke all on function public.teste_register_referral(text),public.teste_redeem_promo(text),public.teste_submit_identity_request(text),public.teste_admin_create_promo(text,integer),public.teste_admin_review_identity(uuid,text) from public,anon;
grant execute on function public.teste_register_referral(text),public.teste_redeem_promo(text),public.teste_submit_identity_request(text),public.teste_admin_create_promo(text,integer),public.teste_admin_review_identity(uuid,text) to authenticated;

do $$ declare t text; begin
 if exists(select 1 from pg_publication where pubname='supabase_realtime') then
  foreach t in array array['teste_reward_ledger','teste_identity_requests','teste_referrals'] loop
   if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename=t) then execute format('alter publication supabase_realtime add table public.%I',t); end if;
  end loop;
 end if;
end $$;
commit;
