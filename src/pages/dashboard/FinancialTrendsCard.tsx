import { useMemo, useState } from 'react'
import { BarChart3, CheckCircle2, Clock3, AlertCircle } from 'lucide-react'
import { Card, LoadingState, SectionTitle } from '../../components/UI'
import { useResource } from '../../hooks/useResource'
import { formatCurrency } from '../../lib/format'
import type { FinancialTrends } from '../../types'

const EMPTY_MONTHLY: FinancialTrends['monthly'] = []

const SHORT_MONTH_FMT = new Intl.DateTimeFormat('id-ID', {
  timeZone: 'UTC',
  month: 'short',
})

const LONG_MONTH_FMT = new Intl.DateTimeFormat('id-ID', {
  timeZone: 'UTC',
  month: 'long',
  year: 'numeric',
})

function formatShortMonth(periodKey: string): string {
  const match = periodKey.match(/^(\d{4})-(\d{2})$/)
  if (!match) return periodKey
  const date = new Date(Date.UTC(Number(match[1]), Number(match[2]) - 1, 15))
  return `${SHORT_MONTH_FMT.format(date)} '${match[1].slice(2)}`
}

function formatLongMonth(periodKey: string): string {
  const match = periodKey.match(/^(\d{4})-(\d{2})$/)
  if (!match) return periodKey
  const date = new Date(Date.UTC(Number(match[1]), Number(match[2]) - 1, 15))
  return LONG_MONTH_FMT.format(date)
}

export function FinancialTrendsCard() {
  const [rangeMonths, setRangeMonths] = useState<6 | 12>(6)
  const resource = useResource<FinancialTrends>(`/api/finance/trends?months=${rangeMonths}`)

  const monthly = resource.data?.monthly ?? EMPTY_MONTHLY
  const compliance = resource.data?.compliance

  const maxValue = useMemo(() => {
    let max = 0
    for (const point of monthly) {
      const inc = Number(point.totalIncome) || 0
      const exp = Number(point.totalExpense) || 0
      if (inc > max) max = inc
      if (exp > max) max = exp
    }
    return max > 0 ? max : 1
  }, [monthly])

  const periodTotals = useMemo(() => {
    let inc = 0n
    let exp = 0n
    for (const point of monthly) {
      inc += BigInt(point.totalIncome || '0')
      exp += BigInt(point.totalExpense || '0')
    }
    return { income: inc, expense: exp, net: inc - exp }
  }, [monthly])

  if (resource.error) {
    return null
  }

  return (
    <div className="trends-grid">
      <Card className="trends-chart-card">
        <SectionTitle
          title="Arus Kas Bulanan"
          description={`Tren pemasukan resmi vs pengeluaran disetujui (${rangeMonths} bulan terakhir).`}
          action={
            <div className="trends-toggle" role="tablist" aria-label="Rentang grafik">
              <button
                type="button"
                role="tab"
                aria-selected={rangeMonths === 6}
                className={rangeMonths === 6 ? 'trends-toggle-active' : ''}
                onClick={() => setRangeMonths(6)}
              >
                6 Bulan
              </button>
              <button
                type="button"
                role="tab"
                aria-selected={rangeMonths === 12}
                className={rangeMonths === 12 ? 'trends-toggle-active' : ''}
                onClick={() => setRangeMonths(12)}
              >
                12 Bulan
              </button>
            </div>
          }
        />

        {resource.loading && !resource.data ? (
          <LoadingState label="Memuat grafik arus kas..." />
        ) : (
          <>
            <div className="trends-summary-strip">
              <div>
                <span>Total Masuk</span>
                <strong className="trends-num-in">{formatCurrency(periodTotals.income)}</strong>
              </div>
              <div>
                <span>Total Keluar</span>
                <strong className="trends-num-out">{formatCurrency(periodTotals.expense)}</strong>
              </div>
              <div>
                <span>Selisih Bersih</span>
                <strong className={periodTotals.net >= 0n ? 'trends-num-in' : 'trends-num-out'}>
                  {formatCurrency(periodTotals.net)}
                </strong>
              </div>
            </div>

            <div className="trends-legend">
              <span><i className="trends-dot trends-dot-in" /> Pemasukan</span>
              <span><i className="trends-dot trends-dot-out" /> Pengeluaran</span>
            </div>

            <div className="trends-bars-scroll">
              <div className="trends-bars">
                {monthly.map((point) => {
                  const inc = Number(point.totalIncome) || 0
                  const exp = Number(point.totalExpense) || 0
                  const incPct = inc > 0 ? Math.max(4, Math.round((inc / maxValue) * 100)) : 0
                  const expPct = exp > 0 ? Math.max(4, Math.round((exp / maxValue) * 100)) : 0
                  const tooltip = `${formatLongMonth(point.periodKey)}\nMasuk: ${formatCurrency(point.totalIncome)}\nKeluar: ${formatCurrency(point.totalExpense)}\nSelisih: ${formatCurrency(point.net)}`
                  return (
                    <div className="trends-bar-col" key={point.periodKey} title={tooltip}>
                      <div className="trends-bar-track">
                        <span
                          className="trends-bar trends-bar-in"
                          style={{ height: `${incPct}%` }}
                        />
                        <span
                          className="trends-bar trends-bar-out"
                          style={{ height: `${expPct}%` }}
                        />
                      </div>
                      <span className="trends-bar-label">{formatShortMonth(point.periodKey)}</span>
                    </div>
                  )
                })}
              </div>
            </div>
          </>
        )}
      </Card>

      <Card className="trends-compliance-card">
        <SectionTitle
          title="Ketertiban Iuran"
          description={
            compliance ? `Periode ${formatLongMonth(compliance.periodKey)}` : 'Rasio pembayaran bulan ini.'
          }
          action={<BarChart3 size={18} color="#2c6d4f" aria-hidden="true" />}
        />

        {resource.loading && !compliance ? (
          <LoadingState label="Menghitung rasio..." />
        ) : compliance ? (
          <div className="compliance-body">
            <div className="compliance-score">
              <strong>{compliance.ratePercent}%</strong>
              <span>
                {compliance.paidHouses} dari {compliance.totalHouses} rumah aktif sudah lunas bulan ini
              </span>
            </div>
            <div className="compliance-progress" role="progressbar" aria-valuenow={compliance.ratePercent} aria-valuemin={0} aria-valuemax={100}>
              <div
                className="compliance-progress-fill"
                style={{ width: `${Math.min(100, Math.max(0, compliance.ratePercent))}%` }}
              />
            </div>
            <div className="compliance-pills">
              <div className="compliance-pill compliance-pill-paid">
                <CheckCircle2 size={14} />
                <span>Lunas</span>
                <b>{compliance.paidHouses}</b>
              </div>
              <div className="compliance-pill compliance-pill-pending">
                <Clock3 size={14} />
                <span>Menunggu</span>
                <b>{compliance.pendingHouses}</b>
              </div>
              <div className="compliance-pill compliance-pill-unpaid">
                <AlertCircle size={14} />
                <span>Belum lunas</span>
                <b>{compliance.unpaidHouses}</b>
              </div>
            </div>
          </div>
        ) : null}
      </Card>
    </div>
  )
}
