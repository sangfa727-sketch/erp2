export function provisionStaffAuthIdentity(input: {
  profile: {
    id: string
    company_id: string
    auth_user_id: string | null
  }
  adapter: {
    getUserById(id: string): Promise<any>
    createUser(input: any): Promise<any>
    getProfileAuthUserId(profileId: string, companyId: string): Promise<any>
    linkProfileAuthUserId(profileId: string, companyId: string, oldId: string | null, newId: string): Promise<any>
    generateMagicLink(email: string): Promise<any>
    deleteUser(id: string): Promise<any>
  }
  isAuthUserUuid(value: unknown): value is string
  isDuplicateAuthIdentityError(error: any): boolean
  createTemporaryPassword(): string
}): Promise<
  | { ok: true; authUser: any; authUserId: string | null; preGeneratedMagicLink: any }
  | { ok: false; reason: string; diagnostic?: string }
>
