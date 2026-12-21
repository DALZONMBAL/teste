-- TESTE — demandes de cartes physiques
-- À exécuter dans Supabase SQL Editor du projet TESTE.

create table if not exists public.teste_card_orders (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  full_name text not null,
  account_id text not null,
  status text not null default 'pending'
    check (status in ('pending','reviewing','approved','production','shipped','delivered','rejected')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists teste_card_orders_user_created_idx
  on public.teste_card_orders (user_id, created_at desc);

create unique index if not exists teste_card_orders_one_active_per_user
  on public.teste_card_orders (user_id)
  where status in ('pending','reviewing','approved','production','shipped');

alter table public.teste_card_orders enable row level security;

grant select, insert on public.teste_card_orders to authenticated;

drop policy if exists "Users can view their own TESTE card orders" on public.teste_card_orders;
create policy "Users can view their own TESTE card orders"
  on public.teste_card_orders
  for select
  to authenticated
  using (auth.uid() = user_id);

drop policy if exists "Users can request their own TESTE physical card" on public.teste_card_orders;
create policy "Users can request their own TESTE physical card"
  on public.teste_card_orders
  for insert
  to authenticated
  with check (
    auth.uid() = user_id
    and status = 'pending'
    and length(trim(full_name)) between 2 and 120
    and account_id ~ '^[0-9]{8}$'
  );

-- Les changements de statut restent réservés à l'administration via un canal sécurisé.


-- Super Admin : consultation de toutes les commandes de cartes physiques.
drop policy if exists "Super admins can view all TESTE card orders" on public.teste_card_orders;
create policy "Super admins can view all TESTE card orders"
  on public.teste_card_orders
  for select
  to authenticated
  using ((auth.jwt() -> 'app_metadata' ->> 'role') = 'super_admin');

