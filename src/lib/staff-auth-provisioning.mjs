/**
 * Server-side Staff Auth identity provisioning.
 *
 * The adapter is deliberately narrow so provisioning races and failure recovery
 * can be exercised without touching a live Supabase project.
 */
export async function provisionStaffAuthIdentity({
  profile,
  adapter,
  isAuthUserUuid,
  isDuplicateAuthIdentityError,
  createTemporaryPassword,
}) {
  let authUserId = profile.auth_user_id
  let authUser = null
  let preGeneratedMagicLink = null

  if (authUserId && isAuthUserUuid(authUserId)) {
    const { data: existing, error } = await adapter.getUserById(authUserId)
    const missing = error?.status === 404 || error?.code === 'user_not_found'
    if (error && !missing) return { ok: false, reason: 'lookup_unavailable' }
    authUser = existing?.user || null
  }

  if (!authUser?.email) {
    const oldAuthUserId = authUserId
    const internalEmail = 'staff-' + profile.id + '@staff.erp2.invalid'
    const { data: created, error: createError } = await adapter.createUser({
      email: internalEmail,
      password: createTemporaryPassword(),
      email_confirm: true,
      user_metadata: { erp2_staff_profile_id: profile.id },
      app_metadata: { erp2_staff_login: true },
    })

    if (createError || !created?.user) {
      const { data: latestProfile, error: latestProfileError } =
        await adapter.getProfileAuthUserId(profile.id, profile.company_id)

      if (
        latestProfile?.auth_user_id &&
        latestProfile.auth_user_id !== oldAuthUserId &&
        isAuthUserUuid(latestProfile.auth_user_id)
      ) {
        const { data: latestAuth, error: latestAuthError } =
          await adapter.getUserById(latestProfile.auth_user_id)
        if (!latestAuthError) {
          authUser = latestAuth?.user || null
          authUserId = latestProfile.auth_user_id
        }
      }

      if (!authUser?.email && isDuplicateAuthIdentityError(createError)) {
        const { data: recoveredLink, error: recoverError } =
          await adapter.generateMagicLink(internalEmail)
        const recoveredUser = recoveredLink?.user
        if (
          !recoverError &&
          recoveredUser?.id &&
          recoveredUser.user_metadata?.erp2_staff_profile_id === profile.id &&
          recoveredUser.app_metadata?.erp2_staff_login === true
        ) {
          const { data: recoveredProfile } = await adapter.linkProfileAuthUserId(
            profile.id, profile.company_id, oldAuthUserId, recoveredUser.id,
          )
          if (recoveredProfile?.auth_user_id === recoveredUser.id) {
            authUser = recoveredUser
            authUserId = recoveredUser.id
            preGeneratedMagicLink = recoveredLink
          } else {
            const { data: latestAfterRecovery, error: latestAfterRecoveryError } =
              await adapter.getProfileAuthUserId(profile.id, profile.company_id)
            if (latestAfterRecovery?.auth_user_id === recoveredUser.id) {
              authUser = recoveredUser
              authUserId = recoveredUser.id
              preGeneratedMagicLink = recoveredLink
            } else if (
              !latestAfterRecoveryError &&
              latestAfterRecovery?.auth_user_id &&
              isAuthUserUuid(latestAfterRecovery.auth_user_id)
            ) {
              const { data: latestAuth, error: latestAuthError } =
                await adapter.getUserById(latestAfterRecovery.auth_user_id)
              if (!latestAuthError) {
                authUser = latestAuth?.user || null
                authUserId = latestAfterRecovery.auth_user_id
              }
            }
          }
        }
      }

      if (!authUser?.email) {
        return {
          ok: false,
          reason: 'create_or_recovery_failed',
          diagnostic: latestProfileError?.code || createError?.code || 'unknown',
        }
      }
    } else {
      const { data: linkedProfile, error: linkError } =
        await adapter.linkProfileAuthUserId(
          profile.id, profile.company_id, oldAuthUserId, created.user.id,
        )

      if (linkError || !linkedProfile) {
        const { data: latestProfile, error: latestProfileError } =
          await adapter.getProfileAuthUserId(profile.id, profile.company_id)

        if (latestProfile?.auth_user_id === created.user.id) {
          authUser = created.user
          authUserId = created.user.id
        } else if (
          latestProfile?.auth_user_id &&
          latestProfile.auth_user_id !== oldAuthUserId &&
          isAuthUserUuid(latestProfile.auth_user_id)
        ) {
          const { data: latestAuth } =
            await adapter.getUserById(latestProfile.auth_user_id)
          authUser = latestAuth?.user || null
          authUserId = latestProfile.auth_user_id
        } else if (
          !latestProfileError &&
          latestProfile?.auth_user_id === oldAuthUserId
        ) {
          const { data: retryLinked } = await adapter.linkProfileAuthUserId(
            profile.id, profile.company_id, oldAuthUserId, created.user.id,
          )
          if (retryLinked?.auth_user_id === created.user.id) {
            authUser = created.user
            authUserId = created.user.id
          }
        }

        if (!authUser?.email) {
          if (!latestProfileError && latestProfile?.auth_user_id !== created.user.id) {
            await adapter.deleteUser(created.user.id)
          }
          return { ok: false, reason: 'profile_link_failed' }
        }
      } else {
        authUserId = created.user.id
        authUser = created.user
      }
    }
  }

  if (!authUser?.email) return { ok: false, reason: 'identity_unavailable' }
  return { ok: true, authUser, authUserId, preGeneratedMagicLink }
}
