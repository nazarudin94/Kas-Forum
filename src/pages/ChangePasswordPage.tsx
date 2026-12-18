import { useState } from 'react'
import type { FormEvent } from 'react'
import { ArrowUpRight, Eye, EyeOff, KeyRound, Leaf, LogOut, ShieldCheck } from 'lucide-react'
import { useNavigate } from 'react-router-dom'
import { useAuth } from '../auth/AuthContext'
import { Button, Notice } from '../components/UI'
import { dashboardPathForRole } from '../lib/roles'

export function ChangePasswordPage() {
  const { user, changePassword, signOut } = useAuth()
  const navigate = useNavigate()
  const [newPassword, setNewPassword] = useState('')
  const [confirmPassword, setConfirmPassword] = useState('')
  const [showNewPassword, setShowNewPassword] = useState(false)
  const [showConfirmPassword, setShowConfirmPassword] = useState(false)
  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState<string | null>(null)

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setError(null)

    if (newPassword.length < 6 || newPassword.length > 72) {
      setError('Password baru harus terdiri dari 6 sampai 72 karakter.')
      return
    }
    if (newPassword !== confirmPassword) {
      setError('Konfirmasi password baru belum sama.')
      return
    }
    if (!user) return

    setSubmitting(true)
    try {
      await changePassword(newPassword)
      navigate(dashboardPathForRole(user.role), { replace: true })
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : 'Password baru gagal disimpan.')
    } finally {
      setSubmitting(false)
    }
  }

  async function handleSwitchAccount() {
    setError(null)
    try {
      await signOut()
      navigate('/', { replace: true })
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : 'Gagal keluar dari akun.')
    }
  }

  return (
    <main className="password-page">
      <div className="brand" aria-label="KasKita">
        <span className="brand-mark">
          <Leaf size={19} />
        </span>
        <span>
          kaskita<span className="brand-dot">.</span>
        </span>
      </div>

      <section className="password-card">
        <div className="password-mark">
          <KeyRound size={22} />
        </div>
        <span className="eyebrow">KEAMANAN AKUN</span>
        <h1>Ganti password sementara</h1>
        <p className="password-intro">
          Halo <strong>{user?.fullName ?? user?.username ?? 'Pengguna'}</strong>, akun Anda masih memakai password sementara. Buat password baru sebelum mengakses dashboard.
        </p>

        {error && <Notice>{error}</Notice>}

        <form className="form-stack" onSubmit={handleSubmit}>
          <input
            type="text"
            name="username"
            autoComplete="username"
            value={user?.username ?? ''}
            readOnly
            hidden
          />

          <label className="field">
            <span>Password baru</span>
            <span className="password-input">
              <input
                name="new-password"
                type={showNewPassword ? 'text' : 'password'}
                autoComplete="new-password"
                minLength={6}
                maxLength={72}
                placeholder="Minimal 6 karakter"
                value={newPassword}
                onChange={(event) => setNewPassword(event.target.value)}
                required
              />
              <button
                className="password-toggle"
                type="button"
                onClick={() => setShowNewPassword((shown) => !shown)}
                aria-label={showNewPassword ? 'Sembunyikan password baru' : 'Tampilkan password baru'}
              >
                {showNewPassword ? <Eye size={16} /> : <EyeOff size={16} />}
              </button>
            </span>
          </label>

          <label className="field">
            <span>Konfirmasi password baru</span>
            <span className="password-input">
              <input
                name="confirm-new-password"
                type={showConfirmPassword ? 'text' : 'password'}
                autoComplete="new-password"
                minLength={6}
                maxLength={72}
                placeholder="Ketik ulang password baru"
                value={confirmPassword}
                onChange={(event) => setConfirmPassword(event.target.value)}
                required
              />
              <button
                className="password-toggle"
                type="button"
                onClick={() => setShowConfirmPassword((shown) => !shown)}
                aria-label={showConfirmPassword ? 'Sembunyikan konfirmasi password' : 'Tampilkan konfirmasi password'}
              >
                {showConfirmPassword ? <Eye size={16} /> : <EyeOff size={16} />}
              </button>
            </span>
          </label>

          <Button className="login-submit" type="submit" disabled={submitting}>
            {submitting ? 'Menyimpan...' : 'Simpan password & lanjut'}
            {!submitting && <ArrowUpRight size={17} />}
          </Button>
        </form>

        <button
          type="button"
          className="back-link"
          style={{ background: 'none', border: 0, padding: 0, cursor: 'pointer', fontFamily: 'inherit' }}
          onClick={() => void handleSwitchAccount()}
          disabled={submitting}
        >
          <LogOut size={15} /> Keluar dan masuk dengan akun lain
        </button>

        <div className="login-note">
          <ShieldCheck size={16} />
          <span>Simpan password baru Anda dengan aman atau gunakan pengelola sandi bawaan perangkat.</span>
        </div>
      </section>
    </main>
  )
}
