-- Upgrade legacy plaintext staff PINs only after the existing server-side
-- verifier has accepted the credential. The row lock makes concurrent logins safe.
-- No plaintext values are returned or written to audit output.

create or replace function public.rpc_upgrade_staff_pin_hash(
  p_profile_id uuid,
  p_company_id uuid,
  p_pin text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $function$
declare
  v_stored_pin text;
begin
  if p_profile_id is null or p_company_id is null or p_pin is null or p_pin !~ '^[0-9]{4}$' then
    return jsonb_build_object('success', false);
  end if;

  select p.login_pin
    into v_stored_pin
  from public.profiles p
  where p.id = p_profile_id
    and p.company_id = p_company_id
    and coalesce(p.is_active, true) = true
    and coalesce(p.is_deleted, false) = false
  for update;

  if not found or v_stored_pin is null then
    return jsonb_build_object('success', false);
  end if;

  -- Already-hashed PINs are verified without rehashing on every login.
  if v_stored_pin like '$2%' then
    if extensions.crypt(p_pin, v_stored_pin) = v_stored_pin then
      return jsonb_build_object('success', true, 'upgraded', false);
    end if;
    return jsonb_build_object('success', false);
  end if;

  -- Legacy plaintext is accepted only when it exactly matches the PIN that
  -- the server-side verifier just accepted. Replace it atomically with bcrypt.
  if v_stored_pin <> p_pin then
    return jsonb_build_object('success', false);
  end if;

  update public.profiles
     set login_pin = extensions.crypt(p_pin, extensions.gen_salt('bf'))
   where id = p_profile_id
     and company_id = p_company_id
     and login_pin = v_stored_pin;

  if not found then
    raise exception 'Staff PIN hash upgrade did not affect the locked profile'
      using errcode = '55000';
  end if;

  return jsonb_build_object('success', true, 'upgraded', true);
end;
$function$;

revoke all on function public.rpc_upgrade_staff_pin_hash(uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function public.rpc_upgrade_staff_pin_hash(uuid, uuid, text)
  to service_role;
