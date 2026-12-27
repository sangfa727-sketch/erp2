import test from 'node:test'
import assert from 'node:assert/strict'
import { provisionStaffAuthIdentity } from '../src/lib/staff-auth-provisioning.mjs'

const PROFILE = {
  id: 'profile-1111-4111-8111-111111111111',
  company_id: 'company-1111-4111-8111-111111111111',
  auth_user_id: null,
}
const USER_ID = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
const UUID = value => typeof value === 'string' &&
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value)
const duplicate = error => error?.code === 'email_exists' ||
  /already (?:been )?registered|already exists/i.test(String(error?.message || ''))
const userFor = (id = USER_ID, profileId = PROFILE.id) => ({
  id,
  email: 'staff-' + profileId + '@staff.erp2.invalid',
  user_metadata: { erp2_staff_profile_id: profileId },
  app_metadata: { erp2_staff_login: true },
})
const magicLinkFor = user => ({
  user,
  properties: { hashed_token: 'one-time-test-token-hash' },
})

function fixture(overrides = {}) {
  const state = { profileAuthUserId: PROFILE.auth_user_id, users: new Map(), creates: 0, deletes: [], links: 0 }
  const adapter = {
    async getUserById(id) {
      if (overrides.getUserById) return overrides.getUserById(id, state)
      const user = state.users.get(id)
      return user ? { data: { user }, error: null } : { data: null, error: { status: 404 } }
    },
    async createUser(input) {
      state.creates++
      if (overrides.createUser) return overrides.createUser(input, state)
      const existing = [...state.users.values()].find(user => user.email === input.email)
      if (existing) return { data: null, error: { code: 'email_exists' } }
      const user = userFor(USER_ID)
      state.users.set(user.id, user)
      return { data: { user }, error: null }
    },
    async getProfileAuthUserId(profileId, companyId) {
      if (overrides.getProfile) return overrides.getProfile(profileId, companyId, state)
      if (profileId !== PROFILE.id || companyId !== PROFILE.company_id) {
        return { data: null, error: null }
      }
      return { data: { auth_user_id: state.profileAuthUserId }, error: null }
    },
    async linkProfileAuthUserId(profileId, companyId, oldId, newId) {
      state.links++
      if (overrides.linkProfile) return overrides.linkProfile(profileId, companyId, oldId, newId, state)
      if (profileId !== PROFILE.id || companyId !== PROFILE.company_id || state.profileAuthUserId !== oldId) {
        return { data: null, error: null }
      }
      state.profileAuthUserId = newId
      return { data: { auth_user_id: newId }, error: null }
    },
    async generateMagicLink(email) {
      if (overrides.generateMagicLink) return overrides.generateMagicLink(email, state)
      const user = [...state.users.values()].find(candidate => candidate.email === email)
      return user ? { data: magicLinkFor(user), error: null } : { data: null, error: { code: 'user_not_found' } }
    },
    async deleteUser(id) {
      state.deletes.push(id)
      if (overrides.deleteUser) return overrides.deleteUser(id, state)
      state.users.delete(id)
      return { data: {}, error: null }
    },
  }
  return { state, adapter }
}

async function provision(profile, adapter) {
  return provisionStaffAuthIdentity({
    profile,
    adapter,
    isAuthUserUuid: UUID,
    isDuplicateAuthIdentityError: duplicate,
    createTemporaryPassword: () => 'temporary-test-password',
  })
}

test('first login creates one internal Auth identity and tenant-scoped profile link', async () => {
  const { state, adapter } = fixture()
  const result = await provision(PROFILE, adapter)
  assert.equal(result.ok, true)
  assert.equal(result.authUser.id, USER_ID)
  assert.equal(state.profileAuthUserId, USER_ID)
  assert.equal(state.creates, 1)
  assert.equal(result.preGeneratedMagicLink, null)
})

test('concurrent first login recovers the identity created by the winning request', async () => {
  const { state, adapter } = fixture()
  let releaseCreate
  let createCalls = 0
  const gate = new Promise(resolve => { releaseCreate = resolve })
  adapter.createUser = async input => {
    createCalls++
    if (createCalls === 1) {
      const user = userFor()
      state.users.set(user.id, user)
      releaseCreate()
      await gate
      return { data: { user }, error: null }
    }
    await gate
    return { data: null, error: { code: 'email_exists' } }
  }
  const [first, second] = await Promise.all([
    provision(PROFILE, adapter),
    provision(PROFILE, adapter),
  ])
  assert.equal(first.ok, true)
  assert.equal(second.ok, true)
  assert.equal(state.users.size, 1)
  assert.equal(state.profileAuthUserId, USER_ID)
  assert.ok([first.authUser.id, second.authUser.id].every(id => id === USER_ID))
})

test('retry recovers an Auth identity left behind when the first profile link failed', async () => {
  const { state, adapter } = fixture({ deleteUser: async () => ({ data: null, error: { code: 'temporary_auth_failure' } }) })
  let failedLinks = 0
  adapter.linkProfileAuthUserId = async (profileId, companyId, oldId, newId) => {
    state.links++
    if (failedLinks < 2) {
      failedLinks++
      return { data: null, error: { code: 'temporary_db_failure' } }
    }
    if (profileId !== PROFILE.id || companyId !== PROFILE.company_id || state.profileAuthUserId !== oldId) {
      return { data: null, error: null }
    }
    state.profileAuthUserId = newId
    return { data: { auth_user_id: newId }, error: null }
  }
  const first = await provision(PROFILE, adapter)
  assert.equal(first.ok, false)
  assert.equal(first.reason, 'profile_link_failed')
  assert.equal(state.users.size, 1)
  assert.equal(state.profileAuthUserId, null)

  const retry = await provision(PROFILE, adapter)
  assert.equal(retry.ok, true)
  assert.equal(retry.authUser.id, USER_ID)
  assert.equal(state.profileAuthUserId, USER_ID)
  assert.equal(state.creates, 2)
  assert.equal(retry.preGeneratedMagicLink.properties.hashed_token, 'one-time-test-token-hash')
})

test('malformed legacy auth_user_id is replaced only on the exact same profile and company', async () => {
  const legacyProfile = { ...PROFILE, auth_user_id: 'legacy-not-a-uuid' }
  const { state, adapter } = fixture()
  state.profileAuthUserId = legacyProfile.auth_user_id
  const result = await provision(legacyProfile, adapter)
  assert.equal(result.ok, true)
  assert.equal(state.profileAuthUserId, USER_ID)
  assert.equal(state.links, 1)
})

test('cross-tenant profile lookup cannot be linked and Auth failure is fail-closed', async () => {
  const otherTenant = { ...PROFILE, company_id: 'company-2222-4222-8222-222222222222' }
  const { state, adapter } = fixture()
  const result = await provision(otherTenant, adapter)
  assert.equal(result.ok, false)
  assert.equal(result.reason, 'profile_link_failed')
  assert.equal(state.profileAuthUserId, null)
  assert.equal(state.users.size, 0)

  const outage = fixture({
    createUser: async () => ({ data: null, error: { code: 'service_unavailable' } }),
  })
  const failed = await provision(PROFILE, outage.adapter)
  assert.equal(failed.ok, false)
  assert.equal(failed.reason, 'create_or_recovery_failed')
})

test('Auth lookup outage is fail-closed and mismatched recovery metadata is never linked', async () => {
  const linkedProfile = { ...PROFILE, auth_user_id: USER_ID }
  const lookup = fixture({
    getUserById: async () => ({ data: null, error: { status: 503, code: 'service_unavailable' } }),
  })
  const unavailable = await provision(linkedProfile, lookup.adapter)
  assert.equal(unavailable.ok, false)
  assert.equal(unavailable.reason, 'lookup_unavailable')
  assert.equal(lookup.state.creates, 0)

  const wrongIdentity = userFor(USER_ID, 'another-profile-2222-4222-8222-222222222222')
  const mismatch = fixture({
    createUser: async () => ({ data: null, error: { code: 'email_exists' } }),
    generateMagicLink: async () => ({ data: magicLinkFor(wrongIdentity), error: null }),
  })
  const rejected = await provision(PROFILE, mismatch.adapter)
  assert.equal(rejected.ok, false)
  assert.equal(rejected.reason, 'create_or_recovery_failed')
  assert.equal(mismatch.state.profileAuthUserId, null)
  assert.equal(mismatch.state.links, 0)
})

test('a failed profile read never deletes an identity that may already be linked', async () => {
  const { state, adapter } = fixture({
    linkProfile: async () => ({ data: null, error: { code: 'network_error' } }),
    getProfile: async () => ({ data: null, error: { code: 'network_error' } }),
  })
  const result = await provision(PROFILE, adapter)
  assert.equal(result.ok, false)
  assert.equal(result.reason, 'profile_link_failed')
  assert.deepEqual(state.deletes, [])
  assert.equal(state.users.size, 1)
})
