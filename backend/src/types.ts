export type AuthUser = { id: string; phone: string; sid: string };

export type AppEnv = {
  Bindings: Env;
  Variables: { user: AuthUser };
};

export type UserRow = {
  id: string;
  phone: string;
  name: string;
  password_hash: string;
  is_active: number;
  failed_logins: number;
  locked_until: number | null;
  password_changed_at: number | null;
  created_at: number;
  updated_at: number;
};

export type PublicUser = Pick<UserRow, "id" | "phone" | "name" | "created_at">;

export type ReleaseRow = {
  id: string;
  platform: string;
  version: string;
  build: number;
  notes: string;
  mandatory: number;
  object_key: string;
  size: number;
  sha256: string;
  is_active: number;
  created_at: number;
};
