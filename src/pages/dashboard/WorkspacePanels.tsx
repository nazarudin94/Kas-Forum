import type { ChangeEvent, FormEvent } from "react";
import { useEffect, useRef, useState } from "react";
import {
  ArrowDownLeft,
  ArrowUpRight,
  Ban,
  CalendarCheck,
  Check,
  Copy,
  Download,
  Eye,
  EyeOff,
  FileCheck,
  FileCheck2,
  FileImage,
  FileText,
  KeyRound,
  MessageCircle,
  Pencil,
  Phone,
  Plus,
  Power,
  Printer,
  RefreshCw,
  Search,
  Shield,
  Trash2,
  Upload,
  UsersRound,
  Wallet,
  X,
} from "lucide-react";
import {
  Button,
  Card,
  EmptyState,
  LoadingState,
  MoneyInput,
  Notice,
  SectionTitle,
  StatusBadge,
} from "../../components/UI";
import { useAuth } from "../../auth/AuthContext";
import { useResource } from "../../hooks/useResource";
import { api, jsonBody } from "../../lib/api";
import {
  canExportDocuments,
  exportApprovedMonthlyPaymentsCsv,
  exportApprovedMonthlyPaymentsPrint,
  exportExpensesCsv,
  exportExpensesPrint,
  exportRondaScheduleCsv,
  exportRondaSchedulePrint,
  exportWargaListCsv,
  exportWargaListPrint,
  printPaymentReceipt,
} from "../../lib/export";
import {
  formatCurrency,
  formatDate,
  formatNominalInput,
  parseNominalInput,
} from "../../lib/format";
import { downloadFile } from "../../lib/download";
import {
  getProofSignedUrl,
  getResidentDocumentSignedUrl,
  uploadPaymentProof,
  uploadResidentDocument,
} from "../../lib/storage";
import type {
  Bill,
  Expense,
  FinanceFund,
  HouseArrears,
  HouseResidentDocumentStatus,
  HouseOccupancyStatus,
  Payment,
  PaymentBillOption,
  PaymentSettings,
  RondaDayKey,
  RondaSchedule,
  ResidentDocument,
  ResidentDocumentType,
  TenantAccount,
  UnpaidHouseBill,
  WargaProfile,
} from "../../types";

const qrisImage = import.meta.env.VITE_QRIS_IMAGE_URL?.trim() || "/qris.jpeg";
const jakartaDateFormatter = new Intl.DateTimeFormat("en", {
  timeZone: "Asia/Jakarta",
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
});

type BillDueState = "overdue" | "due-soon" | "due" | "upcoming";
const BILL_DUE_SOON_DAYS = 10;
const BILL_DUE_LABEL: Record<BillDueState, string> = {
  overdue: "Terlewat",
  "due-soon": "Segera jatuh tempo",
  due: "Jatuh tempo",
  upcoming: "Belum jatuh tempo",
};

const periodLabelFormatter = new Intl.DateTimeFormat("id-ID", {
  timeZone: "UTC",
  month: "long",
  year: "numeric",
});

function formatPeriodLabel(periodKey: string): string {
  const match = periodKey.match(/^(\d{4})-(\d{2})$/);
  if (!match) return periodKey;
  const date = new Date(Date.UTC(Number(match[1]), Number(match[2]) - 1, 15));
  if (Number.isNaN(date.getTime())) return periodKey;
  return periodLabelFormatter.format(date);
}

function getJakartaDateKey() {
  const parts = jakartaDateFormatter.formatToParts(new Date());
  const getPart = (type: "year" | "month" | "day") =>
    parts.find((part) => part.type === type)?.value ?? "";

  return `${getPart("year")}-${getPart("month")}-${getPart("day")}`;
}

function getBillDueState(
  dueDate: string | null | undefined,
  periodKey: string,
): BillDueState {
  const today = getJakartaDateKey();
  const dateKey = dueDate?.slice(0, 10);
  if (dateKey) {
    const [dueYear, dueMonth, dueDay] = dateKey.split("-").map(Number);
    const [todayYear, todayMonth, todayDay] = today.split("-").map(Number);
    const daysUntilDue = Math.round(
      (Date.UTC(dueYear, dueMonth - 1, dueDay) -
        Date.UTC(todayYear, todayMonth - 1, todayDay)) /
        86_400_000,
    );
    if (daysUntilDue < 0) return "overdue";
    if (daysUntilDue === 0) return "due";
    if (daysUntilDue <= BILL_DUE_SOON_DAYS) return "due-soon";
    return "upcoming";
  }

  const currentPeriod = today.slice(0, 7);
  if (periodKey < currentPeriod) return "overdue";
  if (periodKey === currentPeriod) return "due";
  return "upcoming";
}

function BillDueBadge({
  dueDate,
  periodKey,
}: {
  dueDate: string | null | undefined;
  periodKey: string;
}) {
  const state = getBillDueState(dueDate, periodKey);
  const colorState = state === "due-soon" ? "due" : state;

  return (
    <span className={`bill-due-badge bill-due-${colorState}`}>
      {BILL_DUE_LABEL[state]}
    </span>
  );
}

interface PaymentOptionGroup {
  fundId: number;
  fundName: string;
  options: PaymentBillOption[];
}

function groupPaymentOptions(options: PaymentBillOption[]) {
  const groups = new Map<number, PaymentOptionGroup>();
  for (const option of options) {
    let group = groups.get(option.fundId);
    if (!group) {
      group = {
        fundId: option.fundId,
        fundName: option.fundName,
        options: [],
      };
      groups.set(option.fundId, group);
    }
    group.options.push(option);
  }
  return [...groups.values()];
}

function PaymentOptionCheckbox({
  bill,
  selected,
  disabled,
  onChange,
}: {
  bill: PaymentBillOption;
  selected: boolean;
  disabled: boolean;
  onChange: (key: string, checked: boolean) => void;
}) {
  return (
    <label
      className={`bill-payment-option${selected ? " bill-payment-option-selected" : ""}`}
    >
      <input
        type="checkbox"
        checked={selected}
        onChange={(event) => onChange(bill.key, event.target.checked)}
        disabled={disabled}
      />
      <span className="bill-payment-option-main">
        <strong>{bill.periodKey}</strong>
        <small>
          {bill.isFuture
            ? "Prabayar"
            : bill.fundType === "EVENT"
              ? "Kegiatan"
              : "Iuran rutin"}
        </small>
        <BillDueBadge dueDate={bill.dueDate} periodKey={bill.periodKey} />
      </span>
      <strong className="bill-payment-option-amount">
        {formatCurrency(bill.amountDue)}
      </strong>
    </label>
  );
}

type PanelTab =
  | "overview"
  | "bills"
  | "expenses"
  | "profile"
  | "review"
  | "funds"
  | "income"
  | "arrears"
  | "verification"
  | "ronda";

interface WorkspaceProps {
  tab: PanelTab;
  onFinanceChange?: () => Promise<void>;
  onResidentDocumentReviewed?: () => Promise<void>;
}

export function WargaWorkspace({
  tab,
  onFinanceChange = async () => {},
}: WorkspaceProps) {
  if (tab === "expenses") {
    return <ReadonlyExpensePanel endpoint="/api/public/expenses" />;
  }
  if (tab === "profile") {
    return <WargaProfilePanel />;
  }
  return (
    <WargaBillsPanel
      onFinanceChange={onFinanceChange}
      showPaymentMethods={tab === "bills"}
    />
  );
}

export function BendaharaWorkspace({
  tab,
  onFinanceChange = async () => {},
}: WorkspaceProps) {
  if (tab === "review")
    return <PaymentReviewPanel onFinanceChange={onFinanceChange} />;
  if (tab === "funds") return <FundsPanel onFinanceChange={onFinanceChange} />;
  if (tab === "expenses")
    return <BendaharaExpensePanel onFinanceChange={onFinanceChange} />;
  if (tab === "income")
    return <IncomePanel onFinanceChange={onFinanceChange} />;
  return null;
}

export function KetuaWorkspace({
  tab,
  onResidentDocumentReviewed,
}: WorkspaceProps) {
  if (tab === "arrears")
    return (
      <ArrearsPanel onResidentDocumentReviewed={onResidentDocumentReviewed} />
    );
  if (tab === "expenses")
    return <ReadonlyExpensePanel endpoint="/api/ketua/expenses" />;
  if (tab === "verification") return <VerificationPanel />;
  return (
    <div className="workspace-stack">
      <ArrearsPanel compact />
      <VerificationPanel compact />
    </div>
  );
}

function WargaBillsPanel({
  onFinanceChange,
  showPaymentMethods,
}: {
  onFinanceChange: () => Promise<void>;
  showPaymentMethods: boolean;
}) {
  const billsResource = useResource<Bill[]>("/api/warga/bills");
  const paymentOptionsResource = useResource<PaymentBillOption[]>(
    "/api/warga/payment-options",
  );
  const paymentSettingsResource = useResource<PaymentSettings>(
    "/api/payment-settings",
  );
  const paymentsResource = useResource<Payment[]>("/api/warga/payments");
  const [selectedBillKeys, setSelectedBillKeys] = useState<string[]>([]);
  const [paymentSearch, setPaymentSearch] = useState("");
  const [notes, setNotes] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [success, setSuccess] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const [selectedFile, setSelectedFile] = useState<File | null>(null);
  const [previewUrl, setPreviewUrl] = useState<string | null>(null);
  const [uploadProgress, setUploadProgress] = useState<string | null>(null);
  const [qrisDownloadError, setQrisDownloadError] = useState<string | null>(
    null,
  );
  const [qrisDownloadSuccess, setQrisDownloadSuccess] = useState<string | null>(
    null,
  );
  const [downloadingQris, setDownloadingQris] = useState(false);
  const fileInputRef = useRef<HTMLInputElement>(null);

  const bills = billsResource.data ?? [];
  const paymentOptions = paymentOptionsResource.data ?? [];
  const maxPrepaymentMonths =
    paymentSettingsResource.data?.maxPrepaymentMonths ?? 12;
  const paymentOptionGroups = groupPaymentOptions(paymentOptions).filter(
    (group) =>
      group.fundName
        .toLocaleLowerCase("id")
        .includes(paymentSearch.trim().toLocaleLowerCase("id")),
  );
  const selectedBills = paymentOptions.filter((bill) =>
    selectedBillKeys.includes(bill.key),
  );
  const selectedAmount = selectedBills.reduce(
    (total, bill) => total + Number(bill.amountDue),
    0,
  );
  const selectedAmountIsValid =
    Number.isSafeInteger(selectedAmount) && selectedAmount > 0;

  function handleFileChange(event: ChangeEvent<HTMLInputElement>) {
    const file = event.target.files?.[0];
    if (!file) {
      setSelectedFile(null);
      if (previewUrl) URL.revokeObjectURL(previewUrl);
      setPreviewUrl(null);
      return;
    }

    if (!file.type.startsWith("image/")) {
      setError("Hanya berkas gambar (JPG, PNG, WebP) yang diperbolehkan.");
      return;
    }

    if (previewUrl) URL.revokeObjectURL(previewUrl);
    setSelectedFile(file);
    setPreviewUrl(URL.createObjectURL(file));
    setError(null);
  }

  function clearSelectedFile() {
    setSelectedFile(null);
    if (previewUrl) URL.revokeObjectURL(previewUrl);
    setPreviewUrl(null);
    if (fileInputRef.current) fileInputRef.current.value = "";
  }

  async function submitPayment(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (selectedBills.length === 0) {
      setError("Pilih setidaknya satu tagihan yang akan dibayar.");
      return;
    }
    if (!selectedFile) {
      setError("Silakan pilih foto / tangkapan layar bukti transfer.");
      return;
    }

    if (!selectedAmountIsValid) {
      setError(
        "Total tagihan tidak dapat diproses dengan aman. Hubungi bendahara.",
      );
      return;
    }

    setSubmitting(true);
    setError(null);
    setSuccess(null);
    setUploadProgress("Mengompresi & mengunggah bukti...");

    try {
      const storagePath = await uploadPaymentProof(selectedFile);

      setUploadProgress("Mengirim pengajuan...");
      await api("/api/warga/payments", {
        method: "POST",
        body: jsonBody({
          billIds: selectedBills
            .filter((bill) => !bill.isFuture && bill.billId !== null)
            .map((bill) => bill.billId),
          futureBills: selectedBills
            .filter((bill) => bill.isFuture)
            .map((bill) => ({
              fundId: bill.fundId,
              periodKey: bill.periodKey,
              amountDue: String(bill.amountDue),
            })),
          proofUrl: storagePath,
          ...(notes.trim() ? { notes: notes.trim() } : {}),
        }),
      });
      setSuccess(
        `${selectedBills.length} pengajuan dengan total ${formatCurrency(selectedAmount)} terkirim. Bukti transfer menunggu verifikasi bendahara untuk setiap tagihan.`,
      );
      setSelectedBillKeys([]);
      clearSelectedFile();
      setNotes("");
      await Promise.all([
        billsResource.reload(),
        paymentOptionsResource.reload(),
        paymentsResource.reload(),
        onFinanceChange(),
      ]);
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Pengajuan pembayaran gagal.",
      );
    } finally {
      setSubmitting(false);
      setUploadProgress(null);
    }
  }

  async function handleQrisDownload() {
    setDownloadingQris(true);
    setQrisDownloadError(null);
    setQrisDownloadSuccess(null);
    try {
      await downloadFile(
        new URL(qrisImage, window.location.href).toString(),
        "QRIS-KasKita.jpeg",
      );
      setQrisDownloadSuccess(
        "Unduhan QRIS dimulai. Periksa folder Download di perangkat Anda.",
      );
    } catch (reason) {
      setQrisDownloadError(
        reason instanceof Error ? reason.message : "Unduh QRIS gagal.",
      );
    } finally {
      setDownloadingQris(false);
    }
  }

  function handleBillSelectionChange(key: string, checked: boolean) {
    setSelectedBillKeys((current) =>
      checked
        ? current.includes(key)
          ? current
          : [...current, key]
        : current.filter((selectedKey) => selectedKey !== key),
    );
  }

  function renderPaymentCategory(
    title: string,
    options: PaymentBillOption[],
  ) {
    if (options.length === 0) return null;
    return (
      <section className="bill-payment-category" key={title}>
        <h4>
          {title} <span>{options.length}</span>
        </h4>
        <div className="bill-payment-category-options">
          {options.map((bill) => (
            <PaymentOptionCheckbox
              key={bill.key}
              bill={bill}
              selected={selectedBillKeys.includes(bill.key)}
              disabled={submitting}
              onChange={handleBillSelectionChange}
            />
          ))}
        </div>
      </section>
    );
  }

  return (
    <div className="workspace-stack">
      <Card>
        <SectionTitle
          title="Tagihan rumah"
          description="Tagihan rumah Anda, termasuk iuran bulanan yang masih tertunggak."
          action={<span className="tiny-count">{bills.length} tagihan</span>}
        />
        {billsResource.error && <Notice>{billsResource.error}</Notice>}
        {paymentOptionsResource.error && (
          <Notice>{paymentOptionsResource.error}</Notice>
        )}
        {paymentOptionsResource.loading && !paymentOptionsResource.data && (
          <LoadingState label="Memuat pilihan pembayaran..." />
        )}
        {billsResource.loading && !billsResource.data ? (
          <LoadingState />
        ) : bills.length === 0 ? (
          <EmptyState
            title="Belum ada tagihan"
            description="Tagihan dari bendahara akan muncul di sini."
          />
        ) : (
          <div className="bill-list">
            {bills.map((bill) => (
              <article className="bill-row" key={bill.id}>
                <span
                  className={`bill-icon ${bill.status === "PAID" ? "bill-icon-paid" : ""}`}
                >
                  <Wallet size={19} />
                </span>
                <div className="bill-main">
                  <strong>{bill.fundName}</strong>
                  <span>
                    {bill.periodKey} ·{" "}
                    {bill.fundType === "EVENT" ? "Kegiatan" : "Iuran rutin"}
                  </span>
                  {bill.dueDate && (
                    <small className="due-date-label">
                      Batas bayar: <b>{formatDate(bill.dueDate)}</b>
                    </small>
                  )}
                </div>
                <div className="bill-amount">
                  <strong>{formatCurrency(bill.amountDue)}</strong>
                  {bill.status === "UNPAID" ? (
                    <BillDueBadge
                      dueDate={bill.dueDate}
                      periodKey={bill.periodKey}
                    />
                  ) : (
                    <StatusBadge status={bill.status} />
                  )}
                </div>
              </article>
            ))}
          </div>
        )}
      </Card>

      {showPaymentMethods && (
        <Card>
          <SectionTitle
            title="Metode pembayaran"
            description="Pilih salah satu cara berikut untuk melunasi tagihan."
          />
          <div className="payment-method-grid">
            <article className="payment-method-item">
              <span className="payment-method-number">01</span>
              <div>
                <strong>Tunai ke Bendahara</strong>
                <p>
                  Serahkan uang sesuai nominal tagihan kepada Bendahara atau
                  perwakilan pengurus yang ditunjuk. Status tagihan akan berubah
                  menjadi lunas setelah pembayaran diterima dan dicatat oleh
                  pengurus.
                </p>
              </div>
            </article>
            <article className="payment-method-item">
              <span className="payment-method-number">02</span>
              <div>
                <strong>Via QRIS</strong>
                <p>
                  Pindai QRIS dan bayar sesuai nominal tagihan. Anda dapat
                  membayar beberapa bulan sekaligus dengan satu transfer;
                  pilih semua tagihan yang dibayar, lalu unggah bukti transfer
                  untuk totalnya. Setiap tagihan diverifikasi oleh Bendahara.
                </p>
              </div>
            </article>
          </div>
        </Card>
      )}

      <Card>
        <SectionTitle
          title="Pembayaran via QRIS"
          description="Pindai QRIS ini untuk membayar tagihan. Unggah bukti transfer setelah pembayaran berhasil."
          action={
            <Button
              type="button"
              variant="secondary"
              className="button-small qris-download-button"
              onClick={() => void handleQrisDownload()}
              disabled={downloadingQris}
            >
              <Download size={14} />{" "}
              {downloadingQris ? "Mengunduh..." : "Unduh QRIS"}
            </Button>
          }
        />
        {qrisDownloadError && <Notice>{qrisDownloadError}</Notice>}
        {qrisDownloadSuccess && (
          <Notice variant="success">{qrisDownloadSuccess}</Notice>
        )}
        <div className="qris-payment-frame">
          <img
            src={qrisImage}
            alt="Kode QRIS Dua Saudara, Makanan & Minuman - KP Gunting"
            className="qris-payment-image"
          />
        </div>
      </Card>

      {paymentOptions.length > 0 && (
        <Card className="payment-form-card">
          <SectionTitle
            title="Ajukan pembayaran"
            description={
              maxPrepaymentMonths > 0
                ? `Cari dan buka POS untuk memilih periode tagihan. Prabayar tersedia s.d. ${maxPrepaymentMonths} bulan ke depan.`
                : "Cari dan buka POS untuk memilih periode tagihan."
            }
          />
          {error && <Notice>{error}</Notice>}
          {success && <Notice variant="success">{success}</Notice>}
          <form className="form-grid" onSubmit={submitPayment}>
            <div className="field field-wide">
              <span>Cari dan pilih tagihan yang dibayar</span>
              <label className="bill-payment-search">
                <Search size={16} aria-hidden="true" />
                <input
                  type="search"
                  value={paymentSearch}
                  onChange={(event) => setPaymentSearch(event.target.value)}
                  placeholder="Cari nama POS..."
                  aria-label="Cari pos keuangan"
                />
              </label>
              <div className="bill-payment-selection">
                {paymentOptionGroups.length === 0 ? (
                  <p className="bill-payment-empty">
                    {paymentSearch.trim()
                      ? "POS tidak ditemukan. Coba kata kunci lain."
                      : "Tidak ada tagihan yang dapat dipilih."}
                  </p>
                ) : (
                  paymentOptionGroups.map((group) => {
                    const overdue = group.options.filter(
                      (bill) =>
                        !bill.isFuture &&
                        getBillDueState(bill.dueDate, bill.periodKey) ===
                          "overdue",
                    );
                    const dueSoon = group.options.filter((bill) => {
                      if (bill.isFuture) return false;
                      const state = getBillDueState(
                        bill.dueDate,
                        bill.periodKey,
                      );
                      return state === "due" || state === "due-soon";
                    });
                    const upcoming = group.options.filter(
                      (bill) =>
                        !bill.isFuture &&
                        getBillDueState(bill.dueDate, bill.periodKey) ===
                          "upcoming",
                    );
                    const future = group.options.filter((bill) => bill.isFuture);
                    const selectedCount = group.options.filter((bill) =>
                      selectedBillKeys.includes(bill.key),
                    ).length;

                    return (
                      <details
                        className="bill-payment-fund-group"
                        key={group.fundId}
                      >
                        <summary>
                          <span className="bill-payment-fund-name">
                            <strong>{group.fundName}</strong>
                            <small>
                              {group.options.length} periode tersedia
                            </small>
                          </span>
                          {selectedCount > 0 && (
                            <span className="bill-payment-group-selected">
                              {selectedCount} dipilih
                            </span>
                          )}
                        </summary>
                        <div className="bill-payment-fund-options">
                          {renderPaymentCategory("Terlewat", overdue)}
                          {renderPaymentCategory(
                            "Jatuh tempo / segera",
                            dueSoon,
                          )}
                          {renderPaymentCategory(
                            "Belum jatuh tempo",
                            upcoming,
                          )}
                          {future.length > 0 && (
                            <details className="bill-payment-prepayment">
                              <summary>
                                Prabayar · {future.length} bulan
                              </summary>
                              <div className="bill-payment-category-options">
                                {future.map((bill) => (
                                  <PaymentOptionCheckbox
                                    key={bill.key}
                                    bill={bill}
                                    selected={selectedBillKeys.includes(
                                      bill.key,
                                    )}
                                    disabled={submitting}
                                    onChange={handleBillSelectionChange}
                                  />
                                ))}
                              </div>
                            </details>
                          )}
                        </div>
                      </details>
                    );
                  })
                )}
              </div>
            </div>
            <label className="field field-wide">
              <span>Total pembayaran ({selectedBills.length} tagihan)</span>
              <input
                value={selectedAmountIsValid ? formatCurrency(selectedAmount) : "—"}
                readOnly
              />
              <small>
                Jika membayar beberapa bulan sekaligus, transfer sesuai total
                ini dan unggah satu bukti untuk seluruh tagihan terpilih.
              </small>
              <span className="bill-payment-selected-summary" aria-live="polite">
                {selectedBills.length === 0
                  ? "Belum ada tagihan yang dipilih."
                  : selectedBills
                      .map((bill) => `${bill.fundName} · ${bill.periodKey}`)
                      .join(", ")}
              </span>
            </label>
            <div className="field field-wide">
              <span>Foto / Tangkapan layar bukti transfer</span>
              <div className="proof-upload-zone">
                {!selectedFile ? (
                  <div>
                    <label
                      className="button button-secondary"
                      style={{
                        display: "inline-flex",
                        alignItems: "center",
                        gap: "6px",
                        cursor: "pointer",
                      }}
                    >
                      <Upload size={16} /> Pilih foto bukti transfer
                      <input
                        ref={fileInputRef}
                        type="file"
                        accept="image/png,image/jpeg,image/webp"
                        style={{ display: "none" }}
                        onChange={handleFileChange}
                        disabled={submitting}
                      />
                    </label>
                    <p
                      style={{
                        margin: "6px 0 0",
                        fontSize: "11px",
                        color: "#6d7d74",
                      }}
                    >
                      Format JPG, PNG, atau WebP. Otomatis dikompresi menjadi
                      WebP hemat kuota.
                    </p>
                  </div>
                ) : (
                  <div className="proof-preview-wrapper">
                    {previewUrl && (
                      <img
                        src={previewUrl}
                        alt="Pratinjau bukti transfer"
                        className="proof-preview-img"
                      />
                    )}
                    <div className="proof-preview-meta">
                      <strong>{selectedFile.name}</strong>
                      <span>
                        Ukuran asli: {(selectedFile.size / 1024).toFixed(0)} KB
                        (akan dikompresi)
                      </span>
                      <Button
                        type="button"
                        variant="ghost"
                        className="button-small"
                        onClick={clearSelectedFile}
                        disabled={submitting}
                        style={{
                          alignSelf: "flex-start",
                          marginTop: "4px",
                          color: "#a2483e",
                        }}
                      >
                        <X size={13} /> Ganti foto
                      </Button>
                    </div>
                  </div>
                )}
              </div>
            </div>
            <label className="field field-wide">
              <span>
                Catatan <small>(opsional)</small>
              </span>
              <input
                maxLength={255}
                placeholder="Contoh: transfer tanggal 22 November"
                value={notes}
                onChange={(event) => setNotes(event.target.value)}
              />
            </label>
            <div className="field-wide form-actions">
              <Button
                type="submit"
                disabled={submitting || selectedBills.length === 0 || !selectedAmountIsValid}
              >
                {submitting
                  ? (uploadProgress ?? "Mengirim...")
                  : "Kirim pengajuan"}
                <ArrowUpRight size={17} />
              </Button>
              <span className="form-footnote">
                Saldo resmi berubah setelah disetujui bendahara.
              </span>
            </div>
          </form>
        </Card>
      )}

      <Card>
        <SectionTitle
          title="Riwayat pembayaran"
          description="Status pengajuan dan pembayaran rumah Anda."
        />
        {paymentsResource.error && <Notice>{paymentsResource.error}</Notice>}
        {paymentsResource.loading && !paymentsResource.data ? (
          <LoadingState />
        ) : !paymentsResource.data?.length ? (
          <EmptyState
            title="Belum ada riwayat"
            description="Pembayaran yang Anda ajukan akan tercatat di sini."
          />
        ) : (
          <div className="activity-list">
            {paymentsResource.data.map((payment) => (
              <article className="activity-row" key={payment.id}>
                <span
                  className={`activity-icon ${payment.status === "APPROVED" ? "activity-approved" : payment.status === "REJECTED" ? "activity-rejected" : "activity-pending"}`}
                >
                  {payment.status === "APPROVED" ? (
                    <Check size={17} />
                  ) : payment.status === "REJECTED" ? (
                    <X size={17} />
                  ) : (
                    <RefreshCw size={17} />
                  )}
                </span>
                <div className="activity-main">
                  <strong>{payment.fundName}</strong>
                  <span>
                    {payment.periodKey ? `Periode ${payment.periodKey} · ` : ""}
                    {payment.createdAt
                      ? formatDate(payment.createdAt)
                      : "Pembayaran"}
                  </span>
                  {payment.rejectReason && (
                    <small className="reject-note">
                      Alasan: {payment.rejectReason}
                    </small>
                  )}
                </div>
                <div className="activity-amount">
                  <strong>{formatCurrency(payment.amountPaid)}</strong>
                  <StatusBadge status={payment.status} />
                  {payment.status === "APPROVED" && (
                    <Button
                      type="button"
                      variant="secondary"
                      className="button-small"
                      onClick={() => {
                        const periodKey = bills.find(
                          (bill) => bill.id === payment.billId,
                        )?.periodKey ?? payment.periodKey ?? undefined;
                        printPaymentReceipt(payment, periodKey);
                      }}
                    >
                      <Printer size={14} /> Kwitansi
                    </Button>
                  )}
                </div>
              </article>
            ))}
          </div>
        )}
      </Card>
    </div>
  );
}

function WargaProfilePanel() {
  const profileResource = useResource<WargaProfile>("/api/warga/profile");
  const { user, refreshUser, changePassword } = useAuth();
  const canUpdate = Boolean(
    user?.menus.some((menu) => menu.key === "profile" && menu.canUpdate),
  );

  if (profileResource.loading && !profileResource.data) {
    return (
      <Card>
        <LoadingState label="Memuat profil warga..." />
      </Card>
    );
  }

  if (profileResource.error || !profileResource.data) {
    return (
      <Card>
        <Notice>
          {profileResource.error ?? "Profil warga tidak ditemukan."}
        </Notice>
      </Card>
    );
  }

  const profile = profileResource.data;
  const profileKey = `${profile.residentType}|${profile.fullName}|${profile.headName}|${profile.occupancyStatus}|${profile.phone ?? ""}|${profile.phoneMasked ?? ""}`;

  return (
    <WargaProfileContent
      key={profileKey}
      profile={profile}
      canUpdate={canUpdate}
      onProfileSaved={async () => {
        await Promise.all([profileResource.reload(), refreshUser()]);
      }}
      onChangePassword={changePassword}
    />
  );
}

function WargaProfileContent({
  profile,
  canUpdate,
  onProfileSaved,
  onChangePassword,
}: {
  profile: WargaProfile;
  canUpdate: boolean;
  onProfileSaved: () => Promise<void>;
  onChangePassword: (password: string) => Promise<void>;
}) {
  const editProfileDialog = useRef<HTMLDialogElement>(null);
  const [fullName, setFullName] = useState(profile.fullName);
  const [headName, setHeadName] = useState(profile.headName);
  const [occupancyStatus, setOccupancyStatus] = useState<HouseOccupancyStatus>(
    profile.occupancyStatus,
  );
  const [ownerPhone, setOwnerPhone] = useState(profile.ownerPhone ?? "");
  const [phone, setPhone] = useState(profile.phone ?? "");
  const [savingProfile, setSavingProfile] = useState(false);
  const [profileError, setProfileError] = useState<string | null>(null);
  const [profileSuccess, setProfileSuccess] = useState<string | null>(null);

  function openEditProfileModal() {
    setFullName(profile.fullName);
    setHeadName(profile.headName);
    setOccupancyStatus(profile.occupancyStatus);
    setOwnerPhone(profile.ownerPhone ?? "");
    setPhone(profile.phone ?? "");
    setProfileError(null);
    editProfileDialog.current?.showModal();
  }

  const [newPassword, setNewPassword] = useState("");
  const [confirmPassword, setConfirmPassword] = useState("");
  const [showNewPassword, setShowNewPassword] = useState(false);
  const [showConfirmPassword, setShowConfirmPassword] = useState(false);
  const [savingPassword, setSavingPassword] = useState(false);
  const [passwordError, setPasswordError] = useState<string | null>(null);
  const [passwordSuccess, setPasswordSuccess] = useState<string | null>(null);

  async function submitProfile(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setSavingProfile(true);
    setProfileError(null);
    setProfileSuccess(null);
    try {
      await api("/api/warga/profile", {
        method: "PUT",
        body: jsonBody({
          fullName: fullName.trim(),
          headName: headName.trim(),
          occupancyStatus,
          ownerPhone:
            occupancyStatus === "RENTED" ? ownerPhone.trim() || null : null,
          phone: phone.trim() || null,
        }),
      });
      await onProfileSaved();
      editProfileDialog.current?.close();
      setProfileSuccess(
        profile.residentType === "TENANT"
          ? "Nama akun penyewa berhasil diperbarui."
          : "Profil dan data hunian berhasil diperbarui.",
      );
    } catch (reason) {
      setProfileError(
        reason instanceof Error ? reason.message : "Profil gagal diperbarui.",
      );
    } finally {
      setSavingProfile(false);
    }
  }

  async function submitPassword(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setPasswordError(null);
    setPasswordSuccess(null);
    if (newPassword !== confirmPassword) {
      setPasswordError("Konfirmasi password baru belum sama.");
      return;
    }
    if (newPassword.length < 6) {
      setPasswordError("Password baru minimal 6 karakter.");
      return;
    }
    setSavingPassword(true);
    try {
      await onChangePassword(newPassword);
      setNewPassword("");
      setConfirmPassword("");
      setPasswordSuccess("Password akun berhasil diperbarui.");
    } catch (reason) {
      setPasswordError(
        reason instanceof Error ? reason.message : "Password gagal diperbarui.",
      );
    } finally {
      setSavingPassword(false);
    }
  }

  return (
    <div className="workspace-stack">
      <Card>
        <SectionTitle
          title="Informasi rumah & akun"
          description={
            profile.residentType === "TENANT"
              ? "Informasi rumah kontrakan yang terhubung dengan akun penyewa Anda."
              : "Identitas unit rumah yang terhubung dengan akun Anda."
          }
          action={
            <div className="arrears-heading-actions">
              <span className="tiny-count">Rumah {profile.houseCode}</span>
              {canUpdate && (
                <Button
                  className="button-small"
                  type="button"
                  variant="secondary"
                  onClick={openEditProfileModal}
                >
                  <Pencil size={14} /> Perbarui data profil
                </Button>
              )}
            </div>
          }
        />
        {profileSuccess && <Notice variant="success">{profileSuccess}</Notice>}
        <div className="arrears-row">
          <span className="house-avatar">{profile.houseCode.slice(0, 1)}</span>
          <div className="arrears-house">
            <strong>
              {profile.houseCode} · {profile.headName}
            </strong>
            <span>
              {profile.residentType === "TENANT"
                ? "Akun penyewa"
                : "Akun pemilik"}
              : {profile.fullName}
              {" · "}Blok {profile.blockCode} No. {profile.houseNumber} ·
              Username: {profile.username}
            </span>
            <span className="house-occupancy-label">
              {profile.residentType === "TENANT"
                ? "Penghuni penyewa"
                : profile.occupancyStatus === "RENTED"
                  ? `Dikontrakan${profile.ownerPhone ? ` · Pemilik: ${profile.ownerPhone}` : ""}`
                  : profile.occupancyStatus === "VACANT"
                    ? "Belum dihuni"
                    : "Dihuni pemilik"}
              {profile.residentType === "OWNER" &&
              (profile.phone || profile.phoneMasked)
                ? ` · Telp/WA: ${profile.phone ?? profile.phoneMasked}`
                : ""}
            </span>
          </div>
          <div className="arrears-count">
            <small>Terdaftar {formatDate(profile.createdAt)}</small>
          </div>
        </div>
      </Card>

      <ResidentDocumentsPanel profile={profile} />

      <dialog
        className="rbac-modal"
        ref={editProfileDialog}
        aria-labelledby="warga-profile-modal-title"
      >
        <div className="rbac-modal-head">
          <div>
            <h2 id="warga-profile-modal-title">Perbarui data profil</h2>
            <p>
              {profile.residentType === "TENANT"
                ? "Perbarui nama yang digunakan untuk akun penyewa."
                : "Sesuaikan nama akun, kepala warga, status hunian, atau nomor kontak."}
            </p>
          </div>
          <button
            className="rbac-modal-close"
            type="button"
            aria-label="Tutup form perbarui profil"
            onClick={() => editProfileDialog.current?.close()}
            disabled={savingProfile}
          >
            <X size={18} />
          </button>
        </div>

        <form
          className="rbac-create-form"
          onSubmit={(event) => void submitProfile(event)}
        >
          {profileError && <Notice>{profileError}</Notice>}
          <div className="rbac-create-grid">
            <label className="field">
              <span>Username login</span>
              <input value={profile.username} readOnly />
            </label>
            <label className="field">
              <span>Kode rumah</span>
              <input value={profile.houseCode} readOnly />
            </label>
            <label className="field field-wide">
              <span>Nama lengkap akun</span>
              <input
                maxLength={120}
                value={fullName}
                onChange={(event) => setFullName(event.target.value)}
                disabled={!canUpdate || savingProfile}
                required
              />
            </label>
            {profile.residentType === "OWNER" && (
              <label className="field field-wide">
                <span>Nama kepala warga</span>
                <input
                  maxLength={120}
                  value={headName}
                  onChange={(event) => setHeadName(event.target.value)}
                  disabled={!canUpdate || savingProfile}
                  required
                />
              </label>
            )}
            {profile.residentType === "OWNER" && (
              <label className="field">
                <span>Status hunian</span>
                <select
                  value={occupancyStatus}
                  onChange={(event) =>
                    setOccupancyStatus(
                      event.target.value as HouseOccupancyStatus,
                    )
                  }
                  disabled={!canUpdate || savingProfile}
                >
                  <option value="OWNER_OCCUPIED">Dihuni pemilik</option>
                  <option value="RENTED">Dikontrakan</option>
                  <option value="VACANT">Belum dihuni</option>
                </select>
              </label>
            )}
            {profile.residentType === "OWNER" && (
              <label className="field">
                <span>
                  No. WhatsApp / Telepon <small>(opsional)</small>
                </span>
                <input
                  type="tel"
                  maxLength={30}
                  placeholder="Isi hanya jika ingin mengganti nomor"
                  value={phone}
                  onChange={(event) => setPhone(event.target.value)}
                  disabled={!canUpdate || savingProfile}
                />
                {profile.phone == null && profile.phoneMasked && (
                  <small>
                    Nomor tersimpan disamarkan. Kosongkan jika tidak ingin
                    menggantinya.
                  </small>
                )}
              </label>
            )}
            {profile.residentType === "OWNER" &&
              occupancyStatus === "RENTED" && (
                <label className="field field-wide">
                  <span>
                    Nomor HP / WhatsApp Pemilik Rumah{" "}
                    <small>(Yang Mengontrakkan)</small>{" "}
                    <span style={{ color: "#dc2626" }}>*</span>
                  </span>
                  <input
                    type="tel"
                    maxLength={30}
                    placeholder="Contoh: 0812-3456-7890"
                    value={ownerPhone}
                    onChange={(event) => setOwnerPhone(event.target.value)}
                    disabled={!canUpdate || savingProfile}
                    required={occupancyStatus === "RENTED"}
                  />
                  <small>
                    Diisi oleh penghuni / yang punya rumah agar pengurus
                    lingkungan dapat menghubungi pemilik unit.
                  </small>
                </label>
              )}
          </div>
          <div className="form-actions">
            <Button
              className="button-small"
              type="submit"
              disabled={!canUpdate || savingProfile}
            >
              {savingProfile ? "Menyimpan..." : "Simpan profil"}
            </Button>
            <Button
              className="button-small"
              type="button"
              variant="secondary"
              onClick={() => editProfileDialog.current?.close()}
              disabled={savingProfile}
            >
              Batal
            </Button>
          </div>
        </form>
      </dialog>

      <Card>
        <SectionTitle
          title="Keamanan akun"
          description="Ganti password atau PIN login Anda secara berkala."
        />
        {passwordError && <Notice>{passwordError}</Notice>}
        {passwordSuccess && (
          <Notice variant="success">{passwordSuccess}</Notice>
        )}
        <form className="form-grid" onSubmit={submitPassword}>
          <label className="field">
            <span>Password baru (min. 6 karakter)</span>
            <span className="password-input">
              <input
                type={showNewPassword ? "text" : "password"}
                autoComplete="new-password"
                minLength={6}
                maxLength={72}
                value={newPassword}
                onChange={(event) => setNewPassword(event.target.value)}
                required
              />
              <button
                className="password-toggle"
                type="button"
                onClick={() => setShowNewPassword((shown) => !shown)}
                aria-label={
                  showNewPassword
                    ? "Sembunyikan password baru"
                    : "Tampilkan password baru"
                }
              >
                {showNewPassword ? <Eye size={18} /> : <EyeOff size={18} />}
              </button>
            </span>
          </label>
          <label className="field">
            <span>Ulangi password baru</span>
            <span className="password-input">
              <input
                type={showConfirmPassword ? "text" : "password"}
                autoComplete="new-password"
                minLength={6}
                maxLength={72}
                value={confirmPassword}
                onChange={(event) => setConfirmPassword(event.target.value)}
                required
              />
              <button
                className="password-toggle"
                type="button"
                onClick={() => setShowConfirmPassword((shown) => !shown)}
                aria-label={
                  showConfirmPassword
                    ? "Sembunyikan konfirmasi password baru"
                    : "Tampilkan konfirmasi password baru"
                }
              >
                {showConfirmPassword ? <Eye size={18} /> : <EyeOff size={18} />}
              </button>
            </span>
          </label>
          <div className="field-wide form-actions">
            <Button type="submit" variant="secondary" disabled={savingPassword}>
              {savingPassword ? "Memperbarui..." : "Ubah password"}
            </Button>
          </div>
        </form>
      </Card>
    </div>
  );
}

function PaymentReviewPanel({
  onFinanceChange,
}: {
  onFinanceChange: () => Promise<void>;
}) {
  const resource = useResource<Payment[]>("/api/bendahara/payments/pending");
  const payments = resource.data ?? [];

  async function updateList() {
    await Promise.all([resource.reload(), onFinanceChange()]);
  }

  return (
    <Card>
      <SectionTitle
        title="Menunggu verifikasi"
        description="Periksa bukti transfer sebelum menyetujui pembayaran."
        action={<span className="tiny-count">{payments.length} pengajuan</span>}
      />
      {resource.error && <Notice>{resource.error}</Notice>}
      {resource.loading && !resource.data ? (
        <LoadingState />
      ) : payments.length === 0 ? (
        <EmptyState
          title="Semua sudah diperiksa"
          description="Pengajuan baru akan muncul di daftar ini."
        />
      ) : (
        <div className="review-list">
          {payments.map((payment) => (
            <PaymentReviewCard
              key={payment.id}
              payment={payment}
              onUpdated={updateList}
            />
          ))}
        </div>
      )}
    </Card>
  );
}

function PaymentReviewCard({
  payment,
  onUpdated,
}: {
  payment: Payment;
  onUpdated: () => Promise<void>;
}) {
  const [reason, setReason] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [proofResult, setProofResult] = useState<{
    sourceUrl: string;
    signedUrl: string | null;
    error: string | null;
  } | null>(null);
  const [showPreviewModal, setShowPreviewModal] = useState(false);
  const signedProofUrl =
    proofResult && proofResult.sourceUrl === payment.proofUrl
      ? proofResult.signedUrl
      : null;
  const proofError =
    proofResult && proofResult.sourceUrl === payment.proofUrl
      ? proofResult.error
      : null;
  const loadingProof = Boolean(
    payment.proofUrl && proofResult?.sourceUrl !== payment.proofUrl,
  );

  useEffect(() => {
    let active = true;
    const proofUrl = payment.proofUrl;
    if (proofUrl) {
      getProofSignedUrl(proofUrl)
        .then((url) => {
          if (active)
            setProofResult({
              sourceUrl: proofUrl,
              signedUrl: url,
              error: null,
            });
        })
        .catch((reason: unknown) => {
          if (!active) return;
          const message =
            reason instanceof Error
              ? reason.message
              : "Tautan bukti tidak dapat dibuat.";
          setProofResult({
            sourceUrl: proofUrl,
            signedUrl: null,
            error: message,
          });
        });
    }

    return () => {
      active = false;
    };
  }, [payment.proofUrl]);

  async function decide(action: "approve" | "reject") {
    if (action === "reject" && !reason.trim()) {
      setError("Tuliskan alasan penolakan terlebih dahulu.");
      return;
    }
    setBusy(true);
    setError(null);
    try {
      await api(`/api/bendahara/payments/${payment.id}/${action}`, {
        method: "POST",
        ...(action === "reject"
          ? { body: jsonBody({ reason: reason.trim() }) }
          : {}),
      });
      await onUpdated();
    } catch (reasonError) {
      setError(
        reasonError instanceof Error
          ? reasonError.message
          : "Status pembayaran gagal diperbarui.",
      );
    } finally {
      setBusy(false);
    }
  }

  return (
    <article className="review-card">
      <div className="review-card-top">
        <span className="review-avatar">
          {payment.houseCode?.slice(0, 1) ?? "K"}
        </span>
        <div className="review-person">
          <strong>{payment.houseCode ?? "Kas umum"}</strong>
          <span>
            {payment.submittedBy ?? payment.incomeSource ?? "Pengajuan warga"}
          </span>
        </div>
        <div className="review-value">
          <strong>{formatCurrency(payment.amountPaid)}</strong>
          <span>{payment.fundName}</span>
        </div>
      </div>
      {payment.notes && <p className="review-notes">“{payment.notes}”</p>}
      {loadingProof ? (
        <p style={{ margin: "12px 0 0", fontSize: "11px", color: "#6d7d74" }}>
          Memuat tautan bukti aman...
        </p>
      ) : signedProofUrl ? (
        <>
          <button
            type="button"
            className="proof-link"
            style={{
              background: "none",
              border: "none",
              padding: 0,
              cursor: "pointer",
              fontFamily: "inherit",
            }}
            onClick={() => setShowPreviewModal(true)}
          >
            <FileImage size={16} /> Lihat foto bukti pembayaran
          </button>
          {showPreviewModal && (
            <dialog className="rbac-modal" open style={{ zIndex: 120 }}>
              <div
                className="rbac-modal-backdrop"
                onClick={() => setShowPreviewModal(false)}
              />
              <div
                className="rbac-modal-dialog"
                style={{ maxWidth: "480px", width: "90%" }}
              >
                <div
                  className="rbac-modal-header"
                  style={{
                    display: "flex",
                    justifyContent: "space-between",
                    alignItems: "center",
                  }}
                >
                  <h3 style={{ margin: 0, fontSize: "15px" }}>
                    Bukti Pembayaran · {payment.houseCode ?? "Kas umum"}
                  </h3>
                  <button
                    type="button"
                    onClick={() => setShowPreviewModal(false)}
                    style={{
                      background: "none",
                      border: "none",
                      cursor: "pointer",
                      color: "#666",
                      padding: "4px",
                    }}
                  >
                    <X size={18} />
                  </button>
                </div>
                <div
                  style={{
                    marginTop: "14px",
                    textAlign: "center",
                    background: "#0b1612",
                    borderRadius: "10px",
                    padding: "10px",
                  }}
                >
                  <img
                    src={signedProofUrl}
                    alt="Bukti pembayaran"
                    style={{
                      maxWidth: "100%",
                      maxHeight: "70vh",
                      objectFit: "contain",
                      borderRadius: "6px",
                    }}
                  />
                </div>
                <div
                  style={{
                    marginTop: "12px",
                    display: "flex",
                    justifyContent: "flex-end",
                  }}
                >
                  <Button
                    type="button"
                    variant="ghost"
                    onClick={() => setShowPreviewModal(false)}
                  >
                    Tutup
                  </Button>
                </div>
              </div>
            </dialog>
          )}
        </>
      ) : proofError ? (
        <Notice>{`Gagal memuat bukti pembayaran: ${proofError}`}</Notice>
      ) : (
        <p className="missing-proof">
          Bukti pembayaran tidak dilampirkan atau tidak ditemukan.
        </p>
      )}
      {error && <Notice>{error}</Notice>}
      <div className="review-actions">
        <label className="field">
          <span>Alasan penolakan</span>
          <input
            maxLength={255}
            placeholder="Wajib diisi jika menolak"
            value={reason}
            onChange={(event) => setReason(event.target.value)}
          />
        </label>
        <div className="review-buttons">
          <Button
            type="button"
            variant="danger"
            disabled={busy}
            onClick={() => void decide("reject")}
          >
            <X size={16} /> Tolak
          </Button>
          <Button
            type="button"
            disabled={busy}
            onClick={() => void decide("approve")}
          >
            <Check size={16} /> Setujui
          </Button>
        </div>
      </div>
    </article>
  );
}

const PREPAYMENT_MONTH_OPTIONS = [0, 1, 2, 3, 4, 5, 6, 9, 12, 18, 24] as const;

function PrepaymentSettingsCard() {
  const settingsResource = useResource<PaymentSettings>("/api/payment-settings");
  const savedMonths = settingsResource.data?.maxPrepaymentMonths ?? 12;
  const [draftMonths, setDraftMonths] = useState<number | null>(null);
  const [saving, setSaving] = useState(false);
  const [saveError, setSaveError] = useState<string | null>(null);
  const [saveSuccess, setSaveSuccess] = useState<string | null>(null);

  const selectedMonths = draftMonths ?? savedMonths;
  const hasChanges = selectedMonths !== savedMonths;

  async function handleSave(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setSaving(true);
    setSaveError(null);
    setSaveSuccess(null);
    try {
      await api("/api/bendahara/payment-settings", {
        method: "PUT",
        body: jsonBody({ maxPrepaymentMonths: selectedMonths }),
      });
      setDraftMonths(null);
      await settingsResource.reload();
      setSaveSuccess(
        selectedMonths === 0
          ? "Pembayaran di muka (prabayar) warga berhasil dinonaktifkan."
          : `Batas pembayaran di muka warga berhasil diubah menjadi ${selectedMonths} bulan ke depan.`,
      );
    } catch (reason) {
      setSaveError(
        reason instanceof Error
          ? reason.message
          : "Pengaturan prabayar gagal disimpan.",
      );
    } finally {
      setSaving(false);
    }
  }

  return (
    <Card>
      <SectionTitle
        title="Batas prabayar warga"
        description="Atur berapa bulan ke depan warga dapat membayar iuran rutin sekaligus dari menu Tagihan saya."
      />
      {saveSuccess && <Notice variant="success">{saveSuccess}</Notice>}
      {saveError && <Notice>{saveError}</Notice>}
      <form
        onSubmit={(event) => void handleSave(event)}
        style={{
          display: "flex",
          flexWrap: "wrap",
          alignItems: "flex-end",
          gap: "12px",
        }}
      >
        <label className="field" style={{ minWidth: "240px", flex: "1 1 240px" }}>
          <span>Maksimal bulan prabayar</span>
          <select
            value={String(selectedMonths)}
            onChange={(event) => {
              setDraftMonths(Number(event.target.value));
              setSaveSuccess(null);
              setSaveError(null);
            }}
            disabled={saving || settingsResource.loading}
          >
            {PREPAYMENT_MONTH_OPTIONS.map((months) => (
              <option key={months} value={String(months)}>
                {months === 0
                  ? "Nonaktif (hanya tagihan aktif)"
                  : months === 12
                    ? "12 bulan (1 tahun)"
                    : `${months} bulan ke depan`}
              </option>
            ))}
          </select>
        </label>
        <Button
          type="submit"
          className="button-small"
          disabled={saving || settingsResource.loading || !hasChanges}
        >
          {saving ? "Menyimpan..." : "Simpan batas"}
        </Button>
      </form>
    </Card>
  );
}

function FundsPanel({
  onFinanceChange,
}: {
  onFinanceChange: () => Promise<void>;
}) {
  const resource = useResource<FinanceFund[]>("/api/bendahara/funds");
  const fundDialog = useRef<HTMLDialogElement>(null);
  const [editingFund, setEditingFund] = useState<FinanceFund | null>(null);
  const [modalOpen, setModalOpen] = useState(false);
  const [name, setName] = useState("");
  const [type, setType] = useState<"RECURRING" | "EVENT">("RECURRING");
  const [amount, setAmount] = useState("10.000");
  const [description, setDescription] = useState("");
  const [startDate, setStartDate] = useState("");
  const [endDate, setEndDate] = useState("");
  const [dueDay, setDueDay] = useState("10");
  const [status, setStatus] = useState<"ACTIVE" | "CLOSED">("ACTIVE");
  const [error, setError] = useState<string | null>(null);
  const [success, setSuccess] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [deletingId, setDeletingId] = useState<number | null>(null);
  const funds = resource.data ?? [];

  function openCreateModal() {
    setEditingFund(null);
    setName("");
    setType("RECURRING");
    setAmount("10.000");
    setDescription("");
    setStartDate("");
    setEndDate("");
    setDueDay("10");
    setStatus("ACTIVE");
    setError(null);
    setModalOpen(true);
    fundDialog.current?.showModal();
  }

  function openEditModal(fund: FinanceFund) {
    setEditingFund(fund);
    setName(fund.name);
    setType(fund.type);
    setAmount(formatNominalInput(fund.amountPerHouse));
    setDescription(fund.description ?? "");
    setStartDate(fund.startDate ?? "");
    setEndDate(fund.endDate ?? "");
    setDueDay(
      fund.dueDay !== null && fund.dueDay !== undefined
        ? String(fund.dueDay)
        : "10",
    );
    setStatus(fund.status);
    setError(null);
    setModalOpen(true);
    fundDialog.current?.showModal();
  }

  function closeModal() {
    setModalOpen(false);
    fundDialog.current?.close();
  }

  async function handleSaveFund(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const amountPerHouse = parseNominalInput(amount);
    if (!Number.isSafeInteger(amountPerHouse) || amountPerHouse < 0) {
      setError("Nominal harus berupa bilangan bulat rupiah yang valid.");
      return;
    }
    const numericDueDay = Number(dueDay);
    if (
      type === "RECURRING" &&
      (!Number.isInteger(numericDueDay) ||
        numericDueDay < 1 ||
        numericDueDay > 28)
    ) {
      setError("Tanggal jatuh tempo harus di antara tanggal 1 sampai 28.");
      return;
    }
    if (startDate && endDate && endDate < startDate) {
      setError("Bulan selesai tidak boleh lebih awal dari bulan mulai.");
      return;
    }
    setBusy(true);
    setError(null);
    setSuccess(null);
    try {
      if (editingFund) {
        await api(`/api/bendahara/funds/${editingFund.id}`, {
          method: "PUT",
          body: jsonBody({
            name: name.trim(),
            type,
            amountPerHouse,
            ...(description.trim() ? { description: description.trim() } : {}),
            ...(startDate ? { startDate } : {}),
            ...(endDate ? { endDate } : {}),
            dueDay: type === "RECURRING" ? numericDueDay : null,
            status,
          }),
        });
        setSuccess(`Pos keuangan "${name}" berhasil diperbarui.`);
      } else {
        await api("/api/bendahara/funds", {
          method: "POST",
          body: jsonBody({
            name: name.trim(),
            type,
            amountPerHouse,
            ...(description.trim() ? { description: description.trim() } : {}),
            ...(startDate ? { startDate } : {}),
            ...(endDate ? { endDate } : {}),
            dueDay: type === "RECURRING" ? numericDueDay : null,
            status,
          }),
        });
        setSuccess("Pos keuangan berhasil dibuat.");
      }
      closeModal();
      await Promise.all([resource.reload(), onFinanceChange()]);
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Gagal menyimpan pos keuangan.",
      );
    } finally {
      setBusy(false);
    }
  }

  async function handleDeleteFund(fund: FinanceFund) {
    if (
      !window.confirm(
        `Hapus pos keuangan "${fund.name}"? Jika sudah ada riwayat transaksi, pos tidak dapat dihapus.`,
      )
    ) {
      return;
    }
    setDeletingId(fund.id);
    setError(null);
    setSuccess(null);
    try {
      await api(`/api/bendahara/funds/${fund.id}`, {
        method: "DELETE",
      });
      setSuccess(`Pos keuangan "${fund.name}" berhasil dihapus.`);
      await Promise.all([resource.reload(), onFinanceChange()]);
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Gagal menghapus pos keuangan.",
      );
    } finally {
      setDeletingId(null);
    }
  }

  return (
    <div className="workspace-stack">
      {success && <Notice variant="success">{success}</Notice>}
      {error && !modalOpen && <Notice>{error}</Notice>}

      <PrepaymentSettingsCard />

      <Card>
        <SectionTitle
          title="Semua pos"
          description="Daftar pos yang digunakan untuk pencatatan kas."
          action={
            <div className="arrears-heading-actions">
              <span className="tiny-count">{funds.length} pos</span>
              <Button
                className="button-small"
                type="button"
                onClick={openCreateModal}
              >
                <Plus size={15} /> Buat pos
              </Button>
            </div>
          }
        />
        {resource.error && <Notice>{resource.error}</Notice>}
        {resource.loading && !resource.data ? (
          <LoadingState />
        ) : funds.length === 0 ? (
          <EmptyState
            title="Belum ada pos kas"
            description="Buat pos pertama untuk memulai pencatatan."
          />
        ) : (
          <div className="fund-table">
            {funds.map((fund) => (
              <div className="fund-table-row" key={fund.id}>
                <div>
                  <strong>{fund.name}</strong>
                  <span>
                    {fund.type === "EVENT" ? "Kegiatan" : "Rutin"} ·{" "}
                    {fund.status === "ACTIVE" ? "Aktif" : "Nonaktif"}
                  </span>
                </div>
                <b>
                  {formatCurrency(fund.amountPerHouse)}
                  <small> / rumah</small>
                </b>
                <div className="arrears-actions">
                  <Button
                    type="button"
                    variant="secondary"
                    className="button-small"
                    onClick={() => openEditModal(fund)}
                    aria-label={`Ubah pos ${fund.name}`}
                  >
                    <Pencil size={14} /> Ubah
                  </Button>
                  <Button
                    type="button"
                    variant="ghost"
                    className="button-small"
                    onClick={() => void handleDeleteFund(fund)}
                    disabled={deletingId === fund.id}
                    aria-label={`Hapus pos ${fund.name}`}
                  >
                    <Trash2 size={14} /> Hapus
                  </Button>
                </div>
              </div>
            ))}
          </div>
        )}
      </Card>

      <dialog
        className="rbac-modal rbac-modal-small"
        ref={fundDialog}
        aria-labelledby="fund-dialog-title"
      >
        <div className="rbac-modal-head">
          <div>
            <h2 id="fund-dialog-title">
              {editingFund ? "Ubah pos keuangan" : "Buat pos keuangan"}
            </h2>
            <p>Atur iuran rutin atau dana kegiatan.</p>
          </div>
          <button
            className="rbac-modal-close"
            type="button"
            aria-label="Tutup modal"
            onClick={closeModal}
          >
            <X size={18} />
          </button>
        </div>
        <form className="rbac-create-form" onSubmit={handleSaveFund}>
          {error && <Notice>{error}</Notice>}
          <div className="rbac-create-grid">
            <label className="field field-wide">
              <span>Nama pos</span>
              <input
                maxLength={120}
                value={name}
                onChange={(event) => setName(event.target.value)}
                required
                placeholder="Contoh: Kas rutin blok"
              />
            </label>
            <label className="field">
              <span>Jenis</span>
              <select
                value={type}
                onChange={(event) =>
                  setType(event.target.value as "RECURRING" | "EVENT")
                }
              >
                <option value="RECURRING">Iuran rutin</option>
                <option value="EVENT">Kas kegiatan</option>
              </select>
            </label>
            <label className="field">
              <span>Nominal per rumah (Rp)</span>
              <MoneyInput
                value={amount}
                onValueChange={setAmount}
                placeholder="Contoh: 10.000"
                required
              />
            </label>
            <label className="field">
              <span>
                Bulan mulai <small>(opsional)</small>
              </span>
              <input
                type="date"
                value={startDate}
                onChange={(event) => setStartDate(event.target.value)}
              />
            </label>
            <label className="field">
              <span>
                Bulan selesai <small>(opsional)</small>
              </span>
              <input
                type="date"
                value={endDate}
                onChange={(event) => setEndDate(event.target.value)}
              />
            </label>
            {type === "RECURRING" && (
              <label className="field">
                <span>Tanggal jatuh tempo bulanan (1–28)</span>
                <input
                  type="number"
                  min="1"
                  max="28"
                  value={dueDay}
                  onChange={(event) => setDueDay(event.target.value)}
                  placeholder="Contoh: 10"
                  required
                />
              </label>
            )}
            <label className="field">
              <span>Status pos</span>
              <select
                value={status}
                onChange={(event) =>
                  setStatus(event.target.value as "ACTIVE" | "CLOSED")
                }
              >
                <option value="ACTIVE">Aktif</option>
                <option value="CLOSED">Nonaktif</option>
              </select>
            </label>
            <label className="field field-wide">
              <span>
                Keterangan <small>(opsional)</small>
              </span>
              <input
                maxLength={1000}
                value={description}
                onChange={(event) => setDescription(event.target.value)}
                placeholder="Informasi singkat untuk warga"
              />
            </label>
          </div>
          <div className="form-actions">
            <Button className="button-small" type="submit" disabled={busy}>
              {busy
                ? "Menyimpan..."
                : editingFund
                  ? "Simpan perubahan"
                  : "Buat pos"}
            </Button>
            <Button
              className="button-small"
              type="button"
              variant="secondary"
              onClick={closeModal}
              disabled={busy}
            >
              Batal
            </Button>
          </div>
        </form>
      </dialog>
    </div>
  );
}

function BendaharaExpensePanel({
  onFinanceChange,
}: {
  onFinanceChange: () => Promise<void>;
}) {
  const expensesResource = useResource<Expense[]>("/api/bendahara/expenses");
  const fundsResource = useResource<FinanceFund[]>("/api/bendahara/funds");
  const fileInputRef = useRef<HTMLInputElement>(null);
  const [fundId, setFundId] = useState("");
  const [title, setTitle] = useState("");
  const [description, setDescription] = useState("");
  const [amount, setAmount] = useState("");
  const [expenseDate, setExpenseDate] = useState(() =>
    new Date().toISOString().slice(0, 10),
  );
  const [selectedFile, setSelectedFile] = useState<File | null>(null);
  const [previewUrl, setPreviewUrl] = useState<string | null>(null);
  const [uploadProgress, setUploadProgress] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [success, setSuccess] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  function handleFileChange(event: ChangeEvent<HTMLInputElement>) {
    const file = event.target.files?.[0];
    if (!file) {
      clearSelectedFile();
      return;
    }
    if (!file.type.startsWith("image/")) {
      setError("Hanya berkas gambar (JPG, PNG, WebP) yang diperbolehkan.");
      return;
    }
    if (previewUrl) URL.revokeObjectURL(previewUrl);
    setSelectedFile(file);
    setPreviewUrl(URL.createObjectURL(file));
    setError(null);
  }

  function clearSelectedFile() {
    setSelectedFile(null);
    if (previewUrl) URL.revokeObjectURL(previewUrl);
    setPreviewUrl(null);
    if (fileInputRef.current) fileInputRef.current.value = "";
  }

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const numericAmount = parseNominalInput(amount);
    if (!Number.isSafeInteger(numericAmount) || numericAmount <= 0) {
      setError("Nominal harus berupa bilangan bulat rupiah positif.");
      return;
    }
    setBusy(true);
    setError(null);
    setSuccess(null);
    try {
      let uploadedProofUrl: string | undefined;
      if (selectedFile) {
        setUploadProgress("Mengompresi & mengunggah nota...");
        uploadedProofUrl = await uploadPaymentProof(selectedFile);
      }

      setUploadProgress("Menyimpan transaksi...");
      await api("/api/bendahara/expenses", {
        method: "POST",
        body: jsonBody({
          fundId: Number(fundId),
          title: title.trim(),
          amount: numericAmount,
          expenseDate,
          ...(description.trim() ? { description: description.trim() } : {}),
          ...(uploadedProofUrl ? { proofUrl: uploadedProofUrl } : {}),
        }),
      });
      setTitle("");
      setDescription("");
      setAmount("");
      clearSelectedFile();
      setSuccess(
        "Pengeluaran dan nota bukti berhasil disimpan ke saldo resmi.",
      );
      await Promise.all([expensesResource.reload(), onFinanceChange()]);
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Pengeluaran gagal disimpan.",
      );
    } finally {
      setBusy(false);
      setUploadProgress(null);
    }
  }

  return (
    <div className="workspace-stack">
      <Card>
        <SectionTitle
          title="Catat pengeluaran"
          description="Transaksi baru langsung tercatat sebagai disetujui."
        />
        {error && <Notice>{error}</Notice>}
        {success && <Notice variant="success">{success}</Notice>}
        {fundsResource.error && <Notice>{fundsResource.error}</Notice>}
        <form className="form-grid" onSubmit={submit}>
          <label className="field">
            <span>Pos keuangan</span>
            <select
              value={fundId}
              onChange={(event) => setFundId(event.target.value)}
              required
            >
              <option value="">Pilih pos</option>
              {(fundsResource.data ?? [])
                .filter((fund) => fund.status === "ACTIVE")
                .map((fund) => (
                  <option key={fund.id} value={fund.id}>
                    {fund.name}
                  </option>
                ))}
            </select>
          </label>
          <label className="field">
            <span>Tanggal</span>
            <input
              type="date"
              value={expenseDate}
              onChange={(event) => setExpenseDate(event.target.value)}
              required
            />
          </label>
          <label className="field field-wide">
            <span>Nama pengeluaran</span>
            <input
              maxLength={150}
              value={title}
              onChange={(event) => setTitle(event.target.value)}
              required
              placeholder="Contoh: Perbaikan lampu jalan"
            />
          </label>
          <label className="field">
            <span>Nominal (Rp)</span>
            <MoneyInput value={amount} onValueChange={setAmount} required />
          </label>
          <div className="field">
            <span>
              Foto bukti nota <small>(opsional)</small>
            </span>
            <div className="proof-upload-zone" style={{ marginTop: "4px" }}>
              {!selectedFile ? (
                <div>
                  <label
                    className="button button-secondary"
                    style={{
                      display: "inline-flex",
                      alignItems: "center",
                      gap: "6px",
                      cursor: "pointer",
                      fontSize: "11px",
                      padding: "6px 10px",
                    }}
                  >
                    <Upload size={14} /> Pilih foto nota / kuitansi
                    <input
                      ref={fileInputRef}
                      type="file"
                      accept="image/png,image/jpeg,image/webp"
                      style={{ display: "none" }}
                      onChange={handleFileChange}
                      disabled={busy}
                    />
                  </label>
                  <p
                    style={{
                      margin: "4px 0 0",
                      fontSize: "10px",
                      color: "#6d7d74",
                    }}
                  >
                    JPG, PNG, atau WebP (otomatis dikompresi).
                  </p>
                </div>
              ) : (
                <div
                  className="proof-preview-wrapper"
                  style={{ display: "flex", alignItems: "center", gap: "8px" }}
                >
                  {previewUrl && (
                    <img
                      src={previewUrl}
                      alt="Pratinjau nota"
                      style={{
                        width: "40px",
                        height: "40px",
                        objectFit: "cover",
                        borderRadius: "6px",
                      }}
                    />
                  )}
                  <div style={{ flex: 1, minWidth: 0 }}>
                    <strong
                      style={{
                        fontSize: "11px",
                        display: "block",
                        overflow: "hidden",
                        textOverflow: "ellipsis",
                        whiteSpace: "nowrap",
                      }}
                    >
                      {selectedFile.name}
                    </strong>
                    <Button
                      type="button"
                      variant="ghost"
                      onClick={clearSelectedFile}
                      disabled={busy}
                      style={{
                        padding: 0,
                        height: "auto",
                        fontSize: "10px",
                        color: "#a2483e",
                      }}
                    >
                      <X size={12} /> Hapus foto
                    </Button>
                  </div>
                </div>
              )}
            </div>
          </div>
          <label className="field field-wide">
            <span>
              Keterangan <small>(opsional)</small>
            </span>
            <textarea
              rows={3}
              value={description}
              onChange={(event) => setDescription(event.target.value)}
            />
          </label>
          <div className="field-wide form-actions">
            <Button
              type="submit"
              disabled={busy || !fundsResource.data?.length}
            >
              {busy ? (uploadProgress ?? "Menyimpan...") : "Simpan pengeluaran"}
              <ArrowDownLeft size={17} />
            </Button>
          </div>
        </form>
      </Card>
      <ExpenseList
        resource={expensesResource}
        funds={fundsResource.data ?? []}
        canManage
        onChanged={async () => {
          await Promise.all([expensesResource.reload(), onFinanceChange()]);
        }}
      />
    </div>
  );
}

function ReadonlyExpensePanel({ endpoint }: { endpoint: string }) {
  const resource = useResource<Expense[]>(endpoint);
  return <ExpenseList resource={resource} />;
}

function ExpenseItemRow({
  expense,
  canManage = false,
  onEdit,
  onVoid,
}: {
  expense: Expense;
  canManage?: boolean;
  onEdit?: (expense: Expense) => void;
  onVoid?: (expense: Expense) => void;
}) {
  const [signedUrl, setSignedUrl] = useState<string | null>(null);
  const [showModal, setShowModal] = useState(false);

  useEffect(() => {
    let active = true;
    if (expense.proofUrl) {
      getProofSignedUrl(expense.proofUrl).then((url) => {
        if (active) setSignedUrl(url);
      });
    }

    return () => {
      active = false;
    };
  }, [expense.proofUrl]);

  const isVoid = expense.status === "VOID";

  return (
    <article
      className={`expense-row${isVoid ? " expense-row-void" : ""}`}
      key={expense.id}
    >
      <span className="expense-symbol">
        <ArrowDownLeft size={18} />
      </span>
      <div className="expense-main">
        <strong>{expense.title}</strong>
        <span>
          {expense.fundName} · {formatDate(expense.expenseDate)}
        </span>
        {expense.description && <small>{expense.description}</small>}
        {isVoid && expense.voidReason && (
          <small className="reject-note">Alasan batal: {expense.voidReason}</small>
        )}
        {signedUrl && (
          <>
            <button
              type="button"
              className="inline-proof"
              style={{
                background: "none",
                border: "none",
                padding: 0,
                cursor: "pointer",
                fontFamily: "inherit",
                textAlign: "left",
              }}
              onClick={() => setShowModal(true)}
            >
              <FileImage size={14} /> Lihat bukti nota
            </button>
            {showModal && (
              <dialog className="rbac-modal" open style={{ zIndex: 120 }}>
                <div
                  className="rbac-modal-backdrop"
                  onClick={() => setShowModal(false)}
                />
                <div
                  className="rbac-modal-dialog"
                  style={{ maxWidth: "480px", width: "90%" }}
                >
                  <div
                    className="rbac-modal-header"
                    style={{
                      display: "flex",
                      justifyContent: "space-between",
                      alignItems: "center",
                    }}
                  >
                    <h3 style={{ margin: 0, fontSize: "15px" }}>
                      Bukti Nota · {expense.title}
                    </h3>
                    <button
                      type="button"
                      onClick={() => setShowModal(false)}
                      style={{
                        background: "none",
                        border: "none",
                        cursor: "pointer",
                        color: "#666",
                        padding: "4px",
                      }}
                    >
                      <X size={18} />
                    </button>
                  </div>
                  <div
                    style={{
                      marginTop: "14px",
                      textAlign: "center",
                      background: "#0b1612",
                      borderRadius: "10px",
                      padding: "10px",
                    }}
                  >
                    <img
                      src={signedUrl}
                      alt="Bukti nota pengeluaran"
                      style={{
                        maxWidth: "100%",
                        maxHeight: "70vh",
                        objectFit: "contain",
                        borderRadius: "6px",
                      }}
                    />
                  </div>
                  <div
                    style={{
                      marginTop: "12px",
                      display: "flex",
                      justifyContent: "flex-end",
                    }}
                  >
                    <Button
                      type="button"
                      variant="ghost"
                      onClick={() => setShowModal(false)}
                    >
                      Tutup
                    </Button>
                  </div>
                </div>
              </dialog>
            )}
          </>
        )}
      </div>
      <div className="expense-value">
        <strong className={isVoid ? "tx-amount-void" : undefined}>
          {formatCurrency(expense.amount)}
        </strong>
        <StatusBadge status={expense.status} />
        {canManage && !isVoid && (
          <div className="tx-row-actions">
            <button
              type="button"
              className="tx-action-btn"
              onClick={() => onEdit?.(expense)}
              title="Edit pengeluaran"
            >
              <Pencil size={12} /> Edit
            </button>
            <button
              type="button"
              className="tx-action-btn tx-action-btn-danger"
              onClick={() => onVoid?.(expense)}
              title="Batalkan pengeluaran"
            >
              <Ban size={12} /> Batal
            </button>
          </div>
        )}
      </div>
    </article>
  );
}

function ExpenseList({
  resource,
  funds = [],
  canManage = false,
  onChanged,
}: {
  resource: { data: Expense[] | null; loading: boolean; error: string | null };
  funds?: FinanceFund[];
  canManage?: boolean;
  onChanged?: () => Promise<void>;
}) {
  const { user } = useAuth();
  const canExport = canExportDocuments(user);
  const allExpenses = resource.data ?? [];

  const [periodMode, setPeriodMode] = useState<"ALL" | "YEAR" | "MONTH" | "RANGE">("ALL");
  const [selectedYear, setSelectedYear] = useState(() => getJakartaDateKey().slice(0, 4));
  const [selectedMonth, setSelectedMonth] = useState(() => getJakartaDateKey().slice(0, 7));
  const [rangeStart, setRangeStart] = useState("");
  const [rangeEnd, setRangeEnd] = useState("");
  const [showVoided, setShowVoided] = useState(true);
  const [actionError, setActionError] = useState<string | null>(null);
  const [actionSuccess, setActionSuccess] = useState<string | null>(null);

  const editDialogRef = useRef<HTMLDialogElement>(null);
  const voidDialogRef = useRef<HTMLDialogElement>(null);
  const [editingExpense, setEditingExpense] = useState<Expense | null>(null);
  const [voidingExpense, setVoidingExpense] = useState<Expense | null>(null);
  const [editFundId, setEditFundId] = useState("");
  const [editTitle, setEditTitle] = useState("");
  const [editAmount, setEditAmount] = useState("");
  const [editDate, setEditDate] = useState("");
  const [editDescription, setEditDescription] = useState("");
  const [editReason, setEditReason] = useState("");
  const [voidReason, setVoidReason] = useState("");
  const [saving, setSaving] = useState(false);

  const availableYears = Array.from(
    new Set(allExpenses.map((e) => e.expenseDate.slice(0, 4)).filter(Boolean)),
  ).sort((a, b) => b.localeCompare(a));

  const filteredExpenses = allExpenses.filter((exp) => {
    if (!showVoided && exp.status === "VOID") return false;
    if (periodMode === "YEAR") return exp.expenseDate.startsWith(`${selectedYear}-`);
    if (periodMode === "MONTH") return exp.expenseDate.startsWith(`${selectedMonth}-`);
    if (periodMode === "RANGE") {
      if (rangeStart && exp.expenseDate < rangeStart) return false;
      if (rangeEnd && exp.expenseDate > rangeEnd) return false;
    }
    return true;
  });

  const periodLabel =
    periodMode === "YEAR"
      ? `Tahun ${selectedYear}`
      : periodMode === "MONTH"
        ? `Bulan ${formatPeriodLabel(selectedMonth)}`
        : periodMode === "RANGE"
          ? `${rangeStart || "..."} s.d. ${rangeEnd || "..."}`
          : "Semua periode";

  const activeTotal = filteredExpenses
    .filter((exp) => exp.status === "APPROVED")
    .reduce((sum, exp) => sum + BigInt(exp.amount), 0n);

  function openEdit(expense: Expense) {
    setEditingExpense(expense);
    setEditFundId(String(expense.fundId));
    setEditTitle(expense.title);
    setEditAmount(formatNominalInput(expense.amount));
    setEditDate(expense.expenseDate);
    setEditDescription(expense.description ?? "");
    setEditReason("");
    setActionError(null);
    editDialogRef.current?.showModal();
  }

  function openVoid(expense: Expense) {
    setVoidingExpense(expense);
    setVoidReason("");
    setActionError(null);
    voidDialogRef.current?.showModal();
  }

  async function submitEdit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!editingExpense) return;
    const numericAmount = parseNominalInput(editAmount);
    if (!Number.isSafeInteger(numericAmount) || numericAmount <= 0) {
      setActionError("Nominal harus berupa bilangan bulat positif.");
      return;
    }
    if (!editReason.trim()) {
      setActionError("Alasan koreksi wajib diisi.");
      return;
    }
    setSaving(true);
    setActionError(null);
    setActionSuccess(null);
    try {
      await api(`/api/bendahara/expenses/${editingExpense.id}`, {
        method: "PUT",
        body: jsonBody({
          fundId: Number(editFundId),
          title: editTitle.trim(),
          amount: numericAmount,
          expenseDate: editDate,
          description: editDescription.trim() || null,
          reason: editReason.trim(),
        }),
      });
      editDialogRef.current?.close();
      setActionSuccess("Perubahan pengeluaran berhasil disimpan dan tercatat di audit log.");
      await onChanged?.();
    } catch (reason) {
      setActionError(
        reason instanceof Error ? reason.message : "Pengeluaran gagal diperbarui.",
      );
    } finally {
      setSaving(false);
    }
  }

  async function submitVoid(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!voidingExpense) return;
    if (!voidReason.trim()) {
      setActionError("Alasan pembatalan wajib diisi.");
      return;
    }
    setSaving(true);
    setActionError(null);
    setActionSuccess(null);
    try {
      await api(`/api/bendahara/expenses/${voidingExpense.id}/void`, {
        method: "POST",
        body: jsonBody({ reason: voidReason.trim() }),
      });
      voidDialogRef.current?.close();
      setActionSuccess("Pengeluaran dibatalkan dan tetap tersimpan sebagai jejak audit.");
      await onChanged?.();
    } catch (reason) {
      setActionError(
        reason instanceof Error ? reason.message : "Pengeluaran gagal dibatalkan.",
      );
    } finally {
      setSaving(false);
    }
  }

  return (
    <Card>
      <SectionTitle
        title="Riwayat pengeluaran"
        description={`Total disetujui (${periodLabel}): ${formatCurrency(activeTotal)}`}
        action={
          canExport && filteredExpenses.length > 0 ? (
            <div className="arrears-heading-actions">
              <Button
                className="button-small"
                type="button"
                variant="secondary"
                onClick={() => exportExpensesPrint(filteredExpenses, periodLabel)}
              >
                <Printer size={14} /> Unduh PDF
              </Button>
              <Button
                className="button-small"
                type="button"
                variant="secondary"
                onClick={() => exportExpensesCsv(filteredExpenses, periodLabel)}
              >
                <Download size={14} /> Unduh CSV
              </Button>
            </div>
          ) : undefined
        }
      />

      {actionError && <Notice>{actionError}</Notice>}
      {actionSuccess && <Notice variant="success">{actionSuccess}</Notice>}

      {allExpenses.length > 0 && (
        <div className="payment-filter-panel">
          <div className="payment-filter-heading">
            <strong>
              Filter periode ({filteredExpenses.length} dari {allExpenses.length})
            </strong>
            {periodMode !== "ALL" && (
              <button
                type="button"
                className="payment-filter-reset"
                onClick={() => {
                  setPeriodMode("ALL");
                  setRangeStart("");
                  setRangeEnd("");
                }}
              >
                Reset filter
              </button>
            )}
          </div>
          <div className="payment-filter-controls">
            <select
              value={periodMode}
              onChange={(event) =>
                setPeriodMode(event.target.value as "ALL" | "YEAR" | "MONTH" | "RANGE")
              }
              aria-label="Mode filter periode pengeluaran"
            >
              <option value="ALL">Semua periode</option>
              <option value="MONTH">Per bulan</option>
              <option value="YEAR">Per tahun</option>
              <option value="RANGE">Rentang tanggal</option>
            </select>
            {periodMode === "MONTH" && (
              <input
                type="month"
                value={selectedMonth}
                onChange={(event) => setSelectedMonth(event.target.value)}
                aria-label="Pilih bulan pengeluaran"
              />
            )}
            {periodMode === "YEAR" && (
              <select
                value={selectedYear}
                onChange={(event) => setSelectedYear(event.target.value)}
                aria-label="Pilih tahun pengeluaran"
              >
                {(availableYears.length > 0 ? availableYears : [selectedYear]).map((yr) => (
                  <option key={yr} value={yr}>
                    Tahun {yr}
                  </option>
                ))}
              </select>
            )}
            {canManage && allExpenses.some((e) => e.status === "VOID") && (
              <label className="period-void-toggle">
                <input
                  type="checkbox"
                  checked={showVoided}
                  onChange={(event) => setShowVoided(event.target.checked)}
                />
                <span>Tampilkan batal</span>
              </label>
            )}
          </div>
          {periodMode === "RANGE" && (
            <div className="ledger-custom-dates">
              <label className="field">
                <span>Dari tanggal</span>
                <input
                  type="date"
                  value={rangeStart}
                  onChange={(event) => setRangeStart(event.target.value)}
                />
              </label>
              <label className="field">
                <span>Sampai tanggal</span>
                <input
                  type="date"
                  value={rangeEnd}
                  onChange={(event) => setRangeEnd(event.target.value)}
                />
              </label>
            </div>
          )}
        </div>
      )}

      {resource.error && <Notice>{resource.error}</Notice>}
      {resource.loading && !resource.data ? (
        <LoadingState />
      ) : !filteredExpenses.length ? (
        <EmptyState
          title="Belum ada pengeluaran"
          description="Pengeluaran pada periode ini akan muncul di sini."
        />
      ) : (
        <div className="expense-list">
          {filteredExpenses.map((expense) => (
            <ExpenseItemRow
              key={expense.id}
              expense={expense}
              canManage={canManage}
              onEdit={openEdit}
              onVoid={openVoid}
            />
          ))}
        </div>
      )}

      {canManage && (
        <>
          <dialog className="rbac-modal" ref={editDialogRef} aria-labelledby="edit-expense-title">
            <div className="rbac-modal-head">
              <div>
                <h2 id="edit-expense-title">Koreksi pengeluaran</h2>
                <p>Perubahan tercatat otomatis di audit log beserta alasan koreksi.</p>
              </div>
              <button
                className="rbac-modal-close"
                type="button"
                aria-label="Tutup edit pengeluaran"
                onClick={() => editDialogRef.current?.close()}
                disabled={saving}
              >
                <X size={18} />
              </button>
            </div>
            <form className="rbac-create-form" onSubmit={submitEdit}>
              {actionError && <Notice>{actionError}</Notice>}
              <div className="rbac-create-grid">
                <label className="field">
                  <span>Pos keuangan</span>
                  <select
                    value={editFundId}
                    onChange={(event) => setEditFundId(event.target.value)}
                    required
                  >
                    {funds.map((fund) => (
                      <option key={fund.id} value={fund.id}>
                        {fund.name}
                      </option>
                    ))}
                  </select>
                </label>
                <label className="field">
                  <span>Tanggal</span>
                  <input
                    type="date"
                    value={editDate}
                    onChange={(event) => setEditDate(event.target.value)}
                    required
                  />
                </label>
                <label className="field field-wide">
                  <span>Nama pengeluaran</span>
                  <input
                    maxLength={150}
                    value={editTitle}
                    onChange={(event) => setEditTitle(event.target.value)}
                    required
                  />
                </label>
                <label className="field">
                  <span>Nominal (Rp)</span>
                  <MoneyInput value={editAmount} onValueChange={setEditAmount} required />
                </label>
                <label className="field field-wide">
                  <span>Keterangan <small>(opsional)</small></span>
                  <textarea
                    rows={2}
                    value={editDescription}
                    onChange={(event) => setEditDescription(event.target.value)}
                  />
                </label>
                <label className="field field-wide">
                  <span>Alasan koreksi <small>(wajib)</small></span>
                  <input
                    maxLength={500}
                    value={editReason}
                    onChange={(event) => setEditReason(event.target.value)}
                    placeholder="Contoh: Salah ketik nominal dari nota asli"
                    required
                  />
                </label>
              </div>
              <div className="form-actions">
                <Button
                  type="button"
                  variant="ghost"
                  onClick={() => editDialogRef.current?.close()}
                  disabled={saving}
                >
                  Batal
                </Button>
                <Button type="submit" disabled={saving}>
                  {saving ? "Menyimpan..." : "Simpan koreksi"}
                </Button>
              </div>
            </form>
          </dialog>

          <dialog className="rbac-modal" ref={voidDialogRef} aria-labelledby="void-expense-title">
            <div className="rbac-modal-head">
              <div>
                <h2 id="void-expense-title">Batalkan pengeluaran</h2>
                <p>
                  Transaksi <strong>{voidingExpense?.title}</strong> tidak akan dihapus, melainkan
                  ditandai <b>Dibatalkan</b> agar jejak audit tetap utuh.
                </p>
              </div>
              <button
                className="rbac-modal-close"
                type="button"
                aria-label="Tutup pembatalan pengeluaran"
                onClick={() => voidDialogRef.current?.close()}
                disabled={saving}
              >
                <X size={18} />
              </button>
            </div>
            <form className="rbac-create-form" onSubmit={submitVoid}>
              {actionError && <Notice>{actionError}</Notice>}
              <label className="field field-wide">
                <span>Alasan pembatalan <small>(wajib)</small></span>
                <textarea
                  rows={3}
                  maxLength={500}
                  value={voidReason}
                  onChange={(event) => setVoidReason(event.target.value)}
                  placeholder="Contoh: Transaksi tercatat ganda"
                  required
                />
              </label>
              <div className="form-actions">
                <Button
                  type="button"
                  variant="ghost"
                  onClick={() => voidDialogRef.current?.close()}
                  disabled={saving}
                >
                  Tutup
                </Button>
                <Button type="submit" variant="danger" disabled={saving}>
                  <Ban size={15} /> {saving ? "Membatalkan..." : "Konfirmasi batalkan"}
                </Button>
              </div>
            </form>
          </dialog>
        </>
      )}
    </Card>
  );
}

function MonthlyPaymentProof({ payment }: { payment: Payment }) {
  const [signedUrl, setSignedUrl] = useState<string | null>(null);
  const [showModal, setShowModal] = useState(false);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function showProof() {
    if (!payment.proofUrl) return;
    setLoading(true);
    setError(null);
    try {
      const url = await getProofSignedUrl(payment.proofUrl);
      if (!url) throw new Error("Bukti transfer tidak dapat dibuka.");
      setSignedUrl(url);
      setShowModal(true);
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Bukti transfer tidak dapat dibuka.",
      );
    } finally {
      setLoading(false);
    }
  }

  if (!payment.proofUrl) {
    return <small className="missing-proof">Bukti transfer tidak tersedia</small>;
  }

  return (
    <>
      <Button
        className="button-small"
        type="button"
        variant="secondary"
        disabled={loading}
        onClick={() => void showProof()}
      >
        <FileImage size={14} /> {loading ? "Memuat..." : "Lihat bukti"}
      </Button>
      {error && <small className="missing-proof">{error}</small>}
      {showModal && signedUrl && (
        <dialog className="rbac-modal" open style={{ zIndex: 120 }}>
          <div
            className="rbac-modal-backdrop"
            onClick={() => setShowModal(false)}
          />
          <div className="rbac-modal-dialog" style={{ maxWidth: "480px", width: "90%" }}>
            <div className="rbac-modal-header">
              <h3 style={{ margin: 0, fontSize: "15px" }}>
                Bukti Transfer · {payment.houseCode ?? "Rumah"}
              </h3>
              <button
                type="button"
                onClick={() => setShowModal(false)}
                aria-label="Tutup bukti transfer"
                style={{
                  background: "none",
                  border: "none",
                  cursor: "pointer",
                  color: "#666",
                  padding: "4px",
                }}
              >
                <X size={18} />
              </button>
            </div>
            <div
              style={{
                marginTop: "14px",
                textAlign: "center",
                background: "#0b1612",
                borderRadius: "10px",
                padding: "10px",
              }}
            >
              <img
                src={signedUrl}
                alt={`Bukti transfer ${payment.houseCode ?? "pembayaran"}`}
                style={{
                  maxWidth: "100%",
                  maxHeight: "70vh",
                  objectFit: "contain",
                  borderRadius: "6px",
                }}
              />
            </div>
          </div>
        </dialog>
      )}
    </>
  );
}

function IncomePanel({
  onFinanceChange,
}: {
  onFinanceChange: () => Promise<void>;
}) {
  const { user } = useAuth();
  const isMainTreasurer = user?.role === "BENDAHARA";
  const canExport = canExportDocuments(user);
  const fundsResource = useResource<FinanceFund[]>("/api/bendahara/funds");
  const unpaidBillsResource = useResource<UnpaidHouseBill[]>(
    "/api/bendahara/bills/unpaid",
  );
  const approvedMonthlyResource = useResource<Payment[]>(
    "/api/bendahara/payments/approved-monthly",
  );
  const otherIncomeResource = useResource<Payment[]>(
    "/api/bendahara/income/other",
  );
  const reloadApprovedMonthly = approvedMonthlyResource.reload;
  const awaitingTreasuryResource = useResource<Payment[]>(
    isMainTreasurer ? "/api/bendahara/payments/awaiting-treasury" : null,
  );
  const reloadAwaitingTreasury = awaitingTreasuryResource.reload;
  const incomeDialog = useRef<HTMLDialogElement>(null);
  const cashDialog = useRef<HTMLDialogElement>(null);
  const editOtherIncomeDialog = useRef<HTMLDialogElement>(null);
  const voidPaymentDialog = useRef<HTMLDialogElement>(null);
  const [fundId, setFundId] = useState("");
  const [source, setSource] = useState("");
  const [amount, setAmount] = useState("");
  const [method, setMethod] = useState<"TRANSFER" | "CASH">("TRANSFER");
  const [notes, setNotes] = useState("");
  const [selectedHouseId, setSelectedHouseId] = useState("");
  const [selectedCashBillKeys, setSelectedCashBillKeys] = useState<string[]>([]);
  const [cashSearchQuery, setCashSearchQuery] = useState("");
  const [cashBlockFilter, setCashBlockFilter] = useState("ALL");
  const [monthlySearchQuery, setMonthlySearchQuery] = useState("");
  const [monthlyBlockFilter, setMonthlyBlockFilter] = useState("ALL");
  const [monthlyYearFilter, setMonthlyYearFilter] = useState("ALL");
  const [monthlyPeriodFilter, setMonthlyPeriodFilter] = useState("ALL");
  const [editingOtherIncome, setEditingOtherIncome] = useState<Payment | null>(null);
  const [voidingPayment, setVoidingPayment] = useState<Payment | null>(null);
  const [editIncomeFundId, setEditIncomeFundId] = useState("");
  const [editIncomeSource, setEditIncomeSource] = useState("");
  const [editIncomeAmount, setEditIncomeAmount] = useState("");
  const [editIncomeMethod, setEditIncomeMethod] = useState<"TRANSFER" | "CASH">("TRANSFER");
  const [editIncomeNotes, setEditIncomeNotes] = useState("");
  const [editIncomeReason, setEditIncomeReason] = useState("");
  const [voidPaymentReason, setVoidPaymentReason] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [success, setSuccess] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [receivingPaymentId, setReceivingPaymentId] = useState<number | null>(
    null,
  );
  useEffect(() => {
    if (!isMainTreasurer) return;

    const refreshIfVisible = () => {
      if (document.visibilityState === "visible") {
        void reloadAwaitingTreasury();
        void reloadApprovedMonthly();
      }
    };
    const intervalId = window.setInterval(refreshIfVisible, 30_000);
    window.addEventListener("focus", refreshIfVisible);
    return () => {
      window.clearInterval(intervalId);
      window.removeEventListener("focus", refreshIfVisible);
    };
  }, [isMainTreasurer, reloadApprovedMonthly, reloadAwaitingTreasury]);
  const funds = (fundsResource.data ?? []).filter(
    (fund) => fund.status === "ACTIVE",
  );
  const unpaidBills = unpaidBillsResource.data ?? [];
  const currentCashPeriod = getJakartaDateKey().slice(0, 7);
  const approvedMonthlyPayments = approvedMonthlyResource.data ?? [];
  const awaitingTreasuryPayments = awaitingTreasuryResource.data ?? [];
  const awaitingTreasuryTotal = awaitingTreasuryPayments.reduce(
    (total, payment) => total + BigInt(payment.amountPaid),
    0n,
  );
  const availableMonthlyBlocks = Array.from(
    new Set(
      approvedMonthlyPayments
        .map((payment) => payment.blockCode)
        .filter((block): block is string => Boolean(block)),
    ),
  ).sort();
  const availableMonthlyYears = Array.from(
    new Set(
      approvedMonthlyPayments
        .map((payment) => payment.periodKey?.slice(0, 4))
        .filter((year): year is string => Boolean(year)),
    ),
  ).sort((a, b) => b.localeCompare(a));
  const availableMonthlyPeriods = Array.from(
    new Set(
      approvedMonthlyPayments
        .map((payment) => payment.periodKey)
        .filter(
          (period): period is string =>
            Boolean(period) &&
            (monthlyYearFilter === "ALL" || period!.startsWith(`${monthlyYearFilter}-`)),
        ),
    ),
  ).sort((a, b) => b.localeCompare(a));
  const filteredMonthlyPayments = approvedMonthlyPayments.filter((payment) => {
    if (
      monthlyBlockFilter !== "ALL" &&
      payment.blockCode !== monthlyBlockFilter
    )
      return false;
    if (
      monthlyYearFilter !== "ALL" &&
      !payment.periodKey?.startsWith(`${monthlyYearFilter}-`)
    )
      return false;
    if (
      monthlyPeriodFilter !== "ALL" &&
      payment.periodKey !== monthlyPeriodFilter
    )
      return false;
    const query = monthlySearchQuery.trim().toLocaleLowerCase();
    if (!query) return true;
    return [payment.houseCode, payment.fundName, payment.periodKey].some(
      (value) => value?.toLocaleLowerCase().includes(query),
    );
  });
  const otherIncomes = otherIncomeResource.data ?? [];

  function openEditOtherIncome(payment: Payment) {
    setEditingOtherIncome(payment);
    setEditIncomeFundId(String(payment.fundId ?? ""));
    setEditIncomeSource(payment.incomeSource ?? "");
    setEditIncomeAmount(formatNominalInput(payment.amountPaid));
    setEditIncomeMethod(payment.paymentMethod);
    setEditIncomeNotes(payment.notes ?? "");
    setEditIncomeReason("");
    setError(null);
    editOtherIncomeDialog.current?.showModal();
  }

  function openVoidPayment(payment: Payment) {
    setVoidingPayment(payment);
    setVoidPaymentReason("");
    setError(null);
    voidPaymentDialog.current?.showModal();
  }

  async function submitEditOtherIncome(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!editingOtherIncome) return;
    const numericAmount = parseNominalInput(editIncomeAmount);
    if (!Number.isSafeInteger(numericAmount) || numericAmount <= 0) {
      setError("Nominal harus berupa bilangan bulat rupiah positif.");
      return;
    }
    if (!editIncomeReason.trim()) {
      setError("Alasan koreksi wajib diisi.");
      return;
    }
    setBusy(true);
    setError(null);
    setSuccess(null);
    try {
      await api(`/api/bendahara/income/other/${editingOtherIncome.id}`, {
        method: "PUT",
        body: jsonBody({
          fundId: Number(editIncomeFundId),
          incomeSource: editIncomeSource.trim(),
          amountPaid: numericAmount,
          paymentMethod: editIncomeMethod,
          notes: editIncomeNotes.trim() || null,
          reason: editIncomeReason.trim(),
        }),
      });
      editOtherIncomeDialog.current?.close();
      setSuccess("Perubahan pemasukan berhasil disimpan dan tercatat di audit log.");
      await Promise.all([otherIncomeResource.reload(), onFinanceChange()]);
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : "Pemasukan gagal diperbarui.");
    } finally {
      setBusy(false);
    }
  }

  async function submitVoidPayment(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!voidingPayment) return;
    if (!voidPaymentReason.trim()) {
      setError("Alasan pembatalan wajib diisi.");
      return;
    }
    setBusy(true);
    setError(null);
    setSuccess(null);
    try {
      await api(`/api/bendahara/payments/${voidingPayment.id}/void`, {
        method: "POST",
        body: jsonBody({ reason: voidPaymentReason.trim() }),
      });
      voidPaymentDialog.current?.close();
      setSuccess(
        voidingPayment.billId
          ? "Pembayaran dibatalkan dan tagihan dikembalikan menjadi Belum lunas."
          : "Pemasukan dibatalkan dan tetap tersimpan sebagai jejak audit.",
      );
      await Promise.all([
        approvedMonthlyResource.reload(),
        otherIncomeResource.reload(),
        unpaidBillsResource.reload(),
        onFinanceChange(),
      ]);
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : "Pembayaran gagal dibatalkan.");
    } finally {
      setBusy(false);
    }
  }
  const filteredUnpaidBills = unpaidBills.filter((bill) => {
    if (
      cashBlockFilter !== "ALL" &&
      bill.houseCode.split("-")[0] !== cashBlockFilter
    )
      return false;
    const query = cashSearchQuery.trim().toLocaleLowerCase();
    return (
      !query ||
      bill.houseCode.toLocaleLowerCase().includes(query) ||
      bill.headName.toLocaleLowerCase().includes(query) ||
      bill.fundName.toLocaleLowerCase().includes(query) ||
      bill.periodKey.toLocaleLowerCase().includes(query)
    );
  });
  const availableCashBlocks = Array.from(
    new Set(
      unpaidBills.map((bill) => bill.houseCode.split("-")[0]).filter(Boolean),
    ),
  ).sort();

  const housesWithUnpaid: Array<{
    houseId: number;
    houseCode: string;
    headName: string;
    dueCount: number;
    prepayCount: number;
  }> = [];
  for (const bill of filteredUnpaidBills) {
    const isPrepay = bill.periodKey > currentCashPeriod;
    const existing = housesWithUnpaid.find(
      (item) => item.houseId === bill.houseId,
    );
    if (existing) {
      if (isPrepay) {
        existing.prepayCount += 1;
      } else {
        existing.dueCount += 1;
      }
    } else {
      housesWithUnpaid.push({
        houseId: bill.houseId,
        houseCode: bill.houseCode,
        headName: bill.headName,
        dueCount: isPrepay ? 0 : 1,
        prepayCount: isPrepay ? 1 : 0,
      });
    }
  }

  const activeHouse =
    housesWithUnpaid.find((item) => String(item.houseId) === selectedHouseId) ??
    housesWithUnpaid[0];
  const houseUnpaidBills = activeHouse
    ? filteredUnpaidBills.filter((bill) => bill.houseId === activeHouse.houseId)
    : [];
  const cashFundGroups = Array.from(
    houseUnpaidBills.reduce(
      (groups, bill) => {
        const isPrepay = bill.periodKey > currentCashPeriod;
        let group = groups.get(bill.fundId);
        if (!group) {
          group = {
            fundId: bill.fundId,
            fundName: bill.fundName,
            dueBills: [],
            prepayBills: [],
          };
          groups.set(bill.fundId, group);
        }
        if (isPrepay) {
          group.prepayBills.push(bill);
        } else {
          group.dueBills.push(bill);
        }
        return groups;
      },
      new Map<
        number,
        {
          fundId: number;
          fundName: string;
          dueBills: UnpaidHouseBill[];
          prepayBills: UnpaidHouseBill[];
        }
      >(),
    )
      .values(),
  ).map((group) => ({
    ...group,
    dueBills: [...group.dueBills].sort((left, right) =>
      left.periodKey.localeCompare(right.periodKey),
    ),
    prepayBills: [...group.prepayBills].sort((left, right) =>
      left.periodKey.localeCompare(right.periodKey),
    ),
  }));
  const activeHouseDueKeys = houseUnpaidBills
    .filter((bill) => bill.periodKey <= currentCashPeriod)
    .map((bill) => bill.key);
  const allDueSelected =
    activeHouseDueKeys.length > 0 &&
    activeHouseDueKeys.every((key) => selectedCashBillKeys.includes(key));
  const selectedCashBills = unpaidBills.filter(
    (bill) =>
      bill.houseId === activeHouse?.houseId &&
      selectedCashBillKeys.includes(bill.key),
  );
  const selectedCashTotal = selectedCashBills.reduce(
    (total, bill) => total + BigInt(bill.amountDue),
    0n,
  );

  function openCashDialog() {
    setError(null);
    setSuccess(null);
    setCashSearchQuery("");
    setCashBlockFilter("ALL");
    setSelectedCashBillKeys([]);
    cashDialog.current?.showModal();
  }

  function closeCashDialog() {
    if (busy) return;
    setError(null);
    setCashSearchQuery("");
    setCashBlockFilter("ALL");
    setSelectedCashBillKeys([]);
    cashDialog.current?.close();
  }

  function toggleAllDueBills() {
    if (allDueSelected) {
      setSelectedCashBillKeys((current) =>
        current.filter((key) => !activeHouseDueKeys.includes(key)),
      );
      return;
    }
    setSelectedCashBillKeys((current) =>
      Array.from(new Set([...current, ...activeHouseDueKeys])),
    );
  }

  function renderCashBillOption(bill: UnpaidHouseBill) {
    const selected = selectedCashBillKeys.includes(bill.key);
    return (
      <label
        className={`bill-payment-option${selected ? " bill-payment-option-selected" : ""}`}
        key={bill.key}
      >
        <input
          type="checkbox"
          checked={selected}
          onChange={(event) =>
            setSelectedCashBillKeys((current) =>
              event.target.checked
                ? [...current, bill.key]
                : current.filter((key) => key !== bill.key),
            )
          }
        />
        <span className="bill-payment-option-main">
          <strong>{formatPeriodLabel(bill.periodKey)}</strong>
          <small>
            {bill.periodKey > currentCashPeriod
              ? "Prabayar"
              : "Tagihan berjalan / tertunggak"}{" "}
            · Jatuh tempo {formatDate(bill.dueDate)}
          </small>
          <BillDueBadge dueDate={bill.dueDate} periodKey={bill.periodKey} />
        </span>
        <strong className="bill-payment-option-amount">
          {formatCurrency(bill.amountDue)}
        </strong>
      </label>
    );
  }

  async function recordIncome(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const numericAmount = parseNominalInput(amount);
    if (!Number.isSafeInteger(numericAmount) || numericAmount <= 0) {
      setError("Nominal harus berupa bilangan bulat rupiah positif.");
      return;
    }
    setBusy(true);
    setError(null);
    setSuccess(null);
    try {
      await api("/api/bendahara/income", {
        method: "POST",
        body: jsonBody({
          fundId: Number(fundId),
          incomeSource: source.trim(),
          amountPaid: numericAmount,
          paymentMethod: method,
          ...(notes.trim() ? { notes: notes.trim() } : {}),
        }),
      });
      setSource("");
      setAmount("");
      setNotes("");
      setSuccess("Pemasukan berhasil dicatat dan masuk ke saldo resmi.");
      incomeDialog.current?.close();
      await Promise.all([otherIncomeResource.reload(), onFinanceChange()]);
    } catch (reason) {
      setError(
        reason instanceof Error ? reason.message : "Pemasukan gagal dicatat.",
      );
    } finally {
      setBusy(false);
    }
  }

  async function recordCash(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (selectedCashBills.length === 0) {
      setError("Pilih setidaknya satu tagihan yang dibayar tunai.");
      return;
    }
    if (selectedCashTotal <= 0n || selectedCashTotal > 9223372036854775807n) {
      setError("Nominal tagihan tidak dapat diproses dengan aman.");
      return;
    }
    setBusy(true);
    setError(null);
    setSuccess(null);
    try {
      const existingBillIds = selectedCashBills
        .map((bill) => bill.billId)
        .filter((billId): billId is number => billId !== null);
      const futureBills = selectedCashBills
        .filter((bill) => bill.billId === null)
        .map((bill) => ({
          fundId: bill.fundId,
          periodKey: bill.periodKey,
          amountDue: String(bill.amountDue),
        }));

      await api("/api/bendahara/payments/cash", {
        method: "POST",
        body: jsonBody({
          houseId: activeHouse?.houseId,
          billIds: existingBillIds,
          futureBills,
          amountPaid: selectedCashTotal.toString(),
        }),
      });
      setSuccess(
        `Pembayaran tunai ${selectedCashBills.length} tagihan untuk ${activeHouse?.houseCode ?? "rumah"} sebesar ${formatCurrency(selectedCashTotal)} tercatat dan tagihan menjadi lunas.`,
      );
      cashDialog.current?.close();
      setCashSearchQuery("");
      setCashBlockFilter("ALL");
      setSelectedCashBillKeys([]);
      await Promise.all([unpaidBillsResource.reload(), onFinanceChange()]);
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Pembayaran tunai gagal dicatat.",
      );
    } finally {
      setBusy(false);
    }
  }

  async function confirmTreasuryReceipt(payment: Payment) {
    const paymentLabel = payment.houseCode ?? payment.incomeSource ?? "pemasukan";
    if (
      !window.confirm(
        `Konfirmasi uang ${formatCurrency(payment.amountPaid)} (${paymentLabel}) sudah diterima Bendahara utama?`,
      )
    ) {
      return;
    }

    setReceivingPaymentId(payment.id);
    setError(null);
    setSuccess(null);
    try {
      await api(`/api/bendahara/payments/${payment.id}/receive`, {
        method: "POST",
      });
      setSuccess("Penerimaan uang oleh Bendahara utama berhasil dicatat.");
      await Promise.all([
        awaitingTreasuryResource.reload(),
        approvedMonthlyResource.reload(),
        onFinanceChange(),
      ]);
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Penerimaan uang gagal dicatat.",
      );
    } finally {
      setReceivingPaymentId(null);
    }
  }

  return (
    <div className="workspace-stack">
      {(error || success) && (
        <Notice variant={success ? "success" : "error"}>
          {success ?? error}
        </Notice>
      )}
      {isMainTreasurer && (
        <Card>
          <div className="treasury-awaiting-header">
            <SectionTitle
              title="Menunggu diterima Bendahara utama"
              description={`Total belum diserahterimakan: ${formatCurrency(awaitingTreasuryTotal)}. Verifikasi pembayaran belum otomatis menambah kas resmi.`}
              action={
                <span className="tiny-count">
                  {awaitingTreasuryPayments.length} transaksi
                </span>
              }
            />
          </div>
          {awaitingTreasuryResource.error && (
            <Notice>{awaitingTreasuryResource.error}</Notice>
          )}
          {awaitingTreasuryResource.loading &&
          !awaitingTreasuryResource.data ? (
            <LoadingState />
          ) : !awaitingTreasuryPayments.length ? (
            <EmptyState
              title="Tidak ada uang menunggu serah terima"
              description="Pembayaran yang diverifikasi petugas lain akan muncul di sini."
            />
          ) : (
            <div className="activity-list">
              {awaitingTreasuryPayments.map((payment) => (
                <article className="activity-row" key={payment.id}>
                  <span className="activity-icon activity-pending">
                    <Wallet size={17} />
                  </span>
                  <div className="activity-main">
                    <strong>
                      {payment.houseCode ?? payment.incomeSource ?? "Pemasukan"}{" "}
                      · {payment.fundName}
                    </strong>
                    <span>
                      Diverifikasi oleh {payment.verifierName ?? "pengurus"} ·{" "}
                      {formatDate(payment.verifiedAt)}
                    </span>
                  </div>
                  <div className="activity-amount">
                    <strong>{formatCurrency(payment.amountPaid)}</strong>
                    <Button
                      className="button-small treasury-receipt-button"
                      type="button"
                      variant="secondary"
                      disabled={receivingPaymentId !== null}
                      onClick={() => void confirmTreasuryReceipt(payment)}
                    >
                      <Check size={14} />{" "}
                      {receivingPaymentId === payment.id
                        ? "Mencatat..."
                        : "Tandai diterima"}
                    </Button>
                  </div>
                </article>
              ))}
            </div>
          )}
        </Card>
      )}
      <Card>
        <SectionTitle
          title="Catat pemasukan lain"
          description="Donasi, sponsor, atau kas non-tagihan."
          action={
            <Button
              type="button"
              variant="secondary"
              onClick={() => {
                setError(null);
                incomeDialog.current?.showModal();
              }}
              disabled={!funds.length}
            >
              <Plus size={16} /> Catat pemasukan
            </Button>
          }
        />
        {fundsResource.error && <Notice>{fundsResource.error}</Notice>}
        <dialog
          className="rbac-modal"
          ref={incomeDialog}
          aria-labelledby="income-modal-title"
        >
          <div className="rbac-modal-head">
            <div>
              <h2 id="income-modal-title">Catat pemasukan lain</h2>
              <p>
                Masukkan detail donasi, sponsor, atau pemasukan non-tagihan.
              </p>
            </div>
            <button
              className="rbac-modal-close"
              type="button"
              aria-label="Tutup form pemasukan"
              onClick={() => incomeDialog.current?.close()}
              disabled={busy}
            >
              <X size={18} />
            </button>
          </div>
          <form className="rbac-create-form" onSubmit={recordIncome}>
            {error && <Notice>{error}</Notice>}
            <div className="rbac-create-grid">
              <label className="field field-wide">
                <span>Pos keuangan</span>
                <select
                  value={fundId}
                  onChange={(event) => setFundId(event.target.value)}
                  required
                >
                  <option value="">Pilih pos</option>
                  {funds.map((fund) => (
                    <option value={fund.id} key={fund.id}>
                      {fund.name}
                    </option>
                  ))}
                </select>
              </label>
              <label className="field field-wide">
                <span>Sumber pemasukan</span>
                <input
                  maxLength={100}
                  value={source}
                  onChange={(event) => setSource(event.target.value)}
                  required
                  placeholder="Contoh: Donasi warga"
                />
              </label>
              <label className="field">
                <span>Nominal (Rp)</span>
                <MoneyInput value={amount} onValueChange={setAmount} required />
              </label>
              <label className="field">
                <span>Metode</span>
                <select
                  value={method}
                  onChange={(event) =>
                    setMethod(event.target.value as "TRANSFER" | "CASH")
                  }
                >
                  <option value="TRANSFER">Transfer</option>
                  <option value="CASH">Tunai</option>
                </select>
              </label>
              <label className="field field-wide">
                <span>
                  Catatan <small>(opsional)</small>
                </span>
                <input
                  maxLength={255}
                  value={notes}
                  onChange={(event) => setNotes(event.target.value)}
                />
              </label>
            </div>
            <div className="form-actions">
              <Button
                type="button"
                variant="ghost"
                onClick={() => incomeDialog.current?.close()}
                disabled={busy}
              >
                Batal
              </Button>
              <Button type="submit" disabled={busy || !funds.length}>
                <ArrowUpRight size={17} />{" "}
                {busy ? "Mencatat..." : "Catat pemasukan"}
              </Button>
            </div>
          </form>
        </dialog>
      </Card>

      <Card>
        <SectionTitle
          title="Pembayaran tunai tagihan"
          description="Pilih beberapa bulan sekaligus, termasuk prabayar hingga 12 bulan ke depan."
          action={
            <Button
              type="button"
              variant="secondary"
              onClick={openCashDialog}
              disabled={busy || unpaidBills.length === 0}
            >
              <Wallet size={17} /> Catat pembayaran tunai
            </Button>
          }
        />
        {unpaidBillsResource.error && (
          <Notice>{unpaidBillsResource.error}</Notice>
        )}
        {unpaidBillsResource.loading && !unpaidBillsResource.data ? (
          <LoadingState />
        ) : unpaidBills.length === 0 ? (
          <EmptyState
            title="Tidak ada tagihan belum lunas"
            description="Semua tagihan rumah aktif saat ini sudah lunas atau sedang menunggu verifikasi."
          />
        ) : (
          <dialog
            className="rbac-modal cash-payment-modal"
            ref={cashDialog}
            aria-labelledby="cash-payment-dialog-title"
            onCancel={(event) => {
              event.preventDefault();
              closeCashDialog();
            }}
          >
            <div className="rbac-modal-head">
              <div>
                <h2 id="cash-payment-dialog-title">Pembayaran tunai tagihan</h2>
                <p>Pilih satu rumah dan satu atau beberapa tagihan yang dibayar penuh secara tunai.</p>
              </div>
              <button
                className="rbac-modal-close"
                type="button"
                aria-label="Tutup pembayaran tunai"
                onClick={closeCashDialog}
                disabled={busy}
              >
                <X size={18} />
              </button>
            </div>
            {error && <Notice>{error}</Notice>}
            <div className="payment-filter-panel">
              <div className="payment-filter-heading">
                <strong>
                  Cari tagihan ({filteredUnpaidBills.length} dari{" "}
                  {unpaidBills.length})
                </strong>
                {(cashSearchQuery || cashBlockFilter !== "ALL") && (
                  <button
                    type="button"
                    className="payment-filter-reset"
                    onClick={() => {
                      setCashSearchQuery("");
                      setCashBlockFilter("ALL");
                      setSelectedCashBillKeys([]);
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
                    value={cashSearchQuery}
                    onChange={(event) => {
                      setCashSearchQuery(event.target.value);
                      setSelectedCashBillKeys([]);
                    }}
                    placeholder="Cari rumah, warga, pos, atau periode..."
                    aria-label="Cari tagihan tunai"
                  />
                  {cashSearchQuery && (
                    <button
                      type="button"
                      onClick={() => {
                        setCashSearchQuery("");
                        setSelectedCashBillKeys([]);
                      }}
                      aria-label="Hapus pencarian"
                    >
                      <X size={13} />
                    </button>
                  )}
                </label>
                {availableCashBlocks.length > 1 && (
                  <select
                    value={cashBlockFilter}
                    onChange={(event) => {
                      setCashBlockFilter(event.target.value);
                      setSelectedCashBillKeys([]);
                    }}
                    aria-label="Filter blok tagihan"
                  >
                    <option value="ALL">Semua blok</option>
                    {availableCashBlocks.map((block) => (
                      <option value={block} key={block}>
                        Blok {block}
                      </option>
                    ))}
                  </select>
                )}
              </div>
            </div>
            {filteredUnpaidBills.length === 0 ? (
              <EmptyState
                title="Tagihan tidak ditemukan"
                description="Coba ubah kata kunci atau reset filter."
              />
            ) : (
              <form className="form-grid" onSubmit={recordCash}>
                <label className="field field-wide">
                  <span>Pilih rumah</span>
                  <select
                    value={activeHouse ? String(activeHouse.houseId) : ""}
                    onChange={(event) => {
                      setSelectedHouseId(event.target.value);
                      setSelectedCashBillKeys([]);
                    }}
                    required
                  >
                    {housesWithUnpaid.map((house) => (
                      <option key={house.houseId} value={house.houseId}>
                        {house.houseCode} · {house.headName} (
                        {house.dueCount > 0 ? `${house.dueCount} belum lunas` : "Lunas"}
                        {house.prepayCount > 0 ? ` · ${house.prepayCount} prabayar` : ""})
                      </option>
                    ))}
                  </select>
                </label>
                <div className="field field-wide">
                  <div className="cash-payment-list-head">
                    <span>Pilih tagihan belum lunas atau prabayar</span>
                    <div className="cash-payment-quick-actions">
                      {activeHouseDueKeys.length > 0 && (
                        <button
                          type="button"
                          className="cash-quick-btn"
                          onClick={toggleAllDueBills}
                          disabled={busy}
                        >
                          {allDueSelected
                            ? "Batalkan belum lunas"
                            : `Pilih semua belum lunas (${activeHouseDueKeys.length})`}
                        </button>
                      )}
                      {selectedCashBillKeys.length > 0 && (
                        <button
                          type="button"
                          className="cash-quick-btn cash-quick-btn-clear"
                          onClick={() => setSelectedCashBillKeys([])}
                          disabled={busy}
                        >
                          Reset pilihan
                        </button>
                      )}
                    </div>
                  </div>
                  <div className="bill-payment-selection">
                    {cashFundGroups.map((group) => {
                      const groupBills = [...group.dueBills, ...group.prepayBills];
                      const selectedCount = groupBills.filter((bill) =>
                        selectedCashBillKeys.includes(bill.key),
                      ).length;
                      return (
                        <details
                          className="bill-payment-fund-group"
                          key={group.fundId}
                          open={cashFundGroups.length === 1 || group.dueBills.length > 0}
                        >
                          <summary>
                            <span className="bill-payment-fund-name">
                              <strong>{group.fundName}</strong>
                              <small>
                                {group.dueBills.length > 0
                                  ? `${group.dueBills.length} belum lunas`
                                  : "Bulan ini lunas"}
                                {group.prepayBills.length > 0
                                  ? ` · ${group.prepayBills.length} prabayar`
                                  : ""}
                              </small>
                            </span>
                            {selectedCount > 0 && (
                              <span className="bill-payment-group-selected">
                                {selectedCount} dipilih
                              </span>
                            )}
                          </summary>
                          <div className="bill-payment-fund-options">
                            {group.dueBills.length > 0 ? (
                              <div className="bill-payment-category">
                                <h4>
                                  Belum lunas / berjalan{" "}
                                  <span>{group.dueBills.length}</span>
                                </h4>
                                <div className="bill-payment-category-options">
                                  {group.dueBills.map(renderCashBillOption)}
                                </div>
                              </div>
                            ) : (
                              <p className="cash-payment-due-clear">
                                Tidak ada tunggakan pada pos ini. Hanya tersedia
                                prabayar di bawah.
                              </p>
                            )}
                            {group.prepayBills.length > 0 && (
                              <details
                                className="bill-payment-prepayment"
                                open={group.dueBills.length === 0}
                              >
                                <summary>
                                  Prabayar ({group.prepayBills.length} bulan ke
                                  depan)
                                </summary>
                                <div className="bill-payment-category-options">
                                  {group.prepayBills.map(renderCashBillOption)}
                                </div>
                              </details>
                            )}
                          </div>
                        </details>
                      );
                    })}
                  </div>
                </div>
                <div className="field-wide cash-payment-sticky-footer">
                  <div className="cash-payment-total-bar">
                    <div>
                      <span>
                        Total diterima ({selectedCashBills.length} tagihan
                        {activeHouse ? ` · ${activeHouse.houseCode}` : ""})
                      </span>
                    </div>
                    <strong>{formatCurrency(selectedCashTotal)}</strong>
                  </div>
                  <div className="form-actions">
                    <Button
                      type="button"
                      variant="ghost"
                      onClick={closeCashDialog}
                      disabled={busy}
                    >
                      Batal
                    </Button>
                    <Button
                      type="submit"
                      variant="primary"
                      disabled={busy || selectedCashBills.length === 0}
                    >
                      <Wallet size={17} />{" "}
                      {busy
                        ? "Mencatat..."
                        : selectedCashTotal > 0n
                          ? `Catat Tunai · ${formatCurrency(selectedCashTotal)}`
                          : "Catat pembayaran tunai"}
                    </Button>
                  </div>
                </div>
              </form>
            )}
          </dialog>
        )}
      </Card>

      <Card>
        <SectionTitle
          title="Iuran bulanan yang sudah dibayar"
          description="Pembayaran tagihan iuran rutin yang sudah disetujui; status serah-terima ditampilkan per transaksi."
          action={
            <div className="arrears-heading-actions">
              <span className="tiny-count">
                {filteredMonthlyPayments.length} pembayaran
              </span>
              {canExport && filteredMonthlyPayments.length > 0 && (
                <>
                  <Button
                    className="button-small"
                    type="button"
                    variant="secondary"
                    onClick={() =>
                      exportApprovedMonthlyPaymentsPrint(filteredMonthlyPayments)
                    }
                    title="Cetak atau simpan data iuran bulanan sebagai PDF"
                  >
                    <Printer size={14} /> Unduh PDF
                  </Button>
                  <Button
                    className="button-small"
                    type="button"
                    variant="secondary"
                    onClick={() =>
                      exportApprovedMonthlyPaymentsCsv(filteredMonthlyPayments)
                    }
                    title="Unduh data iuran bulanan dalam format Excel / CSV"
                  >
                    <Download size={14} /> Unduh CSV
                  </Button>
                </>
              )}
            </div>
          }
        />
        {approvedMonthlyResource.error && (
          <Notice>{approvedMonthlyResource.error}</Notice>
        )}
        {approvedMonthlyResource.loading && !approvedMonthlyResource.data ? (
          <LoadingState />
        ) : approvedMonthlyPayments.length === 0 ? (
          <EmptyState
            title="Belum ada iuran bulanan dibayar"
            description="Pembayaran iuran rutin yang disetujui akan muncul di sini."
          />
        ) : (
          <>
            <div className="payment-filter-panel">
              <div className="payment-filter-heading">
                <strong>
                  Filter pembayaran ({filteredMonthlyPayments.length} dari{" "}
                  {approvedMonthlyPayments.length})
                </strong>
                {(monthlySearchQuery ||
                  monthlyBlockFilter !== "ALL" ||
                  monthlyYearFilter !== "ALL" ||
                  monthlyPeriodFilter !== "ALL") && (
                  <button
                    type="button"
                    className="payment-filter-reset"
                    onClick={() => {
                      setMonthlySearchQuery("");
                      setMonthlyBlockFilter("ALL");
                      setMonthlyYearFilter("ALL");
                      setMonthlyPeriodFilter("ALL");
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
                    value={monthlySearchQuery}
                    onChange={(event) =>
                      setMonthlySearchQuery(event.target.value)
                    }
                    placeholder="Cari rumah, pos, atau periode..."
                    aria-label="Cari pembayaran iuran bulanan"
                  />
                  {monthlySearchQuery && (
                    <button
                      type="button"
                      onClick={() => setMonthlySearchQuery("")}
                      aria-label="Hapus pencarian"
                    >
                      <X size={13} />
                    </button>
                  )}
                </label>
                {availableMonthlyBlocks.length > 1 && (
                  <select
                    value={monthlyBlockFilter}
                    onChange={(event) =>
                      setMonthlyBlockFilter(event.target.value)
                    }
                    aria-label="Filter blok pembayaran"
                  >
                    <option value="ALL">Semua blok</option>
                    {availableMonthlyBlocks.map((block) => (
                      <option value={block} key={block}>
                        Blok {block}
                      </option>
                    ))}
                  </select>
                )}
                {availableMonthlyYears.length > 0 && (
                  <select
                    value={monthlyYearFilter}
                    onChange={(event) => {
                      setMonthlyYearFilter(event.target.value);
                      setMonthlyPeriodFilter("ALL");
                    }}
                    aria-label="Filter tahun iuran"
                  >
                    <option value="ALL">Semua tahun</option>
                    {availableMonthlyYears.map((year) => (
                      <option value={year} key={year}>
                        Tahun {year}
                      </option>
                    ))}
                  </select>
                )}
                {availableMonthlyPeriods.length > 1 && (
                  <select
                    value={monthlyPeriodFilter}
                    onChange={(event) =>
                      setMonthlyPeriodFilter(event.target.value)
                    }
                    aria-label="Filter periode iuran"
                  >
                    <option value="ALL">Semua bulan</option>
                    {availableMonthlyPeriods.map((period) => (
                      <option value={period} key={period}>
                        {formatPeriodLabel(period)}
                      </option>
                    ))}
                  </select>
                )}
              </div>
            </div>
            {filteredMonthlyPayments.length === 0 ? (
              <EmptyState
                title="Pembayaran tidak ditemukan"
                description="Coba ubah kata kunci atau reset filter."
              />
            ) : (
              <div className="activity-list">
                {filteredMonthlyPayments.map((payment) => (
                  <article className="activity-row" key={payment.id}>
                    <span className="activity-icon activity-approved">
                      <Check size={17} />
                    </span>
                    <div className="activity-main">
                      <strong>
                        {payment.houseCode ?? "Rumah"} · {payment.fundName}
                      </strong>
                      <span>
                        Periode {payment.periodKey ?? "—"} · Disetujui{" "}
                        {formatDate(payment.verifiedAt ?? payment.createdAt)} ·{" "}
                        {payment.treasuryReceivedAt
                          ? "Diterima Bendahara utama"
                          : "Menunggu serah terima"}
                      </span>
                    </div>
                    <div className="activity-amount">
                      <strong>{formatCurrency(payment.amountPaid)}</strong>
                      <StatusBadge status="APPROVED" />
                      {payment.paymentMethod === "TRANSFER" && (
                        <MonthlyPaymentProof payment={payment} />
                      )}
                      {isMainTreasurer && (
                        <div className="tx-row-actions">
                          <button
                            type="button"
                            className="tx-action-btn tx-action-btn-danger"
                            onClick={() => openVoidPayment(payment)}
                            title="Batalkan pembayaran ini"
                          >
                            <Ban size={12} /> Batal
                          </button>
                        </div>
                      )}
                    </div>
                  </article>
                ))}
              </div>
            )}
          </>
        )}
      </Card>

      <Card>
        <SectionTitle
          title="Riwayat pemasukan lain"
          description="Donasi, sponsor, atau kas non-tagihan (dapat dikoreksi atau dibatalkan dengan alasan)."
          action={<span className="tiny-count">{otherIncomes.length} catatan</span>}
        />
        {otherIncomeResource.error && <Notice>{otherIncomeResource.error}</Notice>}
        {otherIncomeResource.loading && !otherIncomeResource.data ? (
          <LoadingState />
        ) : otherIncomes.length === 0 ? (
          <EmptyState
            title="Belum ada pemasukan lain"
            description="Donasi atau pemasukan non-tagihan yang dicatat akan muncul di sini."
          />
        ) : (
          <div className="activity-list">
            {otherIncomes.map((payment) => {
              const isVoid = payment.status === "VOID";
              return (
                <article
                  className={`activity-row${isVoid ? " expense-row-void" : ""}`}
                  key={payment.id}
                >
                  <span className={`activity-icon ${isVoid ? "activity-rejected" : "activity-approved"}`}>
                    {isVoid ? <Ban size={17} /> : <Check size={17} />}
                  </span>
                  <div className="activity-main">
                    <strong>
                      {payment.incomeSource ?? "Pemasukan lain"} · {payment.fundName}
                    </strong>
                    <span>
                      {payment.paymentMethod === "CASH" ? "Tunai" : "Transfer"} ·{" "}
                      {formatDate(payment.createdAt)}
                      {payment.notes ? ` · ${payment.notes}` : ""}
                    </span>
                    {isVoid && payment.voidReason && (
                      <small className="reject-note">Alasan batal: {payment.voidReason}</small>
                    )}
                  </div>
                  <div className="activity-amount">
                    <strong className={isVoid ? "tx-amount-void" : undefined}>
                      {formatCurrency(payment.amountPaid)}
                    </strong>
                    <StatusBadge status={payment.status} />
                    {!isVoid && (
                      <div className="tx-row-actions">
                        <button
                          type="button"
                          className="tx-action-btn"
                          onClick={() => openEditOtherIncome(payment)}
                        >
                          <Pencil size={12} /> Edit
                        </button>
                        <button
                          type="button"
                          className="tx-action-btn tx-action-btn-danger"
                          onClick={() => openVoidPayment(payment)}
                        >
                          <Ban size={12} /> Batal
                        </button>
                      </div>
                    )}
                  </div>
                </article>
              );
            })}
          </div>
        )}
      </Card>

      <dialog className="rbac-modal" ref={editOtherIncomeDialog} aria-labelledby="edit-other-income-title">
        <div className="rbac-modal-head">
          <div>
            <h2 id="edit-other-income-title">Koreksi pemasukan lain</h2>
            <p>Perubahan tercatat otomatis di audit log beserta alasan koreksi.</p>
          </div>
          <button
            className="rbac-modal-close"
            type="button"
            aria-label="Tutup koreksi pemasukan"
            onClick={() => editOtherIncomeDialog.current?.close()}
            disabled={busy}
          >
            <X size={18} />
          </button>
        </div>
        <form className="rbac-create-form" onSubmit={submitEditOtherIncome}>
          {error && <Notice>{error}</Notice>}
          <div className="rbac-create-grid">
            <label className="field field-wide">
              <span>Pos keuangan</span>
              <select
                value={editIncomeFundId}
                onChange={(event) => setEditIncomeFundId(event.target.value)}
                required
              >
                {(fundsResource.data ?? []).map((fund) => (
                  <option key={fund.id} value={fund.id}>
                    {fund.name}
                  </option>
                ))}
              </select>
            </label>
            <label className="field field-wide">
              <span>Sumber pemasukan</span>
              <input
                maxLength={100}
                value={editIncomeSource}
                onChange={(event) => setEditIncomeSource(event.target.value)}
                required
              />
            </label>
            <label className="field">
              <span>Nominal (Rp)</span>
              <MoneyInput value={editIncomeAmount} onValueChange={setEditIncomeAmount} required />
            </label>
            <label className="field">
              <span>Metode</span>
              <select
                value={editIncomeMethod}
                onChange={(event) => setEditIncomeMethod(event.target.value as "TRANSFER" | "CASH")}
              >
                <option value="TRANSFER">Transfer</option>
                <option value="CASH">Tunai</option>
              </select>
            </label>
            <label className="field field-wide">
              <span>Catatan <small>(opsional)</small></span>
              <input
                maxLength={255}
                value={editIncomeNotes}
                onChange={(event) => setEditIncomeNotes(event.target.value)}
              />
            </label>
            <label className="field field-wide">
              <span>Alasan koreksi <small>(wajib)</small></span>
              <input
                maxLength={500}
                value={editIncomeReason}
                onChange={(event) => setEditIncomeReason(event.target.value)}
                placeholder="Contoh: Salah ketik nominal donasi"
                required
              />
            </label>
          </div>
          <div className="form-actions">
            <Button
              type="button"
              variant="ghost"
              onClick={() => editOtherIncomeDialog.current?.close()}
              disabled={busy}
            >
              Batal
            </Button>
            <Button type="submit" disabled={busy}>
              {busy ? "Menyimpan..." : "Simpan koreksi"}
            </Button>
          </div>
        </form>
      </dialog>

      <dialog className="rbac-modal" ref={voidPaymentDialog} aria-labelledby="void-payment-title">
        <div className="rbac-modal-head">
          <div>
            <h2 id="void-payment-title">Batalkan pembayaran</h2>
            <p>
              {voidingPayment?.billId
                ? `Pembayaran ${voidingPayment.houseCode ?? "rumah"} (${formatCurrency(voidingPayment.amountPaid)}) akan ditandai Dibatalkan dan tagihannya kembali menjadi Belum lunas.`
                : `Pemasukan "${voidingPayment?.incomeSource ?? ""}" (${formatCurrency(voidingPayment?.amountPaid ?? 0)}) akan ditandai Dibatalkan tanpa menghapus jejak audit.`}
            </p>
          </div>
          <button
            className="rbac-modal-close"
            type="button"
            aria-label="Tutup pembatalan pembayaran"
            onClick={() => voidPaymentDialog.current?.close()}
            disabled={busy}
          >
            <X size={18} />
          </button>
        </div>
        <form className="rbac-create-form" onSubmit={submitVoidPayment}>
          {error && <Notice>{error}</Notice>}
          <label className="field field-wide">
            <span>Alasan pembatalan <small>(wajib)</small></span>
            <textarea
              rows={3}
              maxLength={500}
              value={voidPaymentReason}
              onChange={(event) => setVoidPaymentReason(event.target.value)}
              placeholder="Contoh: Salah pilih rumah saat pencatatan tunai"
              required
            />
          </label>
          <div className="form-actions">
            <Button
              type="button"
              variant="ghost"
              onClick={() => voidPaymentDialog.current?.close()}
              disabled={busy}
            >
              Tutup
            </Button>
            <Button type="submit" variant="danger" disabled={busy}>
              <Ban size={15} /> {busy ? "Membatalkan..." : "Konfirmasi batalkan"}
            </Button>
          </div>
        </form>
      </dialog>
    </div>
  );
}

function ArrearsPanel({
  compact = false,
  onResidentDocumentReviewed,
}: {
  compact?: boolean;
  onResidentDocumentReviewed?: () => Promise<void>;
}) {
  const { user } = useAuth();
  const resource = useResource<HouseArrears[]>("/api/ketua/houses/arrears");
  const houseDialog = useRef<HTMLDialogElement>(null);
  const [editingHouse, setEditingHouse] = useState<HouseArrears | null>(null);
  const [formKey, setFormKey] = useState(0);
  const [updatingHouseId, setUpdatingHouseId] = useState<number | null>(null);
  const [actionError, setActionError] = useState<string | null>(null);
  const [actionSuccess, setActionSuccess] = useState<string | null>(null);
  const [searchQuery, setSearchQuery] = useState("");
  const [selectedBlock, setSelectedBlock] = useState("ALL");
  const [selectedOccupancy, setSelectedOccupancy] = useState<string>("ALL");
  const [selectedAccountFilter, setSelectedAccountFilter] = useState<
    "ALL" | "ACTIVE" | "INACTIVE"
  >("ALL");
  const [selectedDocFilter, setSelectedDocFilter] = useState<string>("ALL");
  const [selectedDigitalReviewGroup, setSelectedDigitalReviewGroup] = useState<
    "PENDING" | "OTHER"
  >("PENDING");
  const [verifyingHouse, setVerifyingHouse] = useState<HouseArrears | null>(
    null,
  );
  const [deletingHouse, setDeletingHouse] = useState<HouseArrears | null>(null);
  const [managingTenantsHouse, setManagingTenantsHouse] =
    useState<HouseArrears | null>(null);
  const verifyDocsDialog = useRef<HTMLDialogElement>(null);
  const deleteWargaDialog = useRef<HTMLDialogElement>(null);
  const isSecretaryDocumentReview = user?.role === "SEKRETARIS" && !compact;
  const {
    data: pendingDocuments,
    error: pendingDocumentsError,
    loading: pendingDocumentsLoading,
    reload: reloadPendingDocuments,
  } = useResource<ResidentDocument[]>(
    isSecretaryDocumentReview
      ? "/api/sekretaris/resident-documents/pending"
      : null,
  );
  useEffect(() => {
    if (!isSecretaryDocumentReview) return;

    const refreshIfVisible = () => {
      if (document.visibilityState === "visible") {
        void reloadPendingDocuments();
      }
    };
    const intervalId = window.setInterval(refreshIfVisible, 30_000);
    window.addEventListener("focus", refreshIfVisible);
    return () => {
      window.clearInterval(intervalId);
      window.removeEventListener("focus", refreshIfVisible);
    };
  }, [isSecretaryDocumentReview, reloadPendingDocuments]);

  const rows = resource.data ?? [];
  const hasPendingDocumentsData =
    isSecretaryDocumentReview &&
    !pendingDocumentsError &&
    pendingDocuments !== null;
  const pendingDocumentsByHouse = new Map<number, ResidentDocument[]>();
  for (const document of pendingDocuments ?? []) {
    const houseDocuments = pendingDocumentsByHouse.get(document.houseId) ?? [];
    houseDocuments.push(document);
    pendingDocumentsByHouse.set(document.houseId, houseDocuments);
  }

  // Ambil daftar blok unik dari data rumah
  const availableBlocks = Array.from(
    new Set(rows.map((r) => r.blockCode).filter(Boolean)),
  ).sort();
  const activeAccountCount = rows.filter((row) => row.hasAccount).length;

  // Filter data berdasarkan blok, status hunian, kelengkapan berkas, dan kata kunci pencarian
  const filteredRows = rows.filter((row) => {
    if (selectedBlock !== "ALL" && row.blockCode !== selectedBlock) {
      return false;
    }
    if (
      selectedOccupancy !== "ALL" &&
      row.occupancyStatus !== selectedOccupancy
    ) {
      return false;
    }
    if (selectedAccountFilter === "ACTIVE" && !row.hasAccount) {
      return false;
    }
    if (selectedAccountFilter === "INACTIVE" && row.hasAccount) {
      return false;
    }
    if (selectedDocFilter !== "ALL") {
      const isComplete = Boolean(row.ktpVerified && row.kkVerified);
      if (selectedDocFilter === "VERIFIED" && !isComplete) return false;
      if (selectedDocFilter === "UNVERIFIED" && isComplete) return false;
    }
    if (searchQuery.trim()) {
      const q = searchQuery.toLowerCase().trim();
      const matchCode = row.houseCode.toLowerCase().includes(q);
      const matchBlock = row.blockCode.toLowerCase().includes(q);
      const matchNum = row.houseNumber.toLowerCase().includes(q);
      const matchHead = row.headName.toLowerCase().includes(q);
      return matchCode || matchBlock || matchNum || matchHead;
    }
    return true;
  });

  const pendingReviewRows = hasPendingDocumentsData
    ? filteredRows.filter((row) => pendingDocumentsByHouse.has(row.houseId))
    : [];
  const otherRows = hasPendingDocumentsData
    ? filteredRows.filter((row) => !pendingDocumentsByHouse.has(row.houseId))
    : filteredRows;
  const groupedRows = hasPendingDocumentsData
    ? selectedDigitalReviewGroup === "PENDING"
      ? pendingReviewRows
      : otherRows
    : filteredRows;
  const visibleRows = compact ? filteredRows.slice(0, 5) : groupedRows;
  const documentsLoading =
    isSecretaryDocumentReview && pendingDocumentsLoading && !pendingDocuments;

  async function refreshPendingDocuments() {
    await Promise.all([
      reloadPendingDocuments(),
      onResidentDocumentReviewed?.(),
    ]);
  }
  const permission = user?.menus.find((menu) => menu.key === "arrears");
  const isManagerRole =
    user?.role === "SEKRETARIS" ||
    user?.role === "KETUA" ||
    user?.role === "ADMIN";
  const canCreate = !compact && Boolean(permission?.canCreate || isManagerRole);
  const canUpdate = !compact && Boolean(permission?.canUpdate || isManagerRole);
  const canDelete = !compact && Boolean(permission?.canDelete || isManagerRole);
  const canManageTenants =
    !compact &&
    Boolean(permission?.canUpdate) &&
    (user?.role === "SEKRETARIS" || user?.role === "ADMIN");
  const canResetWargaPasswords = Boolean(
    user?.menus.find((menu) => menu.key === "user_password_reset")?.canCreate,
  );
  const canExport = !compact && canExportDocuments(user);

  function openHouseForm(house: HouseArrears | null = null) {
    setEditingHouse(house);
    setFormKey((current) => current + 1);
    setActionError(null);
    setActionSuccess(null);
    houseDialog.current?.showModal();
  }

  async function setHouseActive(house: HouseArrears, isActive: boolean) {
    const action = isActive ? "mengaktifkan" : "menonaktifkan";
    if (
      !isActive &&
      !window.confirm(
        `Nonaktifkan rumah ${house.houseCode}? Riwayat tagihan dan pembayaran tetap disimpan.`,
      )
    ) {
      return;
    }
    setUpdatingHouseId(house.houseId);
    setActionError(null);
    setActionSuccess(null);
    try {
      await api(`/api/sekretaris/houses/${house.houseId}/active`, {
        method: "POST",
        body: jsonBody({ isActive }),
      });
      setActionSuccess(`Rumah ${house.houseCode} berhasil ${action}.`);
      await resource.reload();
    } catch (reason) {
      setActionError(
        reason instanceof Error ? reason.message : `Gagal ${action} rumah.`,
      );
    } finally {
      setUpdatingHouseId(null);
    }
  }

  async function regenerateClaimCode(house: HouseArrears) {
    const confirmMsg = house.hasAccount
      ? `Buat kode klaim baru untuk ${house.houseCode}? Untuk mereset password akun aktif, gunakan tombol Reset password.`
      : `Buat ulang kode klaim untuk rumah ${house.houseCode}?`;
    if (!window.confirm(confirmMsg)) return;

    setUpdatingHouseId(house.houseId);
    setActionError(null);
    setActionSuccess(null);
    try {
      const result = await api<{ claimCode: string }>(
        `/api/sekretaris/houses/${house.houseId}/claim-code`,
        { method: "POST" },
      );
      setActionSuccess(
        `Kode klaim baru untuk rumah ${house.houseCode}: ${result.claimCode}`,
      );
      await resource.reload();
    } catch (reason) {
      setActionError(
        reason instanceof Error
          ? reason.message
          : "Gagal membuat kode klaim baru.",
      );
    } finally {
      setUpdatingHouseId(null);
    }
  }

  async function resetOwnerPassword(house: HouseArrears) {
    if (!house.wargaId) {
      setActionError(
        `Data warga untuk rumah ${house.houseCode} tidak ditemukan.`,
      );
      return;
    }
    if (
      !window.confirm(
        `Reset password akun warga pemilik rumah ${house.houseCode}? Password sementara harus disampaikan secara pribadi.`,
      )
    ) {
      return;
    }

    setUpdatingHouseId(house.houseId);
    setActionError(null);
    setActionSuccess(null);
    try {
      const result = await api<{ temporaryPassword: string }>(
        `/api/sekretaris/warga/${house.wargaId}/reset-password`,
        { method: "POST" },
      );
      setActionSuccess(
        `Password akun warga ${house.houseCode} berhasil direset. Password sementara: ${result.temporaryPassword}. Sampaikan secara pribadi dan minta warga menggantinya saat masuk.`,
      );
    } catch (reason) {
      setActionError(
        reason instanceof Error
          ? reason.message
          : `Password warga ${house.houseCode} gagal direset.`,
      );
    } finally {
      setUpdatingHouseId(null);
    }
  }

  async function copyPureClaimCode(house: HouseArrears) {
    if (!house.claimCode) return;
    try {
      await navigator.clipboard.writeText(house.claimCode);
      setActionSuccess(
        `Kode klaim ${house.claimCode} (rumah ${house.houseCode}) berhasil disalin.`,
      );
      setActionError(null);
    } catch {
      setActionError(
        `Kode klaim ${house.houseCode}: ${house.claimCode} (salin manual).`,
      );
    }
  }

  return (
    <Card>
      <SectionTitle
        title="Administrasi warga & rekap rumah"
        description="Kelola data hunian, verifikasi berkas administrasi (KTP & KK), dan status tagihan kas."
        action={
          <div className="arrears-heading-actions">
            <span className="tiny-count">
              {visibleRows.length} dari {rows.length} rumah
            </span>
            {!compact && rows.length > 0 && (
              <span
                className="tiny-count"
                style={{
                  color: "#15803d",
                  background: "#dcfce7",
                  borderColor: "#bbf7d0",
                  fontWeight: 600,
                }}
              >
                ✓ {rows.filter((r) => r.ktpVerified && r.kkVerified).length}{" "}
                Berkas Lengkap
              </span>
            )}
            {canExport && filteredRows.length > 0 && (
              <>
                <Button
                  className="button-small"
                  type="button"
                  variant="secondary"
                  onClick={() => exportWargaListPrint(filteredRows)}
                  title="Cetak atau simpan daftar warga sebagai PDF"
                >
                  <Printer size={14} /> Unduh PDF
                </Button>
                <Button
                  className="button-small"
                  type="button"
                  variant="secondary"
                  onClick={() => exportWargaListCsv(filteredRows)}
                  title="Unduh daftar warga format Excel / CSV"
                >
                  <Download size={14} /> Unduh CSV
                </Button>
              </>
            )}
            {canCreate && (
              <Button
                className="button-small"
                type="button"
                onClick={() => openHouseForm()}
              >
                <Plus size={15} /> Tambah rumah
              </Button>
            )}
          </div>
        }
      />
      {resource.error && <Notice>{resource.error}</Notice>}
      {pendingDocumentsError && (
        <Notice>
          {pendingDocumentsError} Daftar rumah ditampilkan tanpa pemisahan
          status dokumen digital.
        </Notice>
      )}
      {actionError && <Notice>{actionError}</Notice>}
      {actionSuccess && <Notice variant="success">{actionSuccess}</Notice>}

      {!compact && rows.length > 0 && (
        <div
          style={{
            display: "flex",
            flexWrap: "wrap",
            alignItems: "center",
            gap: "10px",
            marginBottom: "16px",
            padding: "10px 14px",
            borderRadius: "10px",
            background: "#f8faf9",
            border: "1px solid #e2e8e4",
          }}
        >
          <div
            style={{
              display: "flex",
              alignItems: "center",
              gap: "6px",
              flex: "1 1 200px",
              position: "relative",
            }}
          >
            <Search
              size={15}
              style={{ color: "#687e72", position: "absolute", left: "10px" }}
            />
            <input
              type="text"
              placeholder="Cari nomor/blok rumah atau nama warga..."
              value={searchQuery}
              onChange={(e) => setSearchQuery(e.target.value)}
              style={{
                width: "100%",
                paddingLeft: "32px",
                paddingRight: "10px",
                height: "34px",
                fontSize: "12px",
                borderRadius: "8px",
                border: "1px solid #ccd8d1",
                background: "#ffffff",
              }}
            />
            {searchQuery && (
              <button
                type="button"
                onClick={() => setSearchQuery("")}
                style={{
                  position: "absolute",
                  right: "8px",
                  background: "transparent",
                  border: "none",
                  color: "#83958b",
                  cursor: "pointer",
                  padding: "2px",
                }}
                title="Hapus pencarian"
              >
                <X size={14} />
              </button>
            )}
          </div>

          {availableBlocks.length > 0 && (
            <div style={{ display: "flex", alignItems: "center", gap: "6px" }}>
              <span
                style={{ fontSize: "11px", color: "#687e72", fontWeight: 600 }}
              >
                Filter Blok:
              </span>
              <select
                value={selectedBlock}
                onChange={(e) => setSelectedBlock(e.target.value)}
                style={{
                  height: "34px",
                  fontSize: "12px",
                  borderRadius: "8px",
                  border: "1px solid #ccd8d1",
                  background: "#ffffff",
                  padding: "0 8px",
                  cursor: "pointer",
                }}
              >
                <option value="ALL">Semua Blok ({rows.length})</option>
                {availableBlocks.map((blk) => {
                  const countInBlock = rows.filter(
                    (r) => r.blockCode === blk,
                  ).length;
                  return (
                    <option key={blk} value={blk}>
                      Blok {blk} ({countInBlock})
                    </option>
                  );
                })}
              </select>
            </div>
          )}

          <div style={{ display: "flex", alignItems: "center", gap: "6px" }}>
            <span
              style={{ fontSize: "11px", color: "#687e72", fontWeight: 600 }}
            >
              Status Hunian:
            </span>
            <select
              value={selectedOccupancy}
              onChange={(e) => setSelectedOccupancy(e.target.value)}
              style={{
                height: "34px",
                fontSize: "12px",
                borderRadius: "8px",
                border: "1px solid #ccd8d1",
                background: "#ffffff",
                padding: "0 8px",
                cursor: "pointer",
              }}
            >
              <option value="ALL">Semua Hunian</option>
              <option value="OWNER_OCCUPIED">Dihuni Pemilik</option>
              <option value="RENTED">Dikontrakan</option>
              <option value="VACANT">Belum Dihuni</option>
            </select>
          </div>

          <div style={{ display: "flex", alignItems: "center", gap: "6px" }}>
            <span
              style={{ fontSize: "11px", color: "#687e72", fontWeight: 600 }}
            >
              Status Akun:
            </span>
            <select
              value={selectedAccountFilter}
              onChange={(event) =>
                setSelectedAccountFilter(
                  event.target.value as "ALL" | "ACTIVE" | "INACTIVE",
                )
              }
              style={{
                height: "34px",
                fontSize: "12px",
                borderRadius: "8px",
                border: "1px solid #ccd8d1",
                background: "#ffffff",
                padding: "0 8px",
                cursor: "pointer",
              }}
            >
              <option value="ALL">Semua akun ({rows.length})</option>
              <option value="ACTIVE">
                Sudah aktivasi ({activeAccountCount})
              </option>
              <option value="INACTIVE">
                Belum aktivasi ({rows.length - activeAccountCount})
              </option>
            </select>
          </div>

          <div style={{ display: "flex", alignItems: "center", gap: "6px" }}>
            <span
              style={{ fontSize: "11px", color: "#687e72", fontWeight: 600 }}
            >
              Berkas KTP/KK:
            </span>
            <select
              value={selectedDocFilter}
              onChange={(e) => setSelectedDocFilter(e.target.value)}
              style={{
                height: "34px",
                fontSize: "12px",
                borderRadius: "8px",
                border: "1px solid #ccd8d1",
                background: "#ffffff",
                padding: "0 8px",
                cursor: "pointer",
              }}
            >
              <option value="ALL">Semua Berkas</option>
              <option value="UNVERIFIED">Belum Lengkap</option>
              <option value="VERIFIED">Lengkap (KTP & KK)</option>
            </select>
          </div>
        </div>
      )}

      {isSecretaryDocumentReview &&
        !pendingDocumentsError &&
        !documentsLoading && (
          <div
            style={{
              display: "flex",
              flexWrap: "wrap",
              gap: "8px",
              marginBottom: "14px",
            }}
          >
            <Button
              type="button"
              className="button-small"
              variant={
                selectedDigitalReviewGroup === "PENDING"
                  ? undefined
                  : "secondary"
              }
              onClick={() => setSelectedDigitalReviewGroup("PENDING")}
              aria-pressed={selectedDigitalReviewGroup === "PENDING"}
            >
              Perlu verifikasi ({pendingReviewRows.length} rumah)
            </Button>
            <Button
              type="button"
              className="button-small"
              variant={
                selectedDigitalReviewGroup === "OTHER" ? undefined : "secondary"
              }
              onClick={() => setSelectedDigitalReviewGroup("OTHER")}
              aria-pressed={selectedDigitalReviewGroup === "OTHER"}
            >
              Tidak ada yang menunggu ({otherRows.length} rumah)
            </Button>
          </div>
        )}

      {(resource.loading && !resource.data) || documentsLoading ? (
        <LoadingState />
      ) : !rows.length ? (
        <EmptyState
          title="Belum ada data rumah"
          description="Tambahkan rumah untuk mulai mengelola rekap dan tagihannya."
        />
      ) : !visibleRows.length ? (
        <EmptyState
          title={
            isSecretaryDocumentReview &&
            selectedDigitalReviewGroup === "PENDING"
              ? "Tidak ada dokumen digital yang menunggu verifikasi"
              : "Tidak ada rumah yang cocok"
          }
          description={
            isSecretaryDocumentReview &&
            selectedDigitalReviewGroup === "PENDING"
              ? "Rumah yang memiliki dokumen digital tertunda akan muncul di kelompok ini."
              : "Tidak ditemukan rumah dengan kriteria filter/pencarian yang dipilih."
          }
        />
      ) : (
        <div className="arrears-list">
          {visibleRows.map((row) => (
            <div
              className={`arrears-row${row.isActive ? "" : " arrears-row-inactive"}`}
              key={row.houseId}
            >
              <span className="house-avatar">{row.houseCode.slice(0, 1)}</span>
              <div className="arrears-house">
                <strong>
                  {row.houseCode}
                  {hasPendingDocumentsData &&
                    pendingDocumentsByHouse.has(row.houseId) && (
                      <span
                        className="doc-badge doc-badge-pending"
                        style={{ marginLeft: "6px" }}
                      >
                        {pendingDocumentsByHouse.get(row.houseId)?.length ?? 0}{" "}
                        digital menunggu
                      </span>
                    )}
                </strong>
                <span>{row.headName}</span>
                {hasPendingDocumentsData &&
                  pendingDocumentsByHouse.has(row.houseId) && (
                    <small style={{ color: "#b45309" }}>
                      Menunggu:{" "}
                      {(pendingDocumentsByHouse.get(row.houseId) ?? [])
                        .map(
                          (document) =>
                            `${document.documentType} ${document.residentName} (${document.residentType === "TENANT" ? "Penyewa" : "Pemilik"})`,
                        )
                        .join(", ")}
                    </small>
                  )}
                <span className="house-occupancy-label">
                  {row.occupancyStatus === "RENTED"
                    ? "Dikontrakan"
                    : row.occupancyStatus === "VACANT"
                      ? "Belum dihuni"
                      : "Dihuni pemilik"}
                  {row.hasAccount && !row.claimCode ? " · Akun aktif" : ""}
                </span>
                <span
                  style={{
                    display: "inline-flex",
                    gap: "4px",
                    flexWrap: "wrap",
                    marginTop: "2px",
                  }}
                >
                  <span
                    className={`doc-badge ${row.ktpVerified ? "doc-badge-verified" : "doc-badge-pending"}`}
                    title={
                      row.ktpVerified
                        ? "KTP sudah diverifikasi Sekretaris"
                        : "KTP belum diserahkan"
                    }
                  >
                    KTP {row.ktpVerified ? "✓" : "—"}
                  </span>
                  <span
                    className={`doc-badge ${row.kkVerified ? "doc-badge-verified" : "doc-badge-pending"}`}
                    title={
                      row.kkVerified
                        ? "KK sudah diverifikasi Sekretaris"
                        : "KK belum diserahkan"
                    }
                  >
                    KK {row.kkVerified ? "✓" : "—"}
                  </span>
                </span>

                {/* Kontak Telepon: Pemilik dan Pengontrak / Warga */}
                <div
                  style={{
                    display: "flex",
                    flexDirection: "column",
                    gap: "3px",
                    marginTop: "4px",
                  }}
                >
                  {row.occupancyStatus === "RENTED" ? (
                    <>
                      {/* Kontak Pemilik Rumah */}
                      <span
                        className="house-owner-badge"
                        style={{ margin: 0 }}
                        title="Kontak Pemilik Rumah (Yang Mengontrakkan)"
                      >
                        <strong>Pemilik:</strong>{" "}
                        {row.ownerPhone ? (
                          <a
                            href={`https://wa.me/${row.ownerPhone.replace(/[^0-9]/g, "").replace(/^0/, "62")}`}
                            target="_blank"
                            rel="noreferrer"
                            className="wa-link"
                          >
                            <MessageCircle size={12} /> {row.ownerPhone}
                          </a>
                        ) : (
                          <i style={{ color: "#b45309", fontSize: "11px" }}>
                            Belum ada no HP
                          </i>
                        )}
                      </span>

                      {/* Kontak Warga yang Mengontrak */}
                      <span
                        className="house-contact-badge"
                        style={{ margin: 0 }}
                        title="Kontak Warga yang Mengontrak"
                      >
                        <strong>Pengontrak:</strong>{" "}
                        {row.phone ? (
                          <a
                            href={`https://wa.me/${row.phone.replace(/[^0-9]/g, "").replace(/^0/, "62")}`}
                            target="_blank"
                            rel="noreferrer"
                            className="wa-link"
                            title="Hubungi pengontrak via WhatsApp"
                          >
                            <MessageCircle size={12} /> {row.phone}
                          </a>
                        ) : row.phoneMasked ? (
                          <span>
                            <Phone
                              size={11}
                              style={{
                                display: "inline",
                                verticalAlign: "middle",
                                marginRight: "2px",
                              }}
                            />
                            {row.phoneMasked}
                          </span>
                        ) : (
                          <i style={{ color: "#83958b", fontSize: "11px" }}>
                            Belum ada no HP
                          </i>
                        )}
                      </span>
                    </>
                  ) : (
                    <>
                      {/* Dihuni Pemilik */}
                      {(row.phone || row.phoneMasked) && (
                        <span
                          className="house-contact-badge"
                          style={{ margin: 0 }}
                          title="Kontak Warga / Penghuni"
                        >
                          <strong>Warga:</strong>{" "}
                          {row.phone ? (
                            <a
                              href={`https://wa.me/${row.phone.replace(/[^0-9]/g, "").replace(/^0/, "62")}`}
                              target="_blank"
                              rel="noreferrer"
                              className="wa-link"
                              title="Hubungi warga via WhatsApp"
                            >
                              <MessageCircle size={12} /> {row.phone}
                            </a>
                          ) : (
                            <span>
                              <Phone
                                size={11}
                                style={{
                                  display: "inline",
                                  verticalAlign: "middle",
                                  marginRight: "2px",
                                }}
                              />
                              {row.phoneMasked}
                            </span>
                          )}
                        </span>
                      )}
                      {/* Rumah Belum Dihuni tapi ada Kontak Pemilik */}
                      {row.occupancyStatus === "VACANT" && row.ownerPhone && (
                        <span
                          className="house-owner-badge"
                          style={{ margin: 0 }}
                          title="Kontak Pemilik"
                        >
                          <strong>Pemilik:</strong>{" "}
                          <a
                            href={`https://wa.me/${row.ownerPhone.replace(/[^0-9]/g, "").replace(/^0/, "62")}`}
                            target="_blank"
                            rel="noreferrer"
                            className="wa-link"
                          >
                            <MessageCircle size={12} /> {row.ownerPhone}
                          </a>
                        </span>
                      )}
                    </>
                  )}
                </div>

                {!compact && row.claimCode && (
                  <span
                    className="house-claim-badge"
                    style={{ marginTop: "4px" }}
                  >
                    Kode klaim: <b>{row.claimCode}</b>
                  </span>
                )}
                {!row.isActive && (
                  <span className="house-inactive-label">Rumah nonaktif</span>
                )}
              </div>
              <div className="arrears-count">
                {row.outstandingBillCount}
                <small> tagihan</small>
              </div>
              <strong
                className={
                  BigInt(row.outstandingAmount) > 0n
                    ? "amount-warn"
                    : "amount-ok"
                }
              >
                {formatCurrency(row.outstandingAmount)}
              </strong>
              {(canUpdate || canDelete || canResetWargaPasswords) && (
                <div className="arrears-actions">
                  {canResetWargaPasswords &&
                    row.hasAccount &&
                    row.isActive &&
                    row.wargaId && (
                      <Button
                        type="button"
                        variant="secondary"
                        className="button-small"
                        onClick={() => void resetOwnerPassword(row)}
                        aria-label={`Reset password akun warga ${row.houseCode}`}
                        disabled={updatingHouseId !== null}
                        title="Atur password sementara untuk akun warga pemilik"
                      >
                        <KeyRound size={14} /> Reset password
                      </Button>
                    )}
                  {canUpdate && row.isActive && (
                    <Button
                      type="button"
                      variant="secondary"
                      className="button-small"
                      onClick={() => {
                        setVerifyingHouse(row);
                        verifyDocsDialog.current?.showModal();
                      }}
                      aria-label={`Verifikasi berkas KTP & KK ${row.houseCode}`}
                      disabled={updatingHouseId !== null}
                      title="Verifikasi penyerahan berkas administrasi kependudukan (KTP & KK)"
                    >
                      <FileCheck size={14} /> Berkas
                    </Button>
                  )}
                  {canManageTenants &&
                    row.isActive &&
                    row.occupancyStatus === "RENTED" && (
                      <Button
                        type="button"
                        variant="secondary"
                        className="button-small"
                        onClick={() => setManagingTenantsHouse(row)}
                        aria-label={`Kelola akun penyewa rumah ${row.houseCode}`}
                        disabled={updatingHouseId !== null}
                      >
                        <UsersRound size={14} /> Akun penyewa
                      </Button>
                    )}
                  {row.claimCode && (
                    <Button
                      type="button"
                      variant="secondary"
                      className="button-small"
                      onClick={() => void copyPureClaimCode(row)}
                      aria-label={`Salin kode klaim ${row.houseCode}`}
                      disabled={updatingHouseId !== null}
                    >
                      <Copy size={14} /> Salin kode
                    </Button>
                  )}
                  {canUpdate && row.isActive && (
                    <Button
                      type="button"
                      variant="ghost"
                      className="button-small"
                      onClick={() => void regenerateClaimCode(row)}
                      aria-label={`Buat kode klaim rumah ${row.houseCode}`}
                      disabled={updatingHouseId !== null}
                    >
                      <KeyRound size={14} />{" "}
                      {row.claimCode ? "Acak kode" : "Reset kode"}
                    </Button>
                  )}
                  {canUpdate && (
                    <Button
                      type="button"
                      variant="secondary"
                      className="button-small"
                      onClick={() => openHouseForm(row)}
                      aria-label={`Ubah data rumah ${row.houseCode}`}
                      disabled={updatingHouseId !== null}
                    >
                      <Pencil size={14} /> Ubah
                    </Button>
                  )}
                  {row.isActive && canDelete && (
                    <Button
                      type="button"
                      variant="ghost"
                      className="button-small"
                      onClick={() => void setHouseActive(row, false)}
                      aria-label={`Nonaktifkan rumah ${row.houseCode}`}
                      disabled={updatingHouseId !== null}
                    >
                      <Power size={14} /> Nonaktifkan
                    </Button>
                  )}
                  {!row.isActive && canUpdate && (
                    <Button
                      type="button"
                      variant="secondary"
                      className="button-small"
                      onClick={() => void setHouseActive(row, true)}
                      aria-label={`Aktifkan rumah ${row.houseCode}`}
                      disabled={updatingHouseId !== null}
                    >
                      <Power size={14} /> Aktifkan
                    </Button>
                  )}
                  {canDelete && (
                    <Button
                      type="button"
                      variant="danger"
                      className="button-small"
                      onClick={() => {
                        setDeletingHouse(row);
                        deleteWargaDialog.current?.showModal();
                      }}
                      aria-label={`Hapus warga ${row.houseCode}`}
                      disabled={updatingHouseId !== null}
                      title="Hapus data warga penghuni atau hapus beserta rumah"
                    >
                      <Trash2 size={14} /> Hapus warga
                    </Button>
                  )}
                </div>
              )}
            </div>
          ))}
          {compact && rows.length > visibleRows.length && (
            <p className="more-note">
              Menampilkan {visibleRows.length} dari {rows.length} rumah.
            </p>
          )}
        </div>
      )}
      <dialog
        className="rbac-modal"
        ref={houseDialog}
        aria-labelledby="house-form-title"
      >
        <div className="rbac-modal-head">
          <div>
            <h2 id="house-form-title">
              {editingHouse ? "Ubah data rumah" : "Tambah rumah"}
            </h2>
            <p>Kode rumah dibuat otomatis dari blok dan nomor rumah.</p>
          </div>
          <button
            className="rbac-modal-close"
            type="button"
            aria-label="Tutup form rumah"
            onClick={() => houseDialog.current?.close()}
          >
            <X size={18} />
          </button>
        </div>
        <HouseRecordForm
          key={formKey}
          house={editingHouse}
          onSaved={async (message) => {
            houseDialog.current?.close();
            setActionSuccess(message);
            setActionError(null);
            await resource.reload();
          }}
          onCancel={() => houseDialog.current?.close()}
        />
      </dialog>
      <dialog
        className="rbac-modal"
        ref={verifyDocsDialog}
        aria-labelledby="verify-docs-title"
      >
        <div className="rbac-modal-head">
          <div>
            <h2 id="verify-docs-title">Administrasi Berkas KTP & KK</h2>
            <p>
              Tinjau berkas digital atau catat penyerahan fisik per dokumen dan
              per akun warga.
            </p>
          </div>
          <button
            className="rbac-modal-close"
            type="button"
            aria-label="Tutup form verifikasi berkas"
            onClick={() => {
              verifyDocsDialog.current?.close();
              setVerifyingHouse(null);
            }}
          >
            <X size={18} />
          </button>
        </div>
        {verifyingHouse && (
          <VerifyDocsForm
            key={verifyingHouse.houseId}
            house={verifyingHouse}
            canReviewDigitalDocs={
              user?.role === "SEKRETARIS" || user?.role === "ADMIN"
            }
            onResidentDocumentReviewed={async () => {
              await Promise.all([
                refreshPendingDocuments(),
                resource.reload(),
              ]);
            }}
            onCancel={() => {
              verifyDocsDialog.current?.close();
              setVerifyingHouse(null);
            }}
          />
        )}
      </dialog>
      {managingTenantsHouse && (
        <TenantAccountsDialog
          key={managingTenantsHouse.houseId}
          house={managingTenantsHouse}
          onClose={() => setManagingTenantsHouse(null)}
        />
      )}
      <dialog
        className="rbac-modal"
        ref={deleteWargaDialog}
        aria-labelledby="delete-warga-title"
      >
        <div className="rbac-modal-head">
          <div>
            <h2 id="delete-warga-title">Hapus Data Warga</h2>
            <p>
              Pilih apakah hanya mengosongkan penghuni rumah atau menghapus
              beserta nomor rumah.
            </p>
          </div>
          <button
            className="rbac-modal-close"
            type="button"
            aria-label="Tutup konfirmasi hapus warga"
            onClick={() => {
              deleteWargaDialog.current?.close();
              setDeletingHouse(null);
            }}
          >
            <X size={18} />
          </button>
        </div>
        {deletingHouse && (
          <DeleteWargaForm
            key={deletingHouse.houseId}
            house={deletingHouse}
            onDeleted={async (message) => {
              deleteWargaDialog.current?.close();
              setDeletingHouse(null);
              setActionSuccess(message);
              setActionError(null);
              await resource.reload();
            }}
            onCancel={() => {
              deleteWargaDialog.current?.close();
              setDeletingHouse(null);
            }}
          />
        )}
      </dialog>
    </Card>
  );
}

function TenantAccountsDialog({
  house,
  onClose,
}: {
  house: HouseArrears;
  onClose: () => void;
}) {
  const { user } = useAuth();
  const dialogRef = useRef<HTMLDialogElement>(null);
  const [tenants, setTenants] = useState<TenantAccount[]>([]);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [updatingTenantId, setUpdatingTenantId] = useState<string | null>(null);
  const [username, setUsername] = useState("");
  const [fullName, setFullName] = useState("");
  const [password, setPassword] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [success, setSuccess] = useState<string | null>(null);
  const canResetWargaPasswords = Boolean(
    user?.menus.find((menu) => menu.key === "user_password_reset")?.canCreate,
  );
  const path = `/api/sekretaris/houses/${house.houseId}/tenants`;

  async function reloadTenants() {
    setLoading(true);
    setError(null);
    try {
      setTenants(await api<TenantAccount[]>(path));
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Daftar akun penyewa gagal dimuat.",
      );
    } finally {
      setLoading(false);
    }
  }

  useEffect(() => {
    let active = true;
    const dialog = dialogRef.current;
    dialog?.showModal();
    void api<TenantAccount[]>(path)
      .then((accounts) => {
        if (active) setTenants(accounts);
      })
      .catch((reason: unknown) => {
        if (active)
          setError(
            reason instanceof Error
              ? reason.message
              : "Daftar akun penyewa gagal dimuat.",
          );
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
      dialog?.close();
    };
  }, [path]);

  async function createTenant(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setSaving(true);
    setError(null);
    setSuccess(null);
    try {
      const result = await api<{ message: string }>(path, {
        method: "POST",
        body: jsonBody({
          action: "create",
          username: username.trim(),
          fullName: fullName.trim(),
          password,
        }),
      });
      setUsername("");
      setFullName("");
      setPassword("");
      setSuccess(result.message);
      await reloadTenants();
    } catch (reason) {
      setError(
        reason instanceof Error ? reason.message : "Akun penyewa gagal dibuat.",
      );
    } finally {
      setSaving(false);
    }
  }

  async function setTenantActive(tenant: TenantAccount, isActive: boolean) {
    const verb = isActive ? "aktifkan" : "nonaktifkan";
    const confirmation = isActive
      ? `Aktifkan kembali akun ${tenant.username}? Pastikan akun ini masih milik penyewa yang sama.`
      : `Nonaktifkan akun ${tenant.username}? Riwayat pembayaran tetap tersimpan.`;
    if (!window.confirm(confirmation)) {
      return;
    }
    setUpdatingTenantId(tenant.id);
    setError(null);
    setSuccess(null);
    try {
      const result = await api<{ message: string }>(path, {
        method: "POST",
        body: jsonBody({ action: "set-active", userId: tenant.id, isActive }),
      });
      setSuccess(result.message);
      await reloadTenants();
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : `Gagal ${verb} akun penyewa.`,
      );
    } finally {
      setUpdatingTenantId(null);
    }
  }

  async function resetTenantPassword(tenant: TenantAccount) {
    if (
      !window.confirm(
        `Reset password akun penyewa ${tenant.fullName}? Password sementara harus disampaikan secara pribadi.`,
      )
    ) {
      return;
    }
    setUpdatingTenantId(tenant.id);
    setError(null);
    setSuccess(null);
    try {
      const result = await api<{ temporaryPassword: string }>(
        `/api/sekretaris/users/${tenant.id}/reset-password`,
        { method: "POST" },
      );
      setSuccess(
        `Password akun ${tenant.username} berhasil direset. Password sementara: ${result.temporaryPassword}. Sampaikan secara pribadi dan minta warga menggantinya saat masuk.`,
      );
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : `Password akun ${tenant.username} gagal direset.`,
      );
    } finally {
      setUpdatingTenantId(null);
    }
  }

  return (
    <dialog
      className="rbac-modal"
      ref={dialogRef}
      aria-labelledby="tenant-accounts-title"
      onCancel={(event) => {
        event.preventDefault();
        onClose();
      }}
    >
      <div className="rbac-modal-head">
        <div>
          <h2 id="tenant-accounts-title">Akun penyewa · {house.houseCode}</h2>
          <p>
            Akun penyewa melihat tagihan dan layanan rumah. Data pemilik dan
            dokumen pemilik tetap terlindungi.
          </p>
        </div>
        <button
          className="rbac-modal-close"
          type="button"
          aria-label="Tutup pengelolaan akun penyewa"
          onClick={onClose}
          disabled={saving || updatingTenantId !== null}
        >
          <X size={18} />
        </button>
      </div>

      <div className="rbac-create-form">
        {error && <Notice>{error}</Notice>}
        {success && <Notice variant="success">{success}</Notice>}

        <h3>Akun pada rumah ini</h3>
        {loading ? (
          <LoadingState label="Memuat akun penyewa..." />
        ) : tenants.length ? (
          <div className="workspace-stack">
            {tenants.map((tenant) => (
              <div className="arrears-row" key={tenant.id}>
                <div className="arrears-house">
                  <strong>{tenant.fullName}</strong>
                  <span>
                    Username: {tenant.username} ·{" "}
                    {tenant.isActive ? "Aktif" : "Nonaktif"}
                  </span>
                </div>
                <Button
                  type="button"
                  variant={tenant.isActive ? "ghost" : "secondary"}
                  className="button-small"
                  disabled={updatingTenantId !== null}
                  onClick={() => void setTenantActive(tenant, !tenant.isActive)}
                >
                  <Power size={14} />{" "}
                  {tenant.isActive ? "Nonaktifkan" : "Aktifkan"}
                </Button>
                {canResetWargaPasswords && tenant.isActive && (
                  <Button
                    type="button"
                    variant="secondary"
                    className="button-small"
                    disabled={updatingTenantId !== null}
                    onClick={() => void resetTenantPassword(tenant)}
                  >
                    <KeyRound size={14} /> Reset password
                  </Button>
                )}
              </div>
            ))}
          </div>
        ) : (
          <EmptyState
            title="Belum ada akun penyewa"
            description="Buat akun jika penyewa perlu mengakses layanan warga."
          />
        )}

        <h3>Tambah akun penyewa</h3>
        <form
          className="rbac-create-grid"
          onSubmit={(event) => void createTenant(event)}
        >
          <label className="field">
            <span>Nama lengkap</span>
            <input
              autoComplete="name"
              maxLength={120}
              required
              value={fullName}
              onChange={(event) => setFullName(event.target.value)}
              disabled={saving}
            />
          </label>
          <label className="field">
            <span>Username login</span>
            <input
              autoComplete="username"
              maxLength={30}
              pattern="[A-Za-z0-9._-]{1,30}"
              required
              value={username}
              onChange={(event) => setUsername(event.target.value)}
              disabled={saving}
            />
          </label>
          <label className="field field-wide">
            <span>
              Password awal <small>(minimal 6 karakter)</small>
            </span>
            <input
              autoComplete="new-password"
              minLength={6}
              maxLength={72}
              required
              type="password"
              value={password}
              onChange={(event) => setPassword(event.target.value)}
              disabled={saving}
            />
          </label>
          <div className="form-actions field-wide">
            <Button className="button-small" type="submit" disabled={saving}>
              {saving ? "Membuat akun..." : "Buat akun penyewa"}
            </Button>
          </div>
        </form>
      </div>
    </dialog>
  );
}

function HouseRecordForm({
  house,
  onSaved,
  onCancel,
}: {
  house: HouseArrears | null;
  onSaved: (message: string) => Promise<void>;
  onCancel: () => void;
}) {
  const [blockCode, setBlockCode] = useState(house?.blockCode ?? "");
  const [houseNumber, setHouseNumber] = useState(house?.houseNumber ?? "");
  const [headName, setHeadName] = useState(house?.headName ?? "");
  const [occupancyStatus, setOccupancyStatus] = useState<HouseOccupancyStatus>(
    house?.occupancyStatus ?? "OWNER_OCCUPIED",
  );
  const [ownerPhone, setOwnerPhone] = useState(house?.ownerPhone ?? "");
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const previewHouseCode = `${blockCode.trim().toUpperCase()}-${houseNumber.trim().toUpperCase()}`;

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError(null);
    setSubmitting(true);
    try {
      await api("/api/sekretaris/houses", {
        method: "POST",
        body: jsonBody({
          houseId: house?.houseId ?? null,
          blockCode,
          houseNumber,
          headName,
          occupancyStatus,
          ownerPhone:
            occupancyStatus === "RENTED" ? ownerPhone.trim() || null : null,
        }),
      });
      await onSaved(
        `Data rumah ${previewHouseCode} berhasil ${house ? "diperbarui" : "ditambahkan"}.`,
      );
    } catch (reason) {
      setError(
        reason instanceof Error ? reason.message : "Data rumah gagal disimpan.",
      );
    } finally {
      setSubmitting(false);
    }
  }

  return (
    <form className="rbac-create-form" onSubmit={(event) => void submit(event)}>
      {error && <Notice>{error}</Notice>}
      <div className="rbac-create-grid">
        <label className="field">
          <span>Kode blok</span>
          <input
            autoComplete="off"
            maxLength={10}
            pattern="[A-Za-z0-9]{1,10}"
            required
            value={blockCode}
            onChange={(event) => setBlockCode(event.target.value)}
          />
        </label>
        <label className="field">
          <span>Nomor rumah</span>
          <input
            autoComplete="off"
            maxLength={20}
            pattern="[A-Za-z0-9][A-Za-z0-9/-]{0,19}"
            required
            value={houseNumber}
            onChange={(event) => setHouseNumber(event.target.value)}
          />
        </label>
        <label className="field field-wide">
          <span>
            Nama kepala warga{" "}
            <small>(opsional — diisi warga saat aktivasi)</small>
          </span>
          <input
            autoComplete="name"
            maxLength={120}
            placeholder="Kosongkan jika belum diketahui"
            value={headName}
            onChange={(event) => setHeadName(event.target.value)}
          />
          <small>Preview kode rumah & username login: {previewHouseCode}</small>
        </label>
        <label className="field field-wide">
          <span>Status hunian</span>
          <select
            required
            value={occupancyStatus}
            onChange={(event) =>
              setOccupancyStatus(event.target.value as HouseOccupancyStatus)
            }
          >
            <option value="OWNER_OCCUPIED">Dihuni pemilik</option>
            <option value="RENTED">Dikontrakan</option>
            <option value="VACANT">Belum dihuni</option>
          </select>
        </label>
        {occupancyStatus === "RENTED" && (
          <label className="field field-wide">
            <span>
              Nomor Telepon / WhatsApp Pemilik Rumah{" "}
              <small>(opsional — diisi pemilik/penghuni)</small>
            </span>
            <input
              type="tel"
              maxLength={30}
              placeholder="Contoh: 0812-3456-7890 (bisa dikosongkan pengurus)"
              value={ownerPhone}
              onChange={(event) => setOwnerPhone(event.target.value)}
            />
            <small>
              Pengurus dapat mengosongkan ini jika belum diketahui; pemilik
              rumah atau warga yang mengontrak dapat melengkapinya melalui menu
              profil akun.
            </small>
          </label>
        )}
      </div>
      <div className="form-actions">
        <Button className="button-small" type="submit" disabled={submitting}>
          {submitting
            ? "Menyimpan..."
            : house
              ? "Simpan perubahan"
              : "Tambah rumah"}
        </Button>
        <Button
          className="button-small"
          type="button"
          variant="secondary"
          onClick={onCancel}
          disabled={submitting}
        >
          Batal
        </Button>
      </div>
    </form>
  );
}

function VerifyDocsForm({
  house,
  canReviewDigitalDocs,
  onResidentDocumentReviewed,
  onCancel,
}: {
  house: HouseArrears;
  canReviewDigitalDocs: boolean;
  onResidentDocumentReviewed?: () => Promise<void>;
  onCancel: () => void;
}) {
  return (
    <div className="rbac-create-form">
      <div
        style={{
          marginBottom: "14px",
          padding: "10px 12px",
          background: "#f8faf9",
          borderRadius: "8px",
          border: "1px solid #e2e8e4",
        }}
      >
        <div style={{ fontWeight: 600, fontSize: "14px", color: "#163326" }}>
          {house.houseCode} · {house.headName}
        </div>
        <div style={{ fontSize: "12px", color: "#687e72", marginTop: "2px" }}>
          Blok {house.blockCode} No. {house.houseNumber} ·{" "}
          {house.occupancyStatus === "RENTED"
            ? "Dikontrakan"
            : house.occupancyStatus === "VACANT"
              ? "Belum dihuni"
              : "Dihuni pemilik"}
        </div>

        {/* Informasi Kontak Telepon (Pemilik & Pengontrak) */}
        <div
          style={{
            marginTop: "8px",
            paddingTop: "8px",
            borderTop: "1px dashed #ccd8d1",
            display: "flex",
            flexDirection: "column",
            gap: "4px",
            fontSize: "12px",
          }}
        >
          {house.occupancyStatus === "RENTED" ? (
            <>
              <div>
                <strong style={{ color: "#163326" }}>No. HP Pemilik:</strong>{" "}
                {house.ownerPhone ? (
                  <a
                    href={`https://wa.me/${house.ownerPhone.replace(/[^0-9]/g, "").replace(/^0/, "62")}`}
                    target="_blank"
                    rel="noreferrer"
                    className="wa-link"
                    style={{ fontWeight: 500 }}
                  >
                    <MessageCircle
                      size={12}
                      style={{
                        display: "inline",
                        verticalAlign: "middle",
                        marginRight: "2px",
                      }}
                    />
                    {house.ownerPhone}
                  </a>
                ) : (
                  <span style={{ color: "#b45309" }}>Belum diisi</span>
                )}
              </div>
              <div>
                <strong style={{ color: "#163326" }}>No. HP Pengontrak:</strong>{" "}
                {house.phone ? (
                  <a
                    href={`https://wa.me/${house.phone.replace(/[^0-9]/g, "").replace(/^0/, "62")}`}
                    target="_blank"
                    rel="noreferrer"
                    className="wa-link"
                    style={{ fontWeight: 500 }}
                  >
                    <MessageCircle
                      size={12}
                      style={{
                        display: "inline",
                        verticalAlign: "middle",
                        marginRight: "2px",
                      }}
                    />
                    {house.phone}
                  </a>
                ) : house.phoneMasked ? (
                  <span>{house.phoneMasked}</span>
                ) : (
                  <span style={{ color: "#83958b" }}>Belum diisi</span>
                )}
              </div>
            </>
          ) : (
            <div>
              <strong style={{ color: "#163326" }}>No. HP Warga:</strong>{" "}
              {house.phone ? (
                <a
                  href={`https://wa.me/${house.phone.replace(/[^0-9]/g, "").replace(/^0/, "62")}`}
                  target="_blank"
                  rel="noreferrer"
                  className="wa-link"
                  style={{ fontWeight: 500 }}
                >
                  <MessageCircle
                    size={12}
                    style={{
                      display: "inline",
                      verticalAlign: "middle",
                      marginRight: "2px",
                    }}
                  />
                  {house.phone}
                </a>
              ) : house.phoneMasked ? (
                <span>{house.phoneMasked}</span>
              ) : (
                <span style={{ color: "#83958b" }}>Belum diisi</span>
              )}
            </div>
          )}
        </div>
      </div>

      {canReviewDigitalDocs && (
        <HouseResidentDocuments
          houseId={house.houseId}
          onDocumentChanged={onResidentDocumentReviewed}
        />
      )}

      {house.occupancyStatus === "RENTED" && (
        <div
          style={{
            marginBottom: "14px",
            padding: "10px 12px",
            background: "#eff6ff",
            borderRadius: "8px",
            border: "1px solid #bfdbfe",
            fontSize: "12px",
            color: "#1e3a8a",
          }}
        >
          <strong>ℹ️ Catatan Rumah Dikontrakan:</strong>
          <div style={{ marginTop: "2px" }}>
            Untuk setiap KTP dan KK, pilih salah satu cara penyerahan: digital
            atau fisik. Data pemilik dan penyewa dicatat secara terpisah.
          </div>
        </div>
      )}

      <div className="form-actions">
        <Button
          className="button-small"
          type="button"
          variant="secondary"
          onClick={onCancel}
        >
          Tutup
        </Button>
      </div>
    </div>
  );
}

function HouseResidentDocuments({
  houseId,
  onDocumentChanged,
}: {
  houseId: number;
  onDocumentChanged?: () => Promise<void>;
}) {
  const documentsResource = useResource<HouseResidentDocumentStatus[]>(
    `/api/sekretaris/houses/${houseId}/documents`,
  );
  async function refreshDocuments() {
    await documentsResource.reload();
    await onDocumentChanged?.();
  }

  return (
    <section
      style={{
        marginBottom: "16px",
        padding: "12px",
        border: "1px solid #dce5df",
        borderRadius: "10px",
      }}
    >
      <h3 style={{ margin: "0 0 8px", fontSize: "14px", color: "#163326" }}>
        Status penyerahan KTP & KK
      </h3>
      {documentsResource.error && <Notice>{documentsResource.error}</Notice>}
      {documentsResource.loading && !documentsResource.data ? (
        <LoadingState label="Memuat dokumen..." />
      ) : !documentsResource.data?.length ? (
        <p style={{ margin: 0, fontSize: "12px", color: "#687e72" }}>
          Belum ada data warga atau akun aktif pada rumah ini.
        </p>
      ) : (
        <div style={{ display: "flex", flexDirection: "column", gap: "10px" }}>
          {documentsResource.data.map((document) => (
            <HouseResidentDocumentRow
              key={`${document.userId ?? document.wargaId}-${document.documentType}`}
              document={document}
              onUpdated={refreshDocuments}
            />
          ))}
        </div>
      )}
    </section>
  );
}

function HouseResidentDocumentRow({
  document,
  onUpdated,
}: {
  document: HouseResidentDocumentStatus;
  onUpdated: () => Promise<void>;
}) {
  const previewDialog = useRef<HTMLDialogElement>(null);
  const [previewUrl, setPreviewUrl] = useState<string | null>(null);
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function showPreview() {
    setError(null);
    if (!document.objectPath) {
      setError("Lokasi dokumen digital tidak tersedia.");
      return;
    }
    try {
      setPreviewUrl(await getResidentDocumentSignedUrl(document.objectPath));
      previewDialog.current?.showModal();
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Dokumen tidak dapat dibuka.",
      );
    }
  }

  async function review(status: "VERIFIED" | "REJECTED") {
    if (document.id === null || document.submissionMethod !== "DIGITAL") {
      setError("Hanya dokumen digital yang dapat ditinjau.");
      return;
    }
    if (status === "REJECTED" && !note.trim()) {
      setError("Tambahkan catatan perbaikan sebelum menolak dokumen.");
      return;
    }
    setBusy(true);
    setError(null);
    try {
      await api(`/api/sekretaris/resident-documents/${document.id}/review`, {
        method: "POST",
        body: jsonBody({ status, note: note.trim() || null }),
      });
      setNote("");
      await onUpdated();
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Status dokumen gagal diperbarui.",
      );
    } finally {
      setBusy(false);
    }
  }

  async function setPhysicalReceipt(received: boolean) {
    setBusy(true);
    setError(null);
    try {
      await api("/api/sekretaris/resident-documents/physical", {
        method: "POST",
        body: jsonBody({
          documentType: document.documentType,
          userId: document.userId,
          wargaId: document.wargaId,
          houseId: document.houseId,
          received,
        }),
      });
      await onUpdated();
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Status penyerahan fisik gagal diperbarui.",
      );
    } finally {
      setBusy(false);
    }
  }

  const statusLabel =
    document.submissionMethod === "PHYSICAL"
      ? "Diserahkan secara fisik"
      : document.status === "VERIFIED"
        ? "Terverifikasi digital"
        : document.status === "REJECTED"
          ? "Perlu diperbaiki"
          : document.submissionMethod === "DIGITAL"
            ? "Menunggu pemeriksaan digital"
            : "Belum diserahkan";
  const statusColor =
    document.submissionMethod === "PHYSICAL" || document.status === "VERIFIED"
      ? "#15803d"
      : document.status === "REJECTED"
        ? "#b91c1c"
        : document.submissionMethod === "DIGITAL"
          ? "#b45309"
          : "#687e72";

  return (
    <article
      style={{
        padding: "10px",
        border: "1px solid #e2e8e4",
        borderRadius: "8px",
        background: "#fff",
      }}
    >
      <div
        style={{
          display: "flex",
          flexWrap: "wrap",
          justifyContent: "space-between",
          gap: "8px",
          alignItems: "center",
        }}
      >
        <div>
          <strong
            style={{ display: "block", color: "#163326", fontSize: "13px" }}
          >
            {document.residentName} ·{" "}
            {document.residentType === "TENANT" ? "Penyewa" : "Pemilik"} ·{" "}
            {document.documentType}
          </strong>
          <small style={{ color: statusColor }}>
            {statusLabel}
            {document.uploadedAt
              ? ` · Diperbarui ${formatDate(document.uploadedAt)}`
              : ""}
          </small>
        </div>
        {document.submissionMethod === "DIGITAL" && document.objectPath && (
          <Button
            type="button"
            variant="secondary"
            className="button-small"
            onClick={() => void showPreview()}
          >
            <Eye size={14} /> Lihat dokumen
          </Button>
        )}
      </div>
      {document.reviewNote && (
        <p style={{ margin: "6px 0 0", color: "#687e72", fontSize: "12px" }}>
          Catatan: {document.reviewNote}
        </p>
      )}
      {error && <Notice>{error}</Notice>}
      <div
        style={{
          display: "flex",
          flexWrap: "wrap",
          gap: "8px",
          marginTop: "8px",
        }}
      >
        {document.submissionMethod === "DIGITAL" ? (
          <>
            <input
              type="text"
              value={note}
              onChange={(event) => setNote(event.target.value)}
              maxLength={500}
              placeholder="Catatan jika perlu perbaikan"
              aria-label={`Catatan tinjauan ${document.documentType} ${document.residentName}`}
              style={{
                flex: "1 1 200px",
                minWidth: 0,
                padding: "8px",
                border: "1px solid #d1ded7",
                borderRadius: "7px",
              }}
            />
            <Button
              type="button"
              className="button-small"
              onClick={() => void review("VERIFIED")}
              disabled={busy}
            >
              <Check size={14} /> Setujui
            </Button>
            <Button
              type="button"
              className="button-small"
              variant="danger"
              onClick={() => void review("REJECTED")}
              disabled={busy}
            >
              Perlu perbaikan
            </Button>
          </>
        ) : document.submissionMethod === "PHYSICAL" ? (
          <Button
            type="button"
            className="button-small"
            variant="secondary"
            onClick={() => void setPhysicalReceipt(false)}
            disabled={busy}
          >
            {busy ? "Memperbarui..." : "Batalkan catatan fisik"}
          </Button>
        ) : (
          <Button
            type="button"
            className="button-small"
            onClick={() => void setPhysicalReceipt(true)}
            disabled={busy}
          >
            {busy ? "Menyimpan..." : "Catat sudah diterima fisik"}
          </Button>
        )}
      </div>
      <dialog
        className="rbac-modal"
        ref={previewDialog}
        aria-label={`Pratinjau dokumen ${document.documentType}`}
      >
        <div className="rbac-modal-head">
          <div>
            <h2>
              {document.residentName} · {document.documentType}
            </h2>
            <p>Dokumen privat untuk verifikasi</p>
          </div>
          <button
            className="rbac-modal-close"
            type="button"
            aria-label="Tutup pratinjau dokumen"
            onClick={() => {
              previewDialog.current?.close();
              setPreviewUrl(null);
            }}
          >
            <X size={18} />
          </button>
        </div>
        {previewUrl && (
          <img
            src={previewUrl}
            alt={`${document.documentType} ${document.residentName}`}
            style={{
              display: "block",
              maxWidth: "100%",
              maxHeight: "70vh",
              objectFit: "contain",
              margin: "0 auto",
              borderRadius: "8px",
            }}
          />
        )}
      </dialog>
    </article>
  );
}

function DeleteWargaForm({
  house,
  onDeleted,
  onCancel,
}: {
  house: HouseArrears;
  onDeleted: (message: string) => Promise<void>;
  onCancel: () => void;
}) {
  const [deleteHouse, setDeleteHouse] = useState(false);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setError(null);
    setSubmitting(true);
    try {
      const response = await api<{ message: string }>(
        "/api/sekretaris/warga/delete",
        {
          method: "POST",
          body: jsonBody({
            houseId: house.houseId,
            deleteHouse,
          }),
        },
      );
      await onDeleted(response.message);
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Gagal menghapus data warga.",
      );
    } finally {
      setSubmitting(false);
    }
  }

  return (
    <form className="rbac-create-form" onSubmit={(event) => void submit(event)}>
      {error && <Notice>{error}</Notice>}

      <div
        style={{
          marginBottom: "14px",
          padding: "10px 12px",
          background: "#f8faf9",
          borderRadius: "8px",
          border: "1px solid #e2e8e4",
        }}
      >
        <div style={{ fontWeight: 600, fontSize: "14px", color: "#163326" }}>
          {house.houseCode} · {house.headName}
        </div>
        <div style={{ fontSize: "12px", color: "#687e72", marginTop: "2px" }}>
          Blok {house.blockCode} No. {house.houseNumber} ·{" "}
          {house.hasAccount ? "Akun Warga Aktif" : "Belum Aktif"}
        </div>
      </div>

      <div
        style={{
          display: "flex",
          flexDirection: "column",
          gap: "10px",
          marginBottom: "16px",
        }}
      >
        <label
          style={{
            display: "flex",
            alignItems: "flex-start",
            gap: "10px",
            cursor: "pointer",
            padding: "10px 12px",
            border: !deleteHouse ? "1.5px solid #1b4332" : "1px solid #d1ded7",
            borderRadius: "8px",
            background: !deleteHouse ? "#f0fdf4" : "#ffffff",
          }}
        >
          <input
            type="radio"
            name="deleteMode"
            checked={!deleteHouse}
            onChange={() => setDeleteHouse(false)}
            style={{
              marginTop: "3px",
              accentColor: "#1b4332",
              cursor: "pointer",
            }}
          />
          <div>
            <strong
              style={{ display: "block", fontSize: "13px", color: "#163326" }}
            >
              Hapus Data Warga &amp; Reset Aktivasi (Rumah Tetap Ada)
            </strong>
            <span style={{ fontSize: "12px", color: "#687e72" }}>
              Menghapus akun login warga, nomor telepon, dan status berkas
              KTP/KK. Nomor rumah <b>{house.houseCode}</b> tetap tersimpan
              (menjadi <i>Belum dihuni</i>) dan{" "}
              <b>otomatis dibuatkan kode klaim baru</b> agar bisa diaktivasi
              ulang.
            </span>
          </div>
        </label>

        <label
          style={{
            display: "flex",
            alignItems: "flex-start",
            gap: "10px",
            cursor: "pointer",
            padding: "10px 12px",
            border: deleteHouse ? "1.5px solid #dc2626" : "1px solid #d1ded7",
            borderRadius: "8px",
            background: deleteHouse ? "#fef2f2" : "#ffffff",
          }}
        >
          <input
            type="radio"
            name="deleteMode"
            checked={deleteHouse}
            onChange={() => setDeleteHouse(true)}
            style={{
              marginTop: "3px",
              accentColor: "#dc2626",
              cursor: "pointer",
            }}
          />
          <div>
            <strong
              style={{ display: "block", fontSize: "13px", color: "#991b1b" }}
            >
              Hapus Permanen Warga Beserta Nomor Rumah
            </strong>
            <span style={{ fontSize: "12px", color: "#7f1d1d" }}>
              Menghapus akun warga, jadwal ronda, tagihan yang belum dibayar,
              beserta nomor rumah <b>{house.houseCode}</b> dari daftar rumah
              (gunakan jika salah input nomor rumah).
            </span>
          </div>
        </label>
      </div>

      <div className="form-actions">
        <Button
          className="button-small"
          type="submit"
          variant="danger"
          disabled={submitting}
        >
          <Trash2 size={14} />{" "}
          {submitting
            ? "Menghapus..."
            : deleteHouse
              ? "Hapus Warga & Rumah"
              : "Hapus Data Warga"}
        </Button>
        <Button
          className="button-small"
          type="button"
          variant="secondary"
          onClick={onCancel}
          disabled={submitting}
        >
          Batal
        </Button>
      </div>
    </form>
  );
}

function VerificationPanel({ compact = false }: { compact?: boolean }) {
  const resource = useResource<Payment[]>("/api/ketua/verification-log");
  const rows = resource.data ?? [];
  const visibleRows = compact ? rows.slice(0, 5) : rows;
  return (
    <Card>
      <SectionTitle
        title="Log verifikasi"
        description="Riwayat keputusan bendahara atas pembayaran."
        action={<span className="tiny-count">{rows.length} catatan</span>}
      />
      {resource.error && <Notice>{resource.error}</Notice>}
      {resource.loading && !resource.data ? (
        <LoadingState />
      ) : !rows.length ? (
        <EmptyState
          title="Belum ada verifikasi"
          description="Aktivitas verifikasi akan tercatat di sini."
        />
      ) : (
        <div className="activity-list">
          {visibleRows.map((row) => (
            <article className="activity-row" key={row.id}>
              <span
                className={`activity-icon ${row.status === "APPROVED" ? "activity-approved" : "activity-rejected"}`}
              >
                {row.status === "APPROVED" ? (
                  <Check size={17} />
                ) : (
                  <X size={17} />
                )}
              </span>
              <div className="activity-main">
                <strong>
                  {row.houseCode ?? "Kas umum"} · {row.fundName}
                </strong>
                <span>
                  {row.verifierName ?? "Bendahara"} ·{" "}
                  {formatDate(row.verifiedAt)}
                </span>
                {row.rejectReason && (
                  <small className="reject-note">
                    Alasan: {row.rejectReason}
                  </small>
                )}
              </div>
              <div className="activity-amount">
                <strong>{formatCurrency(row.amountPaid)}</strong>
                <StatusBadge status={row.status} />
              </div>
            </article>
          ))}
          {compact && rows.length > visibleRows.length && (
            <p className="more-note">
              Menampilkan {visibleRows.length} dari {rows.length} catatan.
            </p>
          )}
        </div>
      )}
    </Card>
  );
}

const RONDA_DAYS: { key: RondaDayKey; label: string }[] = [
  { key: "SENIN", label: "Malam Senin" },
  { key: "SELASA", label: "Malam Selasa" },
  { key: "RABU", label: "Malam Rabu" },
  { key: "KAMIS", label: "Malam Kamis" },
  { key: "JUMAT", label: "Malam Jumat" },
  { key: "SABTU", label: "Malam Sabtu" },
  { key: "MINGGU", label: "Malam Minggu" },
];

function getTodayRondaDayKey(): RondaDayKey {
  // Pergantian jadwal ronda harian dimulai pukul 06:00 pagi:
  // - Pukul 00:00 - 05:59 dini hari masih menampilkan regu malam yang sedang bertugas
  // - Mulai pukul 06:00 pagi menampilkan regu ronda untuk nanti malam (contoh: Sabtu pagi sampai malam = Malam Minggu)
  const now = new Date();
  const targetDay = now.getHours() < 6 ? now.getDay() : (now.getDay() + 1) % 7;
  switch (targetDay) {
    case 1:
      return "SENIN";
    case 2:
      return "SELASA";
    case 3:
      return "RABU";
    case 4:
      return "KAMIS";
    case 5:
      return "JUMAT";
    case 6:
      return "SABTU";
    case 0:
      return "MINGGU";
    default:
      return "SENIN";
  }
}

export function ResidentDocumentsPanel({ profile }: { profile: WargaProfile }) {
  const documentsResource = useResource<ResidentDocument[]>(
    "/api/warga/documents",
  );
  const previewDialog = useRef<HTMLDialogElement>(null);
  const [uploadingType, setUploadingType] =
    useState<ResidentDocumentType | null>(null);
  const [previewUrl, setPreviewUrl] = useState<string | null>(null);
  const [previewTitle, setPreviewTitle] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [success, setSuccess] = useState<string | null>(null);

  async function handleUpload(
    documentType: ResidentDocumentType,
    event: ChangeEvent<HTMLInputElement>,
  ) {
    const file = event.currentTarget.files?.[0];
    event.currentTarget.value = "";
    if (!file) return;

    setUploadingType(documentType);
    setError(null);
    setSuccess(null);
    try {
      await uploadResidentDocument(file, documentType);
      setSuccess(
        `${documentType} berhasil diunggah dan menunggu pemeriksaan Sekretaris.`,
      );
      await documentsResource.reload();
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : `Gagal mengunggah ${documentType}.`,
      );
    } finally {
      setUploadingType(null);
    }
  }

  async function openPreview(document: ResidentDocument) {
    setError(null);
    if (!document.objectPath) {
      setError("Lokasi dokumen digital tidak tersedia.");
      return;
    }
    try {
      setPreviewUrl(await getResidentDocumentSignedUrl(document.objectPath));
      setPreviewTitle(
        document.documentType === "KTP"
          ? "Dokumen KTP"
          : "Dokumen Kartu Keluarga",
      );
      previewDialog.current?.showModal();
    } catch (reason) {
      setError(
        reason instanceof Error
          ? reason.message
          : "Dokumen tidak dapat dibuka.",
      );
    }
  }

  const documents = documentsResource.data ?? [];
  const documentTypes: ResidentDocumentType[] = ["KTP", "KK"];

  return (
    <Card>
      <SectionTitle
        title="Unggah dokumen KTP & KK"
        description="Untuk setiap dokumen, gunakan salah satu cara penyerahan: digital atau fisik. Berkas digital hanya dapat dilihat oleh akun Anda dan petugas berwenang."
      />
      {documentsResource.error && <Notice>{documentsResource.error}</Notice>}
      {error && <Notice>{error}</Notice>}
      {success && <Notice variant="success">{success}</Notice>}
      <Notice variant="info">
        Jika Sekretaris sudah mencatat KTP atau KK diserahkan secara fisik,
        dokumen tersebut tidak perlu diunggah secara digital. Format JPG, PNG,
        atau WebP dikompresi menjadi WebP, maksimal 300 KB per dokumen.
      </Notice>
      <div className="warga-doc-grid">
        {documentTypes.map((documentType) => {
          const document = documents.find(
            (item) => item.documentType === documentType,
          );
          const legacyVerified =
            documentType === "KTP"
              ? Boolean(profile.ktpVerified)
              : Boolean(profile.kkVerified);
          const status = document?.status;
          const isPhysical =
            document?.submissionMethod === "PHYSICAL" ||
            (!document && legacyVerified);
          const statusLabel =
            isPhysical
              ? "Sudah diserahkan secara fisik"
              : status === "VERIFIED"
              ? "Terverifikasi Sekretaris"
              : status === "REJECTED"
                ? "Perlu diperbaiki"
                : status === "PENDING"
                  ? "Menunggu pemeriksaan"
                  : legacyVerified
                    ? "Pernah diverifikasi secara manual"
                    : "Belum diunggah";
          const statusColor =
            isPhysical || status === "VERIFIED"
              ? "#15803d"
              : status === "REJECTED"
                ? "#b91c1c"
                : "#b45309";

          return (
            <div className="warga-doc-item" key={documentType}>
              <span className="warga-doc-icon">
                {status === "VERIFIED" || (!status && legacyVerified) ? (
                  <FileCheck2 size={20} />
                ) : (
                  <FileText size={20} />
                )}
              </span>
              <div className="warga-doc-info" style={{ minWidth: 0 }}>
                <strong>
                  {documentType === "KTP"
                    ? "KTP (Kartu Tanda Penduduk)"
                    : "Kartu Keluarga (KK)"}
                </strong>
                <span style={{ color: statusColor }}>{statusLabel}</span>
                {document?.reviewNote && <small>{document.reviewNote}</small>}
                {document && (
                  <small>
                    {document.submissionMethod === "PHYSICAL"
                      ? "Diterima"
                      : "Diunggah"}{" "}
                    {formatDate(document.uploadedAt)}
                  </small>
                )}
                {isPhysical ? (
                  <small style={{ display: "block", marginTop: "8px" }}>
                    Sekretaris telah mencatat penerimaan fisik. Unggahan digital
                    untuk dokumen ini tidak diperlukan.
                  </small>
                ) : (
                  <div
                    style={{
                      display: "flex",
                      flexWrap: "wrap",
                      gap: "8px",
                      marginTop: "8px",
                    }}
                  >
                    <label
                      className="button button-secondary button-small"
                      style={{ cursor: "pointer" }}
                    >
                      <Upload size={14} />{" "}
                      {document
                        ? "Ganti berkas digital"
                        : "Pilih berkas digital"}
                      <input
                        type="file"
                        accept="image/jpeg,image/png,image/webp"
                        aria-label={`Unggah dokumen ${documentType}`}
                        disabled={uploadingType !== null}
                        onChange={(event) =>
                          void handleUpload(documentType, event)
                        }
                        style={{ display: "none" }}
                      />
                    </label>
                    {document?.submissionMethod === "DIGITAL" &&
                      document.objectPath && (
                        <Button
                          type="button"
                          className="button-small"
                          variant="ghost"
                          onClick={() => void openPreview(document)}
                        >
                          <Eye size={14} /> Lihat berkas
                        </Button>
                      )}
                    {uploadingType === documentType && (
                      <small>Memproses unggahan...</small>
                    )}
                  </div>
                )}
              </div>
            </div>
          );
        })}
      </div>
      {profile.residentType === "TENANT" && (
        <p style={{ fontSize: "12px", color: "#687e72", margin: "12px 0 0" }}>
          Dokumen ini hanya untuk akun penyewa Anda; dokumen pemilik rumah tidak
          dapat dilihat dari akun ini.
        </p>
      )}
      <dialog
        className="rbac-modal"
        ref={previewDialog}
        aria-labelledby="resident-document-preview-title"
      >
        <div className="rbac-modal-head">
          <div>
            <h2 id="resident-document-preview-title">{previewTitle}</h2>
            <p>Dokumen privat Anda</p>
          </div>
          <button
            className="rbac-modal-close"
            type="button"
            aria-label="Tutup pratinjau dokumen"
            onClick={() => {
              previewDialog.current?.close();
              setPreviewUrl(null);
            }}
          >
            <X size={18} />
          </button>
        </div>
        {previewUrl && (
          <img
            src={previewUrl}
            alt={previewTitle}
            style={{
              display: "block",
              maxWidth: "100%",
              maxHeight: "70vh",
              objectFit: "contain",
              margin: "0 auto",
              borderRadius: "8px",
            }}
          />
        )}
      </dialog>
    </Card>
  );
}

export function WargaRondaInfoCard() {
  const { user } = useAuth();
  const profileResource = useResource<WargaProfile>("/api/warga/profile");
  if (profileResource.loading && !profileResource.data) return null;
  if (profileResource.error) return <Notice>{profileResource.error}</Notice>;
  if (!profileResource.data)
    return <Notice>Profil warga tidak tersedia.</Notice>;
  const houseCode = profileResource.data.houseCode.trim().toUpperCase();
  const blockCode = profileResource.data.blockCode.trim().toUpperCase();
  if (houseCode.startsWith("B") || blockCode.startsWith("B")) return null;

  return <WargaRondaScheduleCard myHouseId={user?.houseId ?? null} />;
}

function WargaRondaScheduleCard({ myHouseId }: { myHouseId: number | null }) {
  const resource = useResource<RondaSchedule[]>("/api/ronda/schedules");
  const schedules = resource.data ?? [];

  const mySchedules = schedules.filter((s) => s.houseId === myHouseId);
  const todayKey = getTodayRondaDayKey();
  const todaySchedules = schedules.filter((s) => s.dayKey === todayKey);

  return (
    <Card>
      <SectionTitle
        title="Jadwal Ronda Warga"
        description="Informasi jadwal giliran pos keamanan lingkungan RT / Blok."
      />
      {resource.error && <Notice>{resource.error}</Notice>}
      {resource.loading && !resource.data ? (
        <LoadingState label="Memuat jadwal ronda..." />
      ) : (
        <div style={{ display: "flex", flexDirection: "column", gap: "14px" }}>
          {mySchedules.length > 0 ? (
            <div className="warga-ronda-banner">
              <span className="warga-ronda-icon">
                <Shield size={24} />
              </span>
              <div className="warga-ronda-text">
                <strong>
                  Jadwal Ronda Rumah Anda:{" "}
                  {mySchedules.map((s) => s.dayLabel).join(", ")}
                </strong>
                <span>
                  {mySchedules
                    .map((s) =>
                      s.notes ? `${s.dayLabel} (${s.notes})` : s.dayLabel,
                    )
                    .join(" · ")}
                </span>
              </div>
            </div>
          ) : (
            <div className="warga-ronda-banner no-schedule">
              <span
                className="warga-ronda-icon"
                style={{ background: "#edf4ef", color: "#275240" }}
              >
                <CalendarCheck size={22} />
              </span>
              <div className="warga-ronda-text">
                <strong>Rumah Anda belum terjadwal ronda</strong>
                <span>
                  Sekretaris RT belum menetapkan giliran ronda untuk rumah Anda.
                </span>
              </div>
            </div>
          )}

          <div>
            <div
              style={{
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                marginBottom: "8px",
              }}
            >
              <span
                style={{ fontSize: "13px", fontWeight: 600, color: "#243b31" }}
              >
                Petugas Ronda Hari Ini (
                {RONDA_DAYS.find((d) => d.key === todayKey)?.label ??
                  "Malam Ini"}
                ):
              </span>
              <span className="tiny-count">{todaySchedules.length} rumah</span>
            </div>
            {todaySchedules.length === 0 ? (
              <p style={{ fontSize: "12px", color: "#6d7d74", margin: 0 }}>
                Belum ada rumah yang dijadwalkan pada malam ini.
              </p>
            ) : (
              <div style={{ display: "flex", flexWrap: "wrap", gap: "8px" }}>
                {todaySchedules.map((item) => (
                  <span
                    key={item.id}
                    className={`house-contact-badge ${item.houseId === myHouseId ? "status-green" : ""}`}
                    style={{ fontSize: "12px", padding: "4px 10px" }}
                  >
                    <strong>{item.houseCode}</strong>
                    {item.headName && <span>({item.headName})</span>}
                    {item.notes && (
                      <small style={{ color: "#56665e" }}>· {item.notes}</small>
                    )}
                  </span>
                ))}
              </div>
            )}
          </div>
        </div>
      )}
    </Card>
  );
}

export function RondaPanel({ readonly = false }: { readonly?: boolean }) {
  const { user } = useAuth();
  const permission = user?.menus.find((menu) => menu.key === "ronda");
  const canManage =
    !readonly &&
    Boolean(
      permission?.canCreate || permission?.canUpdate || permission?.canDelete,
    );
  const canExport = canExportDocuments(user);

  const resource = useResource<RondaSchedule[]>("/api/ronda/schedules");
  const housesResource = useResource<HouseArrears[]>(
    canManage ? "/api/ketua/houses/arrears" : null,
  );

  const [dialogOpen, setDialogOpen] = useState(false);
  const [editingId, setEditingId] = useState<number | null>(null);
  const [dayKey, setDayKey] = useState<RondaDayKey>("SENIN");
  const [selectedHouseId, setSelectedHouseId] = useState<string>("");
  const [notes, setNotes] = useState("");
  const [saving, setSaving] = useState(false);
  const [deletingId, setDeletingId] = useState<number | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [success, setSuccess] = useState<string | null>(null);
  const [panelDayFilter, setPanelDayFilter] = useState<"ALL" | RondaDayKey>(
    "ALL",
  );
  const [panelBlockFilter, setPanelBlockFilter] = useState("ALL");
  const [panelSearchQuery, setPanelSearchQuery] = useState("");

  const [modalBlockFilter, setModalBlockFilter] = useState("ALL");
  const [modalHouseSearch, setModalHouseSearch] = useState("");

  const schedules = resource.data ?? [];
  const houses = (housesResource.data ?? []).filter((h) => h.isActive);
  const todayKey = getTodayRondaDayKey();

  // Ambil daftar blok unik dari seluruh jadwal yang terdaftar
  const availableScheduleBlocks = Array.from(
    new Set(schedules.map((s) => s.blockCode).filter(Boolean)),
  ).sort();

  // Filter jadwal ronda berdasarkan hari, blok, dan pencarian nomor rumah/nama
  const filteredSchedules = schedules.filter((s) => {
    if (panelDayFilter !== "ALL" && s.dayKey !== panelDayFilter) {
      return false;
    }
    if (panelBlockFilter !== "ALL" && s.blockCode !== panelBlockFilter) {
      return false;
    }
    if (panelSearchQuery.trim()) {
      const q = panelSearchQuery.toLowerCase().trim();
      const matchCode = s.houseCode.toLowerCase().includes(q);
      const matchBlock = s.blockCode.toLowerCase().includes(q);
      const matchNum = s.houseNumber.toLowerCase().includes(q);
      const matchHead = (s.headName ?? "").toLowerCase().includes(q);
      const matchNotes = (s.notes ?? "").toLowerCase().includes(q);
      return matchCode || matchBlock || matchNum || matchHead || matchNotes;
    }
    return true;
  });

  // Kumpulan houseId yang sudah masuk ke jadwal ronda (jika sedang edit, jangan kecualikan rumah yang sedang diedit)
  const scheduledHouseIds = new Set(
    schedules
      .filter((s) => editingId === null || s.id !== editingId)
      .map((s) => s.houseId),
  );

  // Hanya tampilkan rumah yang BELUM terjadwal ronda
  const unscheduledHouses = houses.filter(
    (h) => !scheduledHouseIds.has(h.houseId),
  );

  const availableModalBlocks = Array.from(
    new Set(unscheduledHouses.map((h) => h.blockCode).filter(Boolean)),
  ).sort();

  const filteredModalHouses = unscheduledHouses.filter((h) => {
    if (modalBlockFilter !== "ALL" && h.blockCode !== modalBlockFilter) {
      return false;
    }
    if (modalHouseSearch.trim()) {
      const q = modalHouseSearch.toLowerCase().trim();
      const matchCode = h.houseCode.toLowerCase().includes(q);
      const matchBlock = h.blockCode.toLowerCase().includes(q);
      const matchNum = h.houseNumber.toLowerCase().includes(q);
      const matchHead = h.headName.toLowerCase().includes(q);
      return matchCode || matchBlock || matchNum || matchHead;
    }
    return true;
  });

  function openAddModal(defaultDay?: RondaDayKey) {
    setEditingId(null);
    setDayKey(defaultDay ?? "SENIN");
    // Pilih rumah pertama dari yang belum terjadwal
    const firstUnscheduled = houses.find(
      (h) => !schedules.some((s) => s.houseId === h.houseId),
    );
    setSelectedHouseId(
      firstUnscheduled ? String(firstUnscheduled.houseId) : "",
    );
    setNotes("");
    setModalBlockFilter("ALL");
    setModalHouseSearch("");
    setError(null);
    setSuccess(null);
    setDialogOpen(true);
  }

  function openEditModal(schedule: RondaSchedule) {
    setEditingId(schedule.id);
    setDayKey(schedule.dayKey);
    setSelectedHouseId(String(schedule.houseId));
    setNotes(schedule.notes ?? "");
    setModalBlockFilter("ALL");
    setModalHouseSearch("");
    setError(null);
    setSuccess(null);
    setDialogOpen(true);
  }

  async function handleSave(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!selectedHouseId) {
      setError("Pilih rumah terlebih dahulu.");
      return;
    }

    setSaving(true);
    setError(null);
    setSuccess(null);
    try {
      await api("/api/ronda/schedules", {
        method: "POST",
        body: jsonBody({
          id: editingId,
          dayKey,
          houseId: Number(selectedHouseId),
          notes: notes.trim(),
        }),
      });
      setSuccess("Jadwal ronda berhasil disimpan.");
      setDialogOpen(false);
      await resource.reload();
    } catch (saveError) {
      setError(
        saveError instanceof Error
          ? saveError.message
          : "Gagal menyimpan jadwal ronda.",
      );
    } finally {
      setSaving(false);
    }
  }

  async function handleDelete(id: number, houseCode: string, dayLabel: string) {
    if (!window.confirm(`Hapus rumah ${houseCode} dari jadwal ${dayLabel}?`)) {
      return;
    }

    setDeletingId(id);
    setError(null);
    setSuccess(null);
    try {
      await api(`/api/ronda/schedules/${id}`, {
        method: "DELETE",
      });
      setSuccess(`Rumah ${houseCode} berhasil dihapus dari jadwal ronda.`);
      await resource.reload();
    } catch (delError) {
      setError(
        delError instanceof Error
          ? delError.message
          : "Gagal menghapus jadwal ronda.",
      );
    } finally {
      setDeletingId(null);
    }
  }

  return (
    <div className="workspace-stack">
      <Card>
        <SectionTitle
          title="Jadwal Ronda Lingkungan"
          description="Pembagian regu ronda malam (Malam Senin s.d. Malam Minggu) untuk menjaga keamanan lingkungan."
          action={
            <div className="arrears-heading-actions">
              {canExport && schedules.length > 0 && (
                <>
                  <Button
                    className="button-small"
                    type="button"
                    variant="secondary"
                    onClick={() => exportRondaSchedulePrint(filteredSchedules)}
                    title="Cetak atau simpan jadwal ronda sebagai PDF"
                  >
                    <Printer size={14} /> Unduh PDF
                  </Button>
                  <Button
                    className="button-small"
                    type="button"
                    variant="secondary"
                    onClick={() => exportRondaScheduleCsv(filteredSchedules)}
                    title="Unduh jadwal ronda format Excel / CSV"
                  >
                    <Download size={14} /> Unduh CSV
                  </Button>
                </>
              )}
              {canManage && (
                <Button
                  className="button-small"
                  type="button"
                  onClick={() => openAddModal()}
                >
                  <Plus size={15} /> Tambah jadwal ronda
                </Button>
              )}
            </div>
          }
        />
        {resource.error && <Notice>{resource.error}</Notice>}
        {error && <Notice>{error}</Notice>}
        {success && <Notice variant="success">{success}</Notice>}

        {/* Bilah Filter Jadwal Ronda Lingkungan */}
        {schedules.length > 0 && (
          <div
            style={{
              display: "flex",
              flexWrap: "wrap",
              alignItems: "center",
              gap: "10px",
              marginTop: "12px",
              marginBottom: "6px",
              padding: "10px 14px",
              borderRadius: "10px",
              background: "#f8faf9",
              border: "1px solid #e2e8e4",
            }}
          >
            {/* Input Pencarian Nomor Rumah / Nama Warga / Catatan */}
            <div
              style={{
                display: "flex",
                alignItems: "center",
                gap: "6px",
                flex: "1 1 200px",
                position: "relative",
              }}
            >
              <Search
                size={15}
                style={{ color: "#687e72", position: "absolute", left: "10px" }}
              />
              <input
                type="text"
                placeholder="Cari nomor rumah, nama warga, atau regu..."
                value={panelSearchQuery}
                onChange={(e) => setPanelSearchQuery(e.target.value)}
                style={{
                  width: "100%",
                  paddingLeft: "32px",
                  paddingRight: "10px",
                  height: "34px",
                  fontSize: "12px",
                  borderRadius: "8px",
                  border: "1px solid #ccd8d1",
                  background: "#ffffff",
                }}
              />
              {panelSearchQuery && (
                <button
                  type="button"
                  onClick={() => setPanelSearchQuery("")}
                  style={{
                    position: "absolute",
                    right: "8px",
                    background: "transparent",
                    border: "none",
                    color: "#83958b",
                    cursor: "pointer",
                    padding: "2px",
                  }}
                  title="Hapus pencarian"
                >
                  <X size={14} />
                </button>
              )}
            </div>

            {/* Filter Malam Ronda (Hari) */}
            <div style={{ display: "flex", alignItems: "center", gap: "6px" }}>
              <span
                style={{ fontSize: "11px", color: "#687e72", fontWeight: 600 }}
              >
                Hari:
              </span>
              <select
                value={panelDayFilter}
                onChange={(e) =>
                  setPanelDayFilter(e.target.value as "ALL" | RondaDayKey)
                }
                style={{
                  height: "34px",
                  fontSize: "12px",
                  borderRadius: "8px",
                  border: "1px solid #ccd8d1",
                  background: "#ffffff",
                  padding: "0 8px",
                  cursor: "pointer",
                }}
              >
                <option value="ALL">Semua Malam (7 Hari)</option>
                {RONDA_DAYS.map((d) => (
                  <option key={d.key} value={d.key}>
                    {d.label} {d.key === todayKey ? "★ Hari Ini" : ""}
                  </option>
                ))}
              </select>
            </div>

            {/* Filter Blok */}
            {availableScheduleBlocks.length > 0 && (
              <div
                style={{ display: "flex", alignItems: "center", gap: "6px" }}
              >
                <span
                  style={{
                    fontSize: "11px",
                    color: "#687e72",
                    fontWeight: 600,
                  }}
                >
                  Blok:
                </span>
                <select
                  value={panelBlockFilter}
                  onChange={(e) => setPanelBlockFilter(e.target.value)}
                  style={{
                    height: "34px",
                    fontSize: "12px",
                    borderRadius: "8px",
                    border: "1px solid #ccd8d1",
                    background: "#ffffff",
                    padding: "0 8px",
                    cursor: "pointer",
                  }}
                >
                  <option value="ALL">Semua Blok</option>
                  {availableScheduleBlocks.map((blk) => (
                    <option key={blk} value={blk}>
                      Blok {blk}
                    </option>
                  ))}
                </select>
              </div>
            )}
          </div>
        )}

        {resource.loading && !resource.data ? (
          <LoadingState label="Memuat daftar jadwal ronda..." />
        ) : (
          <div className="ronda-days-grid">
            {RONDA_DAYS.filter(
              (day) => panelDayFilter === "ALL" || day.key === panelDayFilter,
            ).map((day) => {
              const daySchedules = filteredSchedules.filter(
                (s) => s.dayKey === day.key,
              );
              const totalInDay = schedules.filter(
                (s) => s.dayKey === day.key,
              ).length;
              const isToday = day.key === todayKey;

              return (
                <div
                  key={day.key}
                  className={`ronda-day-card ${isToday ? "active-today" : ""}`}
                >
                  <div className="ronda-day-header">
                    <div>
                      <strong>{day.label}</strong>
                      {isToday && (
                        <span
                          className="ronda-today-pill"
                          style={{ marginLeft: "6px" }}
                        >
                          HARI INI
                        </span>
                      )}
                    </div>
                    <span className="ronda-badge">
                      {panelBlockFilter !== "ALL" || panelSearchQuery.trim()
                        ? `${daySchedules.length} / ${totalInDay} rumah`
                        : `${daySchedules.length} rumah`}
                    </span>
                  </div>

                  {daySchedules.length === 0 ? (
                    <p
                      style={{
                        margin: "8px 0",
                        fontSize: "11px",
                        color: "#88988e",
                        fontStyle: "italic",
                      }}
                    >
                      {panelBlockFilter !== "ALL" || panelSearchQuery.trim()
                        ? "Tidak ada rumah cocok dengan filter."
                        : "Belum ada rumah terjadwal."}
                    </p>
                  ) : (
                    <div className="ronda-house-list">
                      {daySchedules.map((schedule) => {
                        const isMyHouse = user?.houseId === schedule.houseId;
                        return (
                          <div
                            key={schedule.id}
                            className={`ronda-house-item ${isMyHouse ? "my-house" : ""}`}
                          >
                            <div className="ronda-house-info">
                              <strong>
                                {schedule.houseCode}
                                {isMyHouse && (
                                  <small
                                    style={{
                                      color: "#1f604b",
                                      marginLeft: "4px",
                                    }}
                                  >
                                    (Rumah Anda)
                                  </small>
                                )}
                              </strong>
                              <span>
                                {schedule.headName ?? "Warga"} (Blok{" "}
                                {schedule.blockCode})
                              </span>
                              {schedule.notes && (
                                <small
                                  style={{
                                    color: "#446654",
                                    fontStyle: "italic",
                                  }}
                                >
                                  “{schedule.notes}”
                                </small>
                              )}
                              {schedule.phone && (
                                <a
                                  href={`https://wa.me/${schedule.phone.replace(/[^0-9]/g, "").replace(/^0/, "62")}`}
                                  target="_blank"
                                  rel="noreferrer"
                                  className="wa-link"
                                  style={{ marginTop: "2px", fontSize: "11px" }}
                                >
                                  <MessageCircle size={11} /> {schedule.phone}
                                </a>
                              )}
                            </div>

                            {canManage && (
                              <div className="ronda-house-actions">
                                <Button
                                  type="button"
                                  variant="ghost"
                                  className="button-small"
                                  onClick={() => openEditModal(schedule)}
                                  disabled={deletingId === schedule.id}
                                  title="Ubah jadwal"
                                >
                                  <Pencil size={13} />
                                </Button>
                                <Button
                                  type="button"
                                  variant="ghost"
                                  className="button-small"
                                  onClick={() =>
                                    void handleDelete(
                                      schedule.id,
                                      schedule.houseCode,
                                      schedule.dayLabel,
                                    )
                                  }
                                  disabled={deletingId === schedule.id}
                                  title="Hapus dari jadwal"
                                  style={{ color: "#a2483e" }}
                                >
                                  <Trash2 size={13} />
                                </Button>
                              </div>
                            )}
                          </div>
                        );
                      })}
                    </div>
                  )}

                  {canManage && (
                    <Button
                      type="button"
                      variant="ghost"
                      className="button-small"
                      onClick={() => openAddModal(day.key)}
                      style={{
                        marginTop: "10px",
                        alignSelf: "flex-start",
                        fontSize: "11px",
                      }}
                    >
                      <Plus size={13} /> Tambah ke {day.label}
                    </Button>
                  )}
                </div>
              );
            })}
          </div>
        )}
      </Card>

      {/* Modal Dialog Tambah / Ubah Jadwal Ronda */}
      {dialogOpen && (
        <div
          role="dialog"
          aria-modal="true"
          style={{
            position: "fixed",
            inset: 0,
            background: "rgba(15, 30, 24, 0.45)",
            display: "flex",
            alignItems: "center",
            justifyContent: "center",
            zIndex: 999,
            padding: "16px",
          }}
          onClick={(e) => {
            if (e.target === e.currentTarget) setDialogOpen(false);
          }}
        >
          <div
            style={{
              background: "#ffffff",
              borderRadius: "14px",
              maxWidth: "460px",
              width: "100%",
              padding: "24px",
              boxShadow: "0 12px 36px rgba(0, 0, 0, 0.16)",
            }}
          >
            <div
              style={{
                display: "flex",
                alignItems: "center",
                justifyContent: "space-between",
                marginBottom: "16px",
              }}
            >
              <h3 style={{ margin: 0, fontSize: "17px", color: "#16382c" }}>
                {editingId ? "Ubah Jadwal Ronda" : "Tambah Jadwal Ronda"}
              </h3>
              <Button
                type="button"
                variant="ghost"
                className="button-small"
                onClick={() => setDialogOpen(false)}
              >
                <X size={16} />
              </Button>
            </div>

            {error && <Notice>{error}</Notice>}

            <form
              onSubmit={handleSave}
              style={{ display: "flex", flexDirection: "column", gap: "14px" }}
            >
              <label className="field">
                <span>Hari Ronda (Malam)</span>
                <select
                  value={dayKey}
                  onChange={(e) => setDayKey(e.target.value as RondaDayKey)}
                  required
                >
                  {RONDA_DAYS.map((d) => (
                    <option key={d.key} value={d.key}>
                      {d.label}
                    </option>
                  ))}
                </select>
              </label>

              <div className="field">
                <div
                  style={{
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "space-between",
                    marginBottom: "4px",
                  }}
                >
                  <span>Pilih Rumah Warga</span>
                  <span style={{ fontSize: "11px", color: "#687e72" }}>
                    {filteredModalHouses.length} dari {unscheduledHouses.length}{" "}
                    rumah belum terjadwal
                  </span>
                </div>

                {/* Filter Blok dan Pencarian Nomor Rumah di dalam Modal */}
                <div
                  style={{ display: "flex", gap: "6px", marginBottom: "8px" }}
                >
                  {availableModalBlocks.length > 0 && (
                    <select
                      value={modalBlockFilter}
                      onChange={(e) => setModalBlockFilter(e.target.value)}
                      style={{
                        height: "32px",
                        fontSize: "11px",
                        borderRadius: "6px",
                        border: "1px solid #ccd8d1",
                        background: "#ffffff",
                        padding: "0 6px",
                        cursor: "pointer",
                        flex: "0 0 auto",
                      }}
                      title="Filter Blok"
                    >
                      <option value="ALL">Semua Blok</option>
                      {availableModalBlocks.map((blk) => (
                        <option key={blk} value={blk}>
                          Blok {blk}
                        </option>
                      ))}
                    </select>
                  )}
                  <div
                    style={{
                      display: "flex",
                      alignItems: "center",
                      position: "relative",
                      flex: 1,
                    }}
                  >
                    <Search
                      size={13}
                      style={{
                        color: "#687e72",
                        position: "absolute",
                        left: "8px",
                      }}
                    />
                    <input
                      type="text"
                      placeholder="Cari nomor/nama..."
                      value={modalHouseSearch}
                      onChange={(e) => setModalHouseSearch(e.target.value)}
                      style={{
                        width: "100%",
                        paddingLeft: "26px",
                        paddingRight: "22px",
                        height: "32px",
                        fontSize: "11px",
                        borderRadius: "6px",
                        border: "1px solid #ccd8d1",
                        background: "#ffffff",
                      }}
                    />
                    {modalHouseSearch && (
                      <button
                        type="button"
                        onClick={() => setModalHouseSearch("")}
                        style={{
                          position: "absolute",
                          right: "6px",
                          background: "transparent",
                          border: "none",
                          color: "#83958b",
                          cursor: "pointer",
                          padding: "2px",
                        }}
                      >
                        <X size={12} />
                      </button>
                    )}
                  </div>
                </div>

                <select
                  value={selectedHouseId}
                  onChange={(e) => setSelectedHouseId(e.target.value)}
                  required
                >
                  <option value="">-- Pilih nomor rumah --</option>
                  {filteredModalHouses.map((h) => (
                    <option key={h.houseId} value={h.houseId}>
                      {h.houseCode} — {h.headName || "Warga"} (Blok{" "}
                      {h.blockCode})
                    </option>
                  ))}
                </select>
              </div>

              <label className="field">
                <span>
                  Catatan / Keterangan <small>(opsional)</small>
                </span>
                <input
                  maxLength={100}
                  placeholder="Contoh: Koordinator regu, Jam 23:00"
                  value={notes}
                  onChange={(e) => setNotes(e.target.value)}
                />
              </label>

              <div
                style={{
                  display: "flex",
                  justifyContent: "flex-end",
                  gap: "8px",
                  marginTop: "10px",
                }}
              >
                <Button
                  type="button"
                  variant="secondary"
                  className="button-small"
                  onClick={() => setDialogOpen(false)}
                  disabled={saving}
                >
                  Batal
                </Button>
                <Button
                  type="submit"
                  className="button-small"
                  disabled={saving || !selectedHouseId}
                >
                  {saving ? "Menyimpan..." : "Simpan Jadwal"}
                </Button>
              </div>
            </form>
          </div>
        </div>
      )}
    </div>
  );
}
