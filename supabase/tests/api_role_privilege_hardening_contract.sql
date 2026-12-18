CREATE TABLE public.acl_hardening_future_probe(id integer PRIMARY KEY);

DO $assert$
DECLARE
  v_role text;
BEGIN
  FOREACH v_role IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
    IF has_table_privilege(v_role,'public.acl_hardening_probe','TRUNCATE')
      OR has_table_privilege(v_role,'public.acl_hardening_probe','REFERENCES')
      OR has_table_privilege(v_role,'public.acl_hardening_probe','TRIGGER')
      OR has_table_privilege(v_role,'public.acl_hardening_future_probe','TRUNCATE')
      OR has_table_privilege(v_role,'public.acl_hardening_future_probe','REFERENCES')
      OR has_table_privilege(v_role,'public.acl_hardening_future_probe','TRIGGER') THEN
      RAISE EXCEPTION 'Unsafe public table or default privileges remain for %', v_role;
    END IF;

    IF NOT has_table_privilege(v_role,'public.acl_hardening_probe','SELECT')
      OR NOT has_table_privilege(v_role,'public.acl_hardening_probe','INSERT')
      OR NOT has_table_privilege(v_role,'public.acl_hardening_probe','UPDATE')
      OR NOT has_table_privilege(v_role,'public.acl_hardening_probe','DELETE') THEN
      RAISE EXCEPTION 'Expected DML privileges were changed for %', v_role;
    END IF;
  END LOOP;

  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
    CROSS JOIN LATERAL aclexplode(coalesce(c.relacl, acldefault('r',c.relowner))) acl
    LEFT JOIN pg_catalog.pg_roles r ON r.oid=acl.grantee
    WHERE n.nspname='public'
      AND c.relkind IN ('r','p')
      AND (acl.grantee=0 OR r.rolname IN ('anon','authenticated','service_role'))
      AND acl.privilege_type IN ('TRUNCATE','REFERENCES','TRIGGER')
  ) THEN
    RAISE EXCEPTION 'Unsafe direct table ACL entries remain in public schema';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_default_acl d
    JOIN pg_catalog.pg_namespace n ON n.oid=d.defaclnamespace
    CROSS JOIN LATERAL aclexplode(d.defaclacl) acl
    LEFT JOIN pg_catalog.pg_roles r ON r.oid=acl.grantee
    WHERE n.nspname='public'
      AND d.defaclobjtype='r'
      AND (acl.grantee=0 OR r.rolname IN ('anon','authenticated','service_role'))
      AND acl.privilege_type IN ('TRUNCATE','REFERENCES','TRIGGER')
  ) THEN
    RAISE EXCEPTION 'Unsafe public default privileges remain';
  END IF;

  IF NOT has_table_privilege('authenticated','private_acl_fixture.acl_hardening_probe','TRUNCATE')
    OR NOT has_table_privilege('authenticated','private_acl_fixture.acl_hardening_probe','REFERENCES')
    OR NOT has_table_privilege('authenticated','private_acl_fixture.acl_hardening_probe','TRIGGER') THEN
    RAISE EXCEPTION 'Migration escaped public schema boundary';
  END IF;
END
$assert$;

SET ROLE authenticated;
SELECT public.acl_hardening_definer_probe();
RESET ROLE;

DO $assert$
BEGIN
  IF (SELECT count(*) FROM public.acl_hardening_probe WHERE value='security-definer-ok') <> 1 THEN
    RAISE EXCEPTION 'SECURITY DEFINER execution failed after privilege revocation';
  END IF;
END
$assert$;
