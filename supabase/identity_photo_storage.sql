-- TESTE — Extension sécurisée des demandes de certification avec photo du document.
-- À exécuter APRÈS rewards_referrals_identity.sql.
-- Les photos restent dans un bucket privé et ne sont jamais accessibles par URL publique.
-- N'activer ce flux que pour des utilisateurs légalement autorisés à fournir une pièce d'identité.
begin;

alter table public.teste_identity_requests
  add column if not exists photo_path text,
  add column if not exists photo_uploaded_at timestamptz;

-- Bucket privé : 5 Mo maximum, formats image courants uniquement.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'teste-identity-documents',
  'teste-identity-documents',
  false,
  5242880,
  array['image/jpeg','image/png','image/webp']
)
on conflict (id) do update
set public = false,
    file_size_limit = 5242880,
    allowed_mime_types = array['image/jpeg','image/png','image/webp'];

-- Supprimer les anciennes versions de ces politiques si la migration est relancée.
drop policy if exists teste_identity_photo_upload_own on storage.objects;
drop policy if exists teste_identity_photo_read_authorized on storage.objects;
drop policy if exists teste_identity_photo_delete_authorized on storage.objects;

-- Convention de chemin obligatoire : <user_id>/<request_uuid>/document.ext
-- L'utilisateur ne peut déposer une photo que pour sa demande en attente, sans photo déjà jointe.
create policy teste_identity_photo_upload_own
on storage.objects
for insert
to authenticated
with check (
  bucket_id = 'teste-identity-documents'
  and (storage.foldername(name))[1] = auth.uid()::text
  and (auth.jwt()->'app_metadata'->>'identity_upload_eligible') = 'true'
  and exists (
    select 1
    from public.teste_identity_requests r
    where r.id::text = (storage.foldername(name))[2]
      and r.user_id = auth.uid()
      and r.status = 'pending'
      and r.photo_path is null
  )
);

-- Lecture privée : propriétaire de la demande ou Super Admin.
create policy teste_identity_photo_read_authorized
on storage.objects
for select
to authenticated
using (
  bucket_id = 'teste-identity-documents'
  and exists (
    select 1
    from public.teste_identity_requests r
    where r.id::text = (storage.foldername(name))[2]
      and r.photo_path = name
      and (
        (r.user_id = auth.uid() and (auth.jwt()->'app_metadata'->>'identity_upload_eligible') = 'true')
        or coalesce(auth.jwt()->'app_metadata'->>'role','') = 'super_admin'
      )
  )
);

-- Suppression permise au propriétaire tant que sa demande est en attente,
-- ou au Super Admin. Aucune modification/remplacement direct du fichier.
create policy teste_identity_photo_delete_authorized
on storage.objects
for delete
to authenticated
using (
  bucket_id = 'teste-identity-documents'
  and exists (
    select 1
    from public.teste_identity_requests r
    where r.id::text = (storage.foldername(name))[2]
      and r.photo_path = name
      and (
        (r.user_id = auth.uid() and r.status = 'pending' and (auth.jwt()->'app_metadata'->>'identity_upload_eligible') = 'true')
        or coalesce(auth.jwt()->'app_metadata'->>'role','') = 'super_admin'
      )
  )
);

-- Lier la photo déposée à la demande. Le chemin est calculé et contrôlé côté serveur.
create or replace function public.teste_attach_identity_photo(
  p_request_id uuid,
  p_extension text
)
returns text
language plpgsql
security definer
set search_path = public, auth, storage, pg_temp
as $$
declare
  v_user uuid := auth.uid();
  v_path text;
begin
  if v_user is null then
    raise exception 'Connectez-vous.';
  end if;

  if coalesce(auth.jwt()->'app_metadata'->>'identity_upload_eligible','false') <> 'true' then
    raise exception 'Dépôt de pièce réservé aux comptes adultes autorisés.';
  end if;

  if p_extension not in ('jpg','jpeg','png','webp') then
    raise exception 'Format de photo non autorisé.';
  end if;

  perform 1
  from public.teste_identity_requests r
  where r.id = p_request_id
    and r.user_id = v_user
    and r.status = 'pending'
    and r.photo_path is null
  for update;

  if not found then
    raise exception 'Demande introuvable, déjà traitée ou photo déjà envoyée.';
  end if;

  v_path := v_user::text || '/' || p_request_id::text || '/document.' || p_extension;

  if not exists (
    select 1
    from storage.objects o
    where o.bucket_id = 'teste-identity-documents'
      and o.name = v_path
  ) then
    raise exception 'Photo introuvable dans le stockage privé.';
  end if;

  update public.teste_identity_requests
  set photo_path = v_path,
      photo_uploaded_at = now()
  where id = p_request_id;

  return 'Photo enregistrée de manière privée.';
end;
$$;

revoke all on function public.teste_attach_identity_photo(uuid,text) from public, anon;
grant execute on function public.teste_attach_identity_photo(uuid,text) to authenticated;

commit;
