import { useCallback, useEffect, useState } from 'react'
import {
  ArrowUpRight,
  Banknote,
  Bell,
  BookOpen,
  BookOpenCheck,
  Boxes,
  CalendarCheck,
  ClipboardList,
  Download,
  FileCheck2,
  HandCoins,
  LayoutDashboard,
  Landmark,
  KeyRound,
  Leaf,
  LogOut,
  Megaphone,
  Printer,
  ReceiptText,
  ShieldCheck,
  UserRound,
  Wallet,
  UsersRound,
} from 'lucide-react'
import type { LucideIcon } from 'lucide-react'
import { useNavigate } from 'react-router-dom'
import { useAuth } from '../auth/AuthContext'
import { Button, Card, LoadingState, Notice, SectionTitle } from '../components/UI'
import { NotificationBell } from '../components/NotificationBell'
import { api } from '../lib/api'
import { canExportDocuments, exportFinancialReportCsv, exportFinancialReportPrint } from '../lib/export'
import { formatCurrency } from '../lib/format'
import { useResource } from '../hooks/useResource'
import type { Bill, Expense, FinanceSummary, Payment, User, UserRole } from '../types'
import {
  BendaharaWorkspace,
  KetuaWorkspace,
  RondaPanel,
  WargaRondaInfoCard,
  WargaWorkspace,
} from './dashboard/WorkspacePanels'
import { PengurusPanel } from './dashboard/PengurusPanel'
import { AnnouncementsHighlightCard, AnnouncementsPanel } from './dashboard/AnnouncementsPanel'
import { FinancialTrendsCard } from './dashboard/FinancialTrendsCard'
import { GeneralLedgerPanel } from './dashboard/GeneralLedgerPanel'
import { RbacManagementPanel } from './dashboard/RbacManagementPanel'

type DashboardTab =
  | 'overview'
  | 'bills'
  | 'expenses'
  | 'profile'
  | 'review'
  | 'funds'
  | 'income'
  | 'ledger'
  | 'arrears'
  | 'verification'
  | 'ronda'
  | 'announcements'
  | 'pengurus'
  | 'rbac'
  | 'role_menu'

interface NavItem {
  id: DashboardTab
  label: string
  icon: LucideIcon
}

const roleDetails: Partial<Record<UserRole, { label: string; subtitle: string; nav: NavItem[] }>> = {
  WARGA: {
    label: 'Warga',
    subtitle: 'Pantau iuran dan aktivitas kas lingkungan.',
    nav: [
      { id: 'overview', label: 'Ringkasan', icon: LayoutDashboard },
      { id: 'bills', label: 'Tagihan saya', icon: ReceiptText },
      { id: 'expenses', label: 'Pengeluaran', icon: ClipboardList },
      { id: 'ledger', label: 'Buku Kas Umum', icon: BookOpen },
      { id: 'announcements', label: 'Pengumuman', icon: Megaphone },
      { id: 'profile', label: 'Profil saya', icon: UserRound },
      { id: 'pengurus', label: 'Pengurus', icon: UsersRound },
    ],
  },
  BENDAHARA: {
    label: 'Bendahara',
    subtitle: 'Kelola transaksi dengan rapi dan akuntabel.',
    nav: [
      { id: 'overview', label: 'Ringkasan', icon: LayoutDashboard },
      { id: 'review', label: 'Verifikasi', icon: FileCheck2 },
      { id: 'funds', label: 'Pos & tagihan', icon: Boxes },
      { id: 'expenses', label: 'Pengeluaran', icon: ClipboardList },
      { id: 'income', label: 'Pemasukan', icon: HandCoins },
      { id: 'ledger', label: 'Buku Kas Umum', icon: BookOpen },
      { id: 'ronda', label: 'Jadwal Ronda', icon: CalendarCheck },
      { id: 'announcements', label: 'Pengumuman', icon: Megaphone },
    ],
  },
  KETUA: {
    label: 'Ketua blok',
    subtitle: 'Pantau laporan dan verifikasi keuangan.',
    nav: [
      { id: 'overview', label: 'Ringkasan', icon: LayoutDashboard },
      { id: 'arrears', label: 'Rekap rumah', icon: UsersRound },
      { id: 'expenses', label: 'Pengeluaran', icon: ClipboardList },
      { id: 'ledger', label: 'Buku Kas Umum', icon: BookOpen },
      { id: 'ronda', label: 'Jadwal Ronda', icon: CalendarCheck },
      { id: 'announcements', label: 'Pengumuman', icon: Megaphone },
      { id: 'verification', label: 'Log verifikasi', icon: BookOpenCheck },
    ],
  },
  SEKRETARIS: {
    label: 'Sekretaris',
    subtitle: 'Kelola jadwal ronda dan administrasi warga.',
    nav: [
      { id: 'overview', label: 'Ringkasan', icon: LayoutDashboard },
      { id: 'arrears', label: 'Administrasi warga', icon: UsersRound },
      { id: 'ronda', label: 'Jadwal Ronda', icon: CalendarCheck },
      { id: 'announcements', label: 'Pengumuman', icon: Megaphone },
      { id: 'expenses', label: 'Pengeluaran', icon: ClipboardList },
      { id: 'ledger', label: 'Buku Kas Umum', icon: BookOpen },
    ],
  },
  ADMIN: {
    label: 'Administrator',
    subtitle: 'Kelola akun pengguna dan hak akses.',
    nav: [
      { id: 'rbac', label: 'Manajemen RBAC', icon: KeyRound },
      { id: 'role_menu', label: 'Role Menu', icon: ShieldCheck },
    ],
  },
}

const menuIcons: Record<DashboardTab, LucideIcon> = {
  overview: LayoutDashboard,
  bills: ReceiptText,
  expenses: ClipboardList,
  profile: UserRound,
  review: FileCheck2,
  funds: Boxes,
  income: HandCoins,
  ledger: BookOpen,
  arrears: UsersRound,
  verification: BookOpenCheck,
  ronda: CalendarCheck,
  announcements: Megaphone,
  pengurus: UsersRound,
  rbac: KeyRound,
  role_menu: ShieldCheck,
}

function isDashboardTab(value: string): value is DashboardTab {
  return Object.prototype.hasOwnProperty.call(menuIcons, value)
}

function isBendaharaTab(tab: DashboardTab): tab is 'review' | 'funds' | 'expenses' | 'income' {
  return tab === 'review' || tab === 'funds' || tab === 'expenses' || tab === 'income'
}

function isKetuaTab(tab: DashboardTab): tab is 'arrears' | 'verification' {
  return tab === 'arrears' || tab === 'verification'
}

function initialDashboardTab(user: User | null): DashboardTab {
  if (user?.role === 'ADMIN') return 'rbac'
  if (user && !roleDetails[user.role]) {
    const assignedTab = user.menus.flatMap((menu) => isDashboardTab(menu.key) ? [menu.key] : [])[0]
    return assignedTab ?? 'overview'
  }
  return 'overview'
}

function SummaryCards({ summary, role }: { summary: FinanceSummary; role: UserRole }) {
  const cards = [
    { label: 'Saldo kas saat ini', value: summary.currentBalance, description: 'Pemasukan diterima dikurangi pengeluaran disetujui', tone: 'stat-dark stat-balance', icon: Banknote },
    { label: 'Total pemasukan', value: summary.totalIncome, description: 'Uang yang sudah diterima bendahara', tone: 'stat-green stat-income', icon: ArrowUpRight },
    { label: 'Total pengeluaran', value: summary.totalExpense, description: 'Transaksi berstatus disetujui', tone: 'stat-light stat-expense', icon: ReceiptText },
    ...(role === 'BENDAHARA'
      ? [
          { label: 'Total cash', value: summary.totalCash, description: 'Tunai yang sudah diterima bendahara', tone: 'stat-cash', icon: Wallet },
          { label: 'Total transfer', value: summary.totalTransfer, description: 'Transfer yang sudah diterima bendahara', tone: 'stat-transfer', icon: Landmark },
        ]
      : []),
  ]

  return (
    <div className="stats-grid">
      {cards.map(({ label, value, description, tone, icon: Icon }) => (
        <Card className={`stat-card ${tone}`} key={label}>
          <div className="stat-label">
            <span>{label}</span>
            <span className="stat-icon"><Icon size={17} /></span>
          </div>
          <strong>{formatCurrency(value)}</strong>
          <small>{description}</small>
        </Card>
      ))}
    </div>
  )
}

function FundHighlights({ summary, onlyActive = false }: { summary: FinanceSummary; onlyActive?: boolean }) {
  const { user } = useAuth()
  const canExport = canExportDocuments(user)
  const [exporting, setExporting] = useState<'pdf' | 'csv' | null>(null)
  const visibleFunds = onlyActive
    ? summary.funds.filter((fund) => fund.fund_status === 'ACTIVE')
    : summary.funds

  async function handleExportFinance(mode: 'pdf' | 'csv') {
    setExporting(mode)
    let expenses: Expense[] = []
    try {
      expenses = await api<Expense[]>('/api/public/expenses')
    } catch {
      expenses = []
    } finally {
      setExporting(null)
    }

    const reportSummary: FinanceSummary = {
      ...summary,
      funds: visibleFunds,
    }
    if (mode === 'pdf') {
      exportFinancialReportPrint(reportSummary, expenses)
    } else {
      exportFinancialReportCsv(reportSummary, expenses)
    }
  }

  return (
    <Card>
      <SectionTitle
        title="Pos keuangan"
        description="Ringkasan saldo per pos kas."
        action={(
          <div className="arrears-heading-actions">
            <span className="tiny-count">{visibleFunds.length} pos</span>
            {canExport && (
              <>
                <Button
                  className="button-small"
                  type="button"
                  variant="secondary"
                  disabled={exporting !== null}
                  onClick={() => void handleExportFinance('pdf')}
                  title="Cetak atau simpan Laporan Keuangan sebagai PDF"
                >
                  <Printer size={14} /> {exporting === 'pdf' ? 'Menyiapkan...' : 'Unduh PDF'}
                </Button>
                <Button
                  className="button-small"
                  type="button"
                  variant="secondary"
                  disabled={exporting !== null}
                  onClick={() => void handleExportFinance('csv')}
                  title="Unduh Laporan Keuangan format Excel / CSV"
                >
                  <Download size={14} /> {exporting === 'csv' ? 'Menyiapkan...' : 'Unduh CSV'}
                </Button>
              </>
            )}
          </div>
        )}
      />
      {visibleFunds.length === 0 ? (
        <div className="empty-inline">Belum ada pos keuangan.</div>
      ) : (
        <div className="fund-grid">
          {visibleFunds.map((fund) => (
            <div className="fund-tile" key={fund.fund_id}>
              <span className={`fund-icon ${fund.fund_type === 'EVENT' ? 'fund-event' : ''}`}>
                {fund.fund_type === 'EVENT' ? <Leaf size={17} /> : <Banknote size={17} />}
              </span>
              <div className="fund-tile-info">
                <strong>{fund.fund_name}</strong>
                <span>{fund.fund_type === 'EVENT' ? 'Kas kegiatan' : 'Iuran rutin'}</span>
              </div>
              <b>{formatCurrency(fund.current_balance)}</b>
            </div>
          ))}
        </div>
      )}
    </Card>
  )
}

function DashboardOverview({
  role,
  summary,
  canViewAnnouncements,
  onOpenAnnouncements,
}: {
  role: UserRole
  summary: FinanceSummary
  canViewAnnouncements: boolean
  onOpenAnnouncements: () => void
}) {
  const description = role === 'WARGA'
    ? 'Informasi kas yang sudah diverifikasi bendahara.'
    : role === 'BENDAHARA'
      ? 'Ringkasan transaksi resmi yang sudah disetujui.'
      : 'Pantauan saldo dan pos keuangan blok.'

  return (
    <div className="workspace-stack">
      <div className="welcome-strip">
        <span className="welcome-icon"><ShieldCheck size={19} /></span>
        <div>
          <strong>Keuangan transparan, lingkungan nyaman.</strong>
          <p>{description}</p>
        </div>
      </div>
      {canViewAnnouncements && (
        <AnnouncementsHighlightCard onOpenAll={onOpenAnnouncements} />
      )}
      {role === 'WARGA' && <WargaRondaInfoCard />}
      <FinancialTrendsCard />
      <FundHighlights summary={summary} onlyActive={role === 'WARGA'} />
      {(role === 'KETUA' || role === 'SEKRETARIS') && <KetuaWorkspace tab="overview" />}
    </div>
  )
}

export function DashboardPage() {
  const { user, signOut } = useAuth()
  const navigate = useNavigate()
  const [today] = useState(
    () => new Intl.DateTimeFormat('id-ID', { dateStyle: 'medium' }).format(new Date()),
  )
  const [activeTab, setActiveTab] = useState<DashboardTab>(() => initialDashboardTab(user))
  const [logoutError, setLogoutError] = useState<string | null>(null)
  const role = user?.role ?? 'WARGA'
  const details = roleDetails[role] ?? {
    label: user?.roleName ?? role,
    subtitle: 'Akses berdasarkan menu yang diberikan administrator.',
    nav: user?.menus.flatMap((menu) => isDashboardTab(menu.key)
      ? [{ id: menu.key, label: menu.label, icon: menuIcons[menu.key] }]
      : []) ?? [],
  }
  const canViewOverview = Boolean(user?.menus.some((menu) => menu.key === 'overview' && menu.canView))
  const canViewReview = Boolean(user?.menus.some((menu) => menu.key === 'review' && menu.canView))
  const canViewBills = Boolean(user?.menus.some((menu) => menu.key === 'bills' && menu.canView))
  const canViewArrears = Boolean(user?.menus.some((menu) => menu.key === 'arrears' && menu.canView))
  const canViewAnnouncements = Boolean(user?.menus.some((menu) => menu.key === 'announcements' && menu.canView))
  const isCustomRole = !roleDetails[role]
  const configuredNav = details.nav.flatMap((item) => {
    const menu = user?.menus.find((entry) => entry.key === item.id && entry.canView)
    return menu ? [{ ...item, label: menu.label }] : []
  })
  const configuredKeys = new Set(details.nav.map((item) => item.id))
  const extraNav = (user?.menus ?? [])
    .filter((menu) => menu.canView && isDashboardTab(menu.key) && !configuredKeys.has(menu.key as DashboardTab))
    .sort((a, b) => a.sortOrder - b.sortOrder)
    .map((menu) => ({
      id: menu.key as DashboardTab,
      label: menu.label,
      icon: menuIcons[menu.key as DashboardTab] ?? LayoutDashboard,
    }))
  const visibleNav = [...configuredNav, ...extraNav]
  const {
    data: summary,
    loading: summaryLoading,
    error: summaryError,
    reload: reloadSummary,
  } = useResource<FinanceSummary>(
    role !== 'ADMIN' && canViewOverview ? '/api/public/summary' : null,
  )
  const {
    data: pendingReviews,
    reload: reloadPendingReviews,
  } = useResource<Payment[]>(
    canViewReview ? '/api/bendahara/payments/pending' : null,
  )
  const {
    data: awaitingTreasuryPayments,
    reload: reloadAwaitingTreasuryPayments,
  } = useResource<Payment[]>(
    role === 'BENDAHARA' ? '/api/bendahara/payments/awaiting-treasury' : null,
  )
  const {
    data: residentBills,
    reload: reloadResidentBills,
  } = useResource<Bill[]>(
    canViewBills ? '/api/warga/bills' : null,
  )
  const {
    data: pendingDigitalDocumentCount,
    error: pendingDigitalDocumentsError,
    reload: reloadPendingDigitalDocuments,
  } = useResource<number>(
    role === 'SEKRETARIS' && canViewArrears
      ? '/api/sekretaris/resident-documents/pending-count'
      : null,
  )
  useEffect(() => {
    if (role !== 'SEKRETARIS' || !canViewArrears) return

    const refreshIfVisible = () => {
      if (document.visibilityState === 'visible') {
        void reloadPendingDigitalDocuments()
      }
    }
    const intervalId = window.setInterval(refreshIfVisible, 30_000)
    window.addEventListener('focus', refreshIfVisible)
    return () => {
      window.clearInterval(intervalId)
      window.removeEventListener('focus', refreshIfVisible)
    }
  }, [canViewArrears, reloadPendingDigitalDocuments, role])
  useEffect(() => {
    if (role !== 'BENDAHARA') return

    const refreshIfVisible = () => {
      if (document.visibilityState === 'visible') {
        void reloadAwaitingTreasuryPayments()
      }
    }
    const intervalId = window.setInterval(refreshIfVisible, 30_000)
    window.addEventListener('focus', refreshIfVisible)
    return () => {
      window.clearInterval(intervalId)
      window.removeEventListener('focus', refreshIfVisible)
    }
  }, [reloadAwaitingTreasuryPayments, role])
  const pendingReviewCount = pendingReviews?.length ?? 0
  const awaitingTreasuryCount = awaitingTreasuryPayments?.length ?? 0
  const unpaidBillCount = residentBills?.filter((bill) => bill.status === 'UNPAID').length ?? 0

  function badgeCountForTab(tab: DashboardTab): number {
    if (tab === 'review') return pendingReviewCount
    if (tab === 'bills') return unpaidBillCount
    if (tab === 'income' && role === 'BENDAHARA') return awaitingTreasuryCount
    if (tab === 'arrears' && role === 'SEKRETARIS') return pendingDigitalDocumentCount ?? 0
    return 0
  }

  const refreshFinance = useCallback(async () => {
    await Promise.all([
      reloadSummary(),
      reloadPendingReviews(),
      reloadResidentBills(),
      reloadAwaitingTreasuryPayments(),
    ])
  }, [
    reloadAwaitingTreasuryPayments,
    reloadPendingReviews,
    reloadResidentBills,
    reloadSummary,
  ])

  function handleTabChange(tab: DashboardTab) {
    setActiveTab(tab)
    if (canViewReview) void reloadPendingReviews()
    if (canViewBills) void reloadResidentBills()
    if (role === 'SEKRETARIS' && canViewArrears) void reloadPendingDigitalDocuments()
    if (role === 'BENDAHARA' && tab === 'income') void reloadAwaitingTreasuryPayments()
  }

  async function handleLogout() {
    setLogoutError(null)
    try {
      await signOut()
      navigate('/', { replace: true })
    } catch (error) {
      setLogoutError(error instanceof Error ? error.message : 'Logout gagal.')
    }
  }

  const pageTitle = activeTab === 'overview'
    ? 'Ringkasan'
    : visibleNav.find((item) => item.id === activeTab)?.label ?? 'Dashboard'

  return (
    <div className="dashboard-page">
      <header className="dashboard-header">
        <a className="brand" href="/" aria-label="KasKita">
          <span className="brand-mark"><Leaf size={19} /></span>
          <span>kaskita<span className="brand-dot">.</span></span>
        </a>
        <div className="header-right">
          <span className="secure-label"><ShieldCheck size={15} /> Data terlindungi</span>
          <NotificationBell
            onNavigateTab={(tab) => {
              if (
                isDashboardTab(tab) &&
                visibleNav.some((item) => item.id === tab)
              ) {
                handleTabChange(tab)
              }
            }}
          />
          <span className="account-chip">
            <span className="account-avatar">{user?.fullName.charAt(0).toUpperCase() ?? 'K'}</span>
            <span className="account-name">{user?.fullName}</span>
            <small>{details.label}</small>
          </span>
          <Button variant="ghost" className="logout-button" onClick={handleLogout} aria-label="Keluar">
            <LogOut size={17} /><span>Keluar</span>
          </Button>
        </div>
      </header>

      <div className="dashboard-layout">
        <aside className="dashboard-sidebar">
          <div className="sidebar-intro">
            <span className="eyebrow">RUANG KERJA</span>
            <strong>{details.label}</strong>
            <p>{details.subtitle}</p>
          </div>
          <nav className="side-nav" aria-label="Navigasi dashboard">
            {visibleNav.map((item) => (
              <NavButton
                key={item.id}
                item={item}
                active={activeTab === item.id}
                badgeCount={badgeCountForTab(item.id)}
                onClick={() => handleTabChange(item.id)}
              />
            ))}
          </nav>
          <div className="sidebar-foot">
            <span className="sidebar-foot-icon"><Bell size={16} /></span>
            <span><b>KasKita v1</b><small>Dibuat oleh suntree.dev</small></span>
          </div>
        </aside>

        <main className="dashboard-main">
          <div className="mobile-nav">
            {visibleNav.map((item) => (
              <NavButton
                key={item.id}
                item={item}
                active={activeTab === item.id}
                badgeCount={badgeCountForTab(item.id)}
                onClick={() => handleTabChange(item.id)}
              />
            ))}
          </div>

          <div className="page-heading">
            <div>
              <span className="eyebrow">{details.label.toUpperCase()}</span>
              <h1>{pageTitle}</h1>
              {!(role === 'WARGA' && activeTab === 'pengurus') && (
                <p>
                  {activeTab === 'overview' && role !== 'ADMIN'
                    ? `Halo, ${user?.fullName}. Berikut kondisi kas terbaru.`
                    : details.subtitle}
                </p>
              )}
            </div>
            <span className="today-label">
              <span className="live-dot" />
              {today}
            </span>
          </div>

          {logoutError && <Notice>{logoutError}</Notice>}
          {visibleNav.length === 0 && (
            <Notice variant="info">Role ini belum memiliki menu. Hubungi ADMIN untuk mengatur permission.</Notice>
          )}
          {role !== 'ADMIN' && summaryError && <Notice>{summaryError}</Notice>}
          {role === 'SEKRETARIS' && pendingDigitalDocumentsError && <Notice>{pendingDigitalDocumentsError}</Notice>}
          {canViewOverview && activeTab !== 'profile' && activeTab !== 'announcements' && activeTab !== 'ledger' && summaryLoading && !summary && (
            <LoadingState label="Memuat ringkasan kas..." />
          )}
          {canViewOverview &&
            activeTab !== 'profile' &&
            activeTab !== 'announcements' &&
            activeTab !== 'ledger' &&
            !(role === 'WARGA' && activeTab === 'pengurus') &&
            summary && <SummaryCards summary={summary} role={role} />}

          {canViewOverview && summary && activeTab === 'overview' && (
            <DashboardOverview
              role={role}
              summary={summary}
              canViewAnnouncements={canViewAnnouncements}
              onOpenAnnouncements={() => handleTabChange('announcements')}
            />
          )}
          {role === 'WARGA' && activeTab !== 'overview' && activeTab !== 'ronda' && activeTab !== 'announcements' && activeTab !== 'ledger' && activeTab !== 'pengurus' && activeTab !== 'rbac' && activeTab !== 'role_menu' && (
            <WargaWorkspace tab={activeTab} onFinanceChange={refreshFinance} />
          )}
          {activeTab === 'pengurus' && <PengurusPanel />}
          {activeTab === 'announcements' && <AnnouncementsPanel />}
          {activeTab === 'ledger' && <GeneralLedgerPanel />}
          {activeTab === 'ronda' && <RondaPanel readonly={role === 'WARGA'} />}
          {role === 'BENDAHARA' && activeTab !== 'overview' && activeTab !== 'ronda' && activeTab !== 'announcements' && activeTab !== 'ledger' && activeTab !== 'pengurus' && activeTab !== 'rbac' && activeTab !== 'role_menu' && (
            <BendaharaWorkspace tab={activeTab} onFinanceChange={refreshFinance} />
          )}
          {role === 'KETUA' && activeTab !== 'overview' && activeTab !== 'ronda' && activeTab !== 'announcements' && activeTab !== 'ledger' && activeTab !== 'pengurus' && activeTab !== 'rbac' && activeTab !== 'role_menu' && (
            <KetuaWorkspace tab={activeTab} />
          )}
          {role === 'SEKRETARIS' && activeTab !== 'overview' && activeTab !== 'ronda' && activeTab !== 'announcements' && activeTab !== 'ledger' && activeTab !== 'pengurus' && activeTab !== 'rbac' && activeTab !== 'role_menu' && (
            <KetuaWorkspace
              tab={activeTab}
              onResidentDocumentReviewed={reloadPendingDigitalDocuments}
            />
          )}
          {isCustomRole && activeTab !== 'ronda' && isBendaharaTab(activeTab) && (
            <BendaharaWorkspace tab={activeTab} onFinanceChange={refreshFinance} />
          )}
          {isCustomRole && activeTab !== 'ronda' && isKetuaTab(activeTab) && <KetuaWorkspace tab={activeTab} />}
          {role === 'ADMIN' && activeTab === 'rbac' && <RbacManagementPanel section="users" />}
          {role === 'ADMIN' && activeTab === 'role_menu' && <RbacManagementPanel section="role-menu" />}

          <footer className="dashboard-footer">
            <span>KasKita v1 · Sistem Manajemen Kas & Lingkungan Blok F & B</span>
            <a
              className="social-ig-link"
              href="https://www.instagram.com/warga_buana2?lqvp=YnFuNmxiMXFtdXN0"
              target="_blank"
              rel="noopener noreferrer"
              aria-label="Instagram @warga_buana2"
            >
              <svg
                width="13"
                height="13"
                viewBox="0 0 24 24"
                fill="none"
                stroke="currentColor"
                strokeWidth="2"
                strokeLinecap="round"
                strokeLinejoin="round"
                aria-hidden="true"
              >
                <rect x="2" y="2" width="20" height="20" rx="5" ry="5" />
                <path d="M16 11.37A4 4 0 1 1 12.63 8 4 4 0 0 1 16 11.37z" />
                <line x1="17.5" y1="6.5" x2="17.51" y2="6.5" />
              </svg>
              <span>@warga_buana2</span>
            </a>
          </footer>
        </main>
      </div>
    </div>
  )
}

function NavButton({
  item,
  active,
  badgeCount = 0,
  onClick,
}: {
  item: NavItem
  active: boolean
  badgeCount?: number
  onClick: () => void
}) {
  const Icon = item.icon
  return (
    <button
      className={`nav-item ${active ? 'nav-item-active' : ''}`}
      type="button"
      onClick={onClick}
      aria-current={active ? 'page' : undefined}
    >
      <Icon size={18} />
      <span>{item.label}</span>
      {badgeCount > 0 && (
        <span className="nav-badge" aria-label={`${badgeCount} item pada ${item.label}`}>
          {badgeCount}
        </span>
      )}
    </button>
  )
}
