import { useMemo, useState } from 'react'
import { Download, Printer, Search, X } from 'lucide-react'
import { useAuth } from '../../auth/AuthContext'
import { Button, Card, EmptyState, LoadingState, Notice, SectionTitle } from '../../components/UI'
import { useResource } from '../../hooks/useResource'
import {
  canExportDocuments,
  exportGeneralLedgerCsv,
  exportGeneralLedgerPrint,
} from '../../lib/export'
import { formatCurrency, formatDate } from '../../lib/format'
import type { FinanceFund, GeneralLedgerResponse } from '../../types'

type PeriodPreset = 'THIS_MONTH' | 'THIS_YEAR' | 'ALL' | 'CUSTOM'

function getJakartaDateParts() {
  const parts = new Intl.DateTimeFormat('en', {
    timeZone: 'Asia/Jakarta',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).formatToParts(new Date())
  const year = parts.find((part) => part.type === 'year')?.value ?? '2026'
  const month = parts.find((part) => part.type === 'month')?.value ?? '01'
  return { year, month }
}

function lastDayOfMonth(year: string, month: string): string {
  const last = new Date(Date.UTC(Number(year), Number(month), 0)).getUTCDate()
  return `${year}-${month}-${String(last).padStart(2, '0')}`
}

export function GeneralLedgerPanel() {
  const { user } = useAuth()
  const canExport = canExportDocuments(user)
  const initial = useMemo(() => getJakartaDateParts(), [])
  const [preset, setPreset] = useState<PeriodPreset>('THIS_MONTH')
  const [customStart, setCustomStart] = useState(`${initial.year}-${initial.month}-01`)
  const [customEnd, setCustomEnd] = useState(lastDayOfMonth(initial.year, initial.month))
  const [fundId, setFundId] = useState('')
  const [search, setSearch] = useState('')

  const fundsResource = useResource<FinanceFund[]>('/api/bendahara/funds')

  const { startDate, endDate, periodLabel } = useMemo(() => {
    if (preset === 'THIS_MONTH') {
      const start = `${initial.year}-${initial.month}-01`
      const end = lastDayOfMonth(initial.year, initial.month)
      return { startDate: start, endDate: end, periodLabel: `Bulan ${initial.year}-${initial.month}` }
    }
    if (preset === 'THIS_YEAR') {
      return {
        startDate: `${initial.year}-01-01`,
        endDate: `${initial.year}-12-31`,
        periodLabel: `Tahun ${initial.year}`,
      }
    }
    if (preset === 'CUSTOM') {
      const label = customStart || customEnd
        ? `${customStart || '...'} s.d. ${customEnd || '...'}`
        : 'Semua waktu'
      return { startDate: customStart, endDate: customEnd, periodLabel: label }
    }
    return { startDate: '', endDate: '', periodLabel: 'Semua periode' }
  }, [customEnd, customStart, initial.month, initial.year, preset])

  const queryPath = useMemo(() => {
    const params = new URLSearchParams()
    if (startDate) params.set('startDate', startDate)
    if (endDate) params.set('endDate', endDate)
    if (fundId) params.set('fundId', fundId)
    const qs = params.toString()
    return qs ? `/api/finance/ledger?${qs}` : '/api/finance/ledger'
  }, [endDate, fundId, startDate])

  const ledgerResource = useResource<GeneralLedgerResponse>(queryPath)
  const ledger = ledgerResource.data

  const selectedFundLabel = useMemo(() => {
    if (!fundId) return 'Semua pos'
    return fundsResource.data?.find((f) => String(f.id) === fundId)?.name ?? `Pos #${fundId}`
  }, [fundId, fundsResource.data])

  const filteredEntries = useMemo(() => {
    const entries = ledger?.entries ?? []
    const q = search.trim().toLocaleLowerCase('id')
    if (!q) return entries
    return entries.filter((entry) =>
      `${entry.description} ${entry.fundName} ${entry.txDate}`.toLocaleLowerCase('id').includes(q),
    )
  }, [ledger?.entries, search])

  return (
    <div className="workspace-stack">
      <Card>
        <SectionTitle
          title="Buku Kas Umum (Mutasi Kronologis)"
          description="Gabungan seluruh pemasukan resmi diterima & pengeluaran disetujui beserta saldo berjalan."
          action={
            canExport && ledger ? (
              <div className="arrears-heading-actions">
                <Button
                  className="button-small"
                  type="button"
                  variant="secondary"
                  onClick={() =>
                    exportGeneralLedgerPrint(
                      { ...ledger, entries: filteredEntries },
                      periodLabel,
                      selectedFundLabel,
                    )
                  }
                >
                  <Printer size={14} /> Unduh PDF
                </Button>
                <Button
                  className="button-small"
                  type="button"
                  variant="secondary"
                  onClick={() =>
                    exportGeneralLedgerCsv(
                      { ...ledger, entries: filteredEntries },
                      periodLabel,
                      selectedFundLabel,
                    )
                  }
                >
                  <Download size={14} /> Unduh CSV
                </Button>
              </div>
            ) : undefined
          }
        />

        <div className="payment-filter-panel">
          <div className="payment-filter-heading">
            <strong>Filter Periode & Pos · {periodLabel}</strong>
            {(preset !== 'THIS_MONTH' || fundId || search) && (
              <button
                type="button"
                className="payment-filter-reset"
                onClick={() => {
                  setPreset('THIS_MONTH')
                  setFundId('')
                  setSearch('')
                }}
              >
                Reset filter
              </button>
            )}
          </div>
          <div className="payment-filter-controls">
            <label className="payment-filter-search">
              <Search size={14} aria-hidden="true" />
              <input
                value={search}
                onChange={(event) => setSearch(event.target.value)}
                placeholder="Cari keterangan atau pos..."
                aria-label="Cari mutasi buku kas"
              />
              {search && (
                <button type="button" onClick={() => setSearch('')} aria-label="Hapus pencarian">
                  <X size={13} />
                </button>
              )}
            </label>
            <select
              value={preset}
              onChange={(event) => setPreset(event.target.value as PeriodPreset)}
              aria-label="Pilih periode buku kas"
            >
              <option value="THIS_MONTH">Bulan ini</option>
              <option value="THIS_YEAR">Tahun ini</option>
              <option value="ALL">Semua waktu</option>
              <option value="CUSTOM">Rentang kustom</option>
            </select>
            <select
              value={fundId}
              onChange={(event) => setFundId(event.target.value)}
              aria-label="Filter pos keuangan"
            >
              <option value="">Semua pos</option>
              {(fundsResource.data ?? []).map((fund) => (
                <option key={fund.id} value={String(fund.id)}>
                  {fund.name}
                </option>
              ))}
            </select>
          </div>

          {preset === 'CUSTOM' && (
            <div className="ledger-custom-dates">
              <label className="field">
                <span>Dari tanggal</span>
                <input
                  type="date"
                  value={customStart}
                  onChange={(event) => setCustomStart(event.target.value)}
                />
              </label>
              <label className="field">
                <span>Sampai tanggal</span>
                <input
                  type="date"
                  value={customEnd}
                  onChange={(event) => setCustomEnd(event.target.value)}
                />
              </label>
            </div>
          )}
        </div>

        {ledgerResource.error && <Notice>{ledgerResource.error}</Notice>}

        {ledger && (
          <div className="ledger-summary-grid">
            <div className="ledger-summary-tile">
              <span>Saldo awal</span>
              <strong>{formatCurrency(ledger.openingBalance)}</strong>
            </div>
            <div className="ledger-summary-tile ledger-tile-in">
              <span>Total masuk (kredit)</span>
              <strong>{formatCurrency(ledger.totalCredit)}</strong>
            </div>
            <div className="ledger-summary-tile ledger-tile-out">
              <span>Total keluar (debit)</span>
              <strong>{formatCurrency(ledger.totalDebit)}</strong>
            </div>
            <div className="ledger-summary-tile ledger-tile-balance">
              <span>Saldo akhir</span>
              <strong>{formatCurrency(ledger.closingBalance)}</strong>
            </div>
          </div>
        )}

        {ledgerResource.loading && !ledger ? (
          <LoadingState label="Memuat buku kas umum..." />
        ) : filteredEntries.length === 0 ? (
          <EmptyState
            title="Belum ada mutasi pada periode ini"
            description="Ubah rentang periode atau filter pos untuk melihat transaksi lain."
          />
        ) : (
          <div className="ledger-table-wrap">
            <table className="ledger-table">
              <thead>
                <tr>
                  <th>Tanggal</th>
                  <th>Pos Kas</th>
                  <th>Keterangan</th>
                  <th className="text-right">Masuk (+)</th>
                  <th className="text-right">Keluar (−)</th>
                  <th className="text-right">Saldo Berjalan</th>
                </tr>
              </thead>
              <tbody>
                {filteredEntries.map((entry) => (
                  <tr key={entry.key}>
                    <td className="ledger-nowrap">{formatDate(entry.txDate)}</td>
                    <td>
                      <span className="ledger-fund-chip">{entry.fundName}</span>
                    </td>
                    <td>
                      <div className="ledger-desc">{entry.description}</div>
                      <small className="ledger-method">
                        {entry.method === 'CASH'
                          ? 'Tunai'
                          : entry.method === 'TRANSFER'
                            ? 'Transfer'
                            : 'Pengeluaran'}
                      </small>
                    </td>
                    <td className="text-right ledger-nowrap ledger-credit">
                      {BigInt(entry.credit) > 0n ? `+${formatCurrency(entry.credit)}` : '—'}
                    </td>
                    <td className="text-right ledger-nowrap ledger-debit">
                      {BigInt(entry.debit) > 0n ? `−${formatCurrency(entry.debit)}` : '—'}
                    </td>
                    <td className="text-right ledger-nowrap ledger-balance">
                      <strong>{formatCurrency(entry.runningBalance)}</strong>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>
    </div>
  )
}
