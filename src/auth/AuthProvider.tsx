import { useCallback, useEffect, useMemo, useState } from 'react'
import type { ReactNode } from 'react'
import { AuthContext } from './AuthContext'
import { getSupabase, usernameToAuthEmail } from '../lib/supabase'
import type { MenuPermission, User, UserRole } from '../types'

const LEGACY_SAVED_LOGIN_KEY = 'kaskita_saved_login_v1'
const SAVED_USERNAME_KEY = 'kaskita_saved_username_v1'

function purgeLegacySavedLogin() {
  try {
    const raw = window.localStorage.getItem(LEGACY_SAVED_LOGIN_KEY)
    if (!raw) return
    window.localStorage.removeItem(LEGACY_SAVED_LOGIN_KEY)
    if (!window.localStorage.getItem(SAVED_USERNAME_KEY)) {
      const parsed = JSON.parse(atob(raw)) as { u?: unknown }
      if (typeof parsed.u === 'string' && parsed.u.trim()) {
        window.localStorage.setItem(SAVED_USERNAME_KEY, parsed.u.trim())
      }
    }
  } catch {
    // Abaikan jika penyimpanan lokal dibatasi atau data legacy tidak valid
  }
}

function isUserRole(value: string): value is UserRole {
  return value.trim().length > 0
}

function parseMenuRelation(value: unknown): Pick<MenuPermission, 'key' | 'label' | 'path' | 'sortOrder'> {
  const relation = Array.isArray(value) ? value[0] : value
  if (typeof relation !== 'object' || relation === null) {
    throw new Error('Data menu RBAC tidak valid untuk akun ini.')
  }

  const menu = relation as Record<string, unknown>
  if (
    typeof menu.menu_key !== 'string'
    || typeof menu.label !== 'string'
    || typeof menu.path !== 'string'
    || typeof menu.sort_order !== 'number'
  ) {
    throw new Error('Data menu RBAC tidak lengkap untuk akun ini.')
  }

  return {
    key: menu.menu_key,
    label: menu.label,
    path: menu.path,
    sortOrder: menu.sort_order,
  }
}

export function AuthProvider({ children }: { children: ReactNode }) {
  const [user, setUser] = useState<User | null>(null)
  const [loading, setLoading] = useState(true)
  const [startupError, setStartupError] = useState<string | null>(null)

  const loadUser = useCallback(async () => {
    const supabase = getSupabase()
    const { data: sessionData, error: sessionError } = await supabase.auth.getSession()
    if (sessionError) throw sessionError
    if (!sessionData.session) {
      setUser(null)
      setStartupError(null)
      return null
    }

    const { data: authData, error: authError } = await supabase.auth.getUser()
    if (authError) {
      if (
        authError.name === 'AuthSessionMissingError'
        || authError.message.toLowerCase().includes('auth session missing')
      ) {
        setUser(null)
        setStartupError(null)
        return null
      }
      throw authError
    }
    if (!authData.user) {
      setUser(null)
      setStartupError(null)
      return null
    }

    const { data: profile, error: profileError } = await supabase
      .from('users')
      .select('id, username, full_name, role_id, warga_id, house_id, resident_type, must_change_password, is_active')
      .eq('id', authData.user.id)
      .single()
    if (profileError) throw profileError
    if (!profile.is_active) {
      await supabase.auth.signOut()
      throw new Error('Akun tidak aktif atau tidak ditemukan.')
    }

    const [{ data: role, error: roleError }, { data: menuRows, error: menuError }] = await Promise.all([
      supabase.from('roles').select('role_key, name').eq('id', profile.role_id).single(),
      supabase
        .from('role_menus')
        .select('can_view, can_create, can_update, can_delete, menus!inner(menu_key, label, path, sort_order)')
        .eq('role_id', profile.role_id)
        .eq('can_view', true),
    ])
    if (roleError) throw roleError
    if (menuError) throw menuError
    if (!isUserRole(role.role_key)) throw new Error('Peran akun tidak valid.')

    let houseId: number | null = null
    if (profile.resident_type === 'TENANT') {
      if (profile.house_id === null) throw new Error('Akun penyewa belum terhubung ke rumah.')
      houseId = Number(profile.house_id)
    } else if (profile.warga_id !== null) {
      const { data: warga, error: wargaError } = await supabase
        .from('warga')
        .select('house_id')
        .eq('id', profile.warga_id)
        .single()
      if (wargaError) throw wargaError
      houseId = Number(warga.house_id)
    }

    const menus: MenuPermission[] = menuRows.map((row) => ({
      ...parseMenuRelation(row.menus),
      canView: row.can_view,
      canCreate: row.can_create,
      canUpdate: row.can_update,
      canDelete: row.can_delete,
    }))
    const loadedUser: User = {
      id: profile.id,
      username: profile.username,
      fullName: profile.full_name,
      role: role.role_key,
      roleName: role.name,
      houseId,
      mustChangePassword: profile.must_change_password,
      menus,
    }
    setUser(loadedUser)
    setStartupError(null)
    return loadedUser
  }, [])

  const refreshUser = useCallback(async () => {
    const loadedUser = await loadUser()
    if (!loadedUser) throw new Error('Sesi login tidak ditemukan.')
    return loadedUser
  }, [loadUser])

  // oxlint-disable react/set-state-in-effect
  useEffect(() => {
    purgeLegacySavedLogin()
    let active = true
    let configTimer: number | undefined
    const supabase = (() => {
      try {
        return getSupabase()
      } catch (error) {
        const message = error instanceof Error ? error.message : 'Konfigurasi Supabase belum tersedia.'
        configTimer = window.setTimeout(() => {
          if (active) {
            setStartupError(message)
            setLoading(false)
          }
        }, 0)
        return null
      }
    })()
    if (!supabase) {
      return () => {
        active = false
        if (configTimer !== undefined) window.clearTimeout(configTimer)
      }
    }

    void loadUser()
      .catch((error: unknown) => {
        if (active) {
          setUser(null)
          setStartupError(error instanceof Error ? error.message : 'Sesi tidak dapat dimuat.')
        }
      })
      .finally(() => {
        if (active) setLoading(false)
      })

    const { data: authListener } = supabase.auth.onAuthStateChange((event) => {
      if (event === 'SIGNED_OUT') {
        setUser(null)
        setStartupError(null)
        return
      }
      if (event === 'SIGNED_IN' || event === 'TOKEN_REFRESHED' || event === 'USER_UPDATED') {
        window.setTimeout(() => {
          if (active) void loadUser().catch((error: unknown) => {
            setStartupError(error instanceof Error ? error.message : 'Profil akun tidak dapat dimuat.')
          })
        }, 0)
      }
    })

    return () => {
      active = false
      authListener.subscription.unsubscribe()
    }
  }, [loadUser])
  // oxlint-enable react/set-state-in-effect

  const signIn = useCallback(async (username: string, password: string) => {
    const supabase = getSupabase()
    const { error } = await supabase.auth.signInWithPassword({
      email: usernameToAuthEmail(username),
      password,
    })
    if (error) throw error
    return refreshUser()
  }, [refreshUser])

  const signOut = useCallback(async () => {
    purgeLegacySavedLogin()
    const { error } = await getSupabase().auth.signOut()
    if (error) throw error
    setUser(null)
  }, [])

  const changePassword = useCallback(async (password: string) => {
    purgeLegacySavedLogin()
    const supabase = getSupabase()
    const { error } = await supabase.auth.updateUser({ password })
    if (error) throw error
    const { error: flagError } = await supabase.rpc('mark_password_changed')
    if (flagError) throw flagError
    await refreshUser()
  }, [refreshUser])

  const value = useMemo(
    () => ({ user, loading, startupError, signIn, signOut, refreshUser, changePassword }),
    [user, loading, startupError, signIn, signOut, refreshUser, changePassword],
  )

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>
}
