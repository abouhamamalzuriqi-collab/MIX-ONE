-- MIX ONE: public product image bucket with admin-only uploads.
-- Product image files are stored in Supabase Storage; catalog image_url
-- points to the public object URL. Only authenticated admins may upload.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'mix-one-product-images',
  'mix-one-product-images',
  true,
  5242880,
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif', 'image/avif']::text[]
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "mixone_admin_upload_product_images" on storage.objects;
create policy "mixone_admin_upload_product_images"
on storage.objects
for insert
to authenticated
with check (
  bucket_id = 'mix-one-product-images'
  and public.is_admin()
);
