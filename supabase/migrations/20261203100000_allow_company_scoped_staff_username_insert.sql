-- Staff username is an Admin-managed profile field. The existing profiles_insert
-- RLS policy still restricts inserts to the caller's active company Admin/Owner.
-- Grant only this additional column; keep PIN/Auth/security-sensitive columns denied.
grant insert (username) on public.profiles to authenticated;
