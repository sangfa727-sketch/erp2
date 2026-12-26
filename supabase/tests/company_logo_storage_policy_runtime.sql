\set ON_ERROR_STOP on
BEGIN;
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', true);
SELECT set_config('test.current_company_id', '11111111-1111-4111-8111-111111111111', true);
SELECT set_config('test.has_settings', 'true', true);

-- Active tenant can create and update its own company logo.
INSERT INTO storage.objects(bucket_id, name, owner_id)
VALUES ('company-logos', '11111111-1111-4111-8111-111111111111.png', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');

UPDATE storage.objects
SET owner_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
WHERE bucket_id = 'company-logos'
  AND name = '11111111-1111-4111-8111-111111111111.png';

-- Cross-tenant insert must be rejected, not silently accepted.
DO $test$
BEGIN
  BEGIN
    INSERT INTO storage.objects(bucket_id, name, owner_id)
    VALUES ('company-logos', '22222222-2222-4222-8222-222222222222.png', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
    RAISE EXCEPTION 'Cross-tenant logo upload unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END;
$test$;

-- A same-tenant user without Settings permission must not upload or remove logos.
SELECT set_config('test.has_settings', 'false', true);
DO $permission$
BEGIN
  BEGIN
    INSERT INTO storage.objects(bucket_id, name, owner_id)
    VALUES ('company-logos', '11111111-1111-4111-8111-111111111111-denied.png', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
    RAISE EXCEPTION 'Logo upload without Settings permission unexpectedly succeeded';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END;
$permission$;
DELETE FROM storage.objects
WHERE bucket_id = 'company-logos'
  AND name = '11111111-1111-4111-8111-111111111111.png';
DO $permission_assertion$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM storage.objects
    WHERE bucket_id = 'company-logos'
      AND name = '11111111-1111-4111-8111-111111111111.png'
  ) THEN
    RAISE EXCEPTION 'Logo was removed without Settings permission';
  END IF;
END;
$permission_assertion$;
SELECT set_config('test.has_settings', 'true', true);

-- Cross-tenant update/delete must affect zero rows; own-tenant delete must work.
UPDATE storage.objects
SET owner_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
WHERE bucket_id = 'company-logos'
  AND name = '22222222-2222-4222-8222-222222222222.png';
DELETE FROM storage.objects
WHERE bucket_id = 'company-logos'
  AND name = '22222222-2222-4222-8222-222222222222.png';
DELETE FROM storage.objects
WHERE bucket_id = 'company-logos'
  AND name = '11111111-1111-4111-8111-111111111111.png';
RESET ROLE;
COMMIT;

DO $assertions$
BEGIN
  IF EXISTS (
    SELECT 1 FROM storage.objects
    WHERE bucket_id = 'company-logos'
      AND name = '11111111-1111-4111-8111-111111111111.png'
  ) THEN
    RAISE EXCEPTION 'Active tenant logo could not be deleted';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM storage.objects
    WHERE bucket_id = 'company-logos'
      AND name = '22222222-2222-4222-8222-222222222222.png'
      AND owner_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
  ) THEN
    RAISE EXCEPTION 'Cross-tenant logo object was modified or deleted';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM storage.buckets
    WHERE id = 'company-logos'
      AND file_size_limit = 5242880
      AND allowed_mime_types = ARRAY['image/png', 'image/jpeg', 'image/webp']::text[]
  ) THEN
    RAISE EXCEPTION 'Company logo bucket restrictions were not applied';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'storage' AND tablename = 'objects'
      AND policyname = 'company logo delete active tenant'
      AND cmd = 'DELETE' AND 'authenticated' = ANY(roles)
  ) THEN
    RAISE EXCEPTION 'Tenant-scoped logo delete policy is missing';
  END IF;
END;
$assertions$;

SELECT 'PASS company logo Storage tenant policy runtime' AS result;
