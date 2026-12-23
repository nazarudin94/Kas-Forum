export type BuiltInUserRole = 'WARGA' | 'BENDAHARA' | 'KETUA' | 'SEKRETARIS' | 'ADMIN'
export type UserRole = BuiltInUserRole | (string & {})
export type MoneyValue = string | number
export type PaymentStatus = 'PENDING' | 'APPROVED' | 'REJECTED' | 'VOID'
export type BillStatus = 'UNPAID' | 'PENDING' | 'PAID'

export type RondaDayKey = 'SENIN' | 'SELASA' | 'RABU' | 'KAMIS' | 'JUMAT' | 'SABTU' | 'MINGGU'

export type AnnouncementCategory = 'INFO' | 'KEGIATAN' | 'PENTING' | 'RAPAT'

export interface Announcement {
  id: number
  title: string
  content: string
  category: AnnouncementCategory
  isPinned: boolean
  isActive: boolean
  expiresAt: string | null
  eventDate: string | null
  eventTime: string | null
  eventLocation: string | null
  authorName: string | null
  createdAt: string
  updatedAt: string
}

export type NotificationCategory = 'PAYMENT' | 'ANNOUNCEMENT' | 'DOCUMENT' | 'SYSTEM' | 'INFO'

export interface AppNotification {
  id: number
  title: string
  body: string
  category: NotificationCategory
  targetTab: string | null
  isRead: boolean
  readAt: string | null
  createdAt: string
}

export interface RondaSchedule {
  id: number
  dayKey: RondaDayKey
  dayLabel: string
  houseId: number
  houseCode: string
  blockCode: string
  houseNumber: string
  houseIsActive: boolean
  headName: string | null
  phoneMasked?: string | null
  phone?: string | null
  notes: string | null
  createdAt: string
  sortOrder: number
}

export interface User {
  id: string
  username: string
  fullName: string
  role: UserRole
  roleName: string
  houseId: number | null
  mustChangePassword: boolean
  menus: MenuPermission[]
}

export interface MenuPermission {
  key: string
  label: string
  path: string
  sortOrder: number
  canView: boolean
  canCreate: boolean
  canUpdate: boolean
  canDelete: boolean
}

export interface FundSummary {
  fund_id: number
  fund_name: string
  fund_type: 'RECURRING' | 'EVENT'
  fund_status: 'ACTIVE' | 'CLOSED'
  total_income: MoneyValue
  total_expense: MoneyValue
  current_balance: MoneyValue
}

export interface FinanceSummary {
  funds: FundSummary[]
  totalIncome: MoneyValue
  totalCash: MoneyValue
  totalTransfer: MoneyValue
  totalExpense: MoneyValue
  currentBalance: MoneyValue
}

export interface Bill {
  id: number
  fundId: number
  fundName: string
  fundType: 'RECURRING' | 'EVENT'
  periodKey: string
  amountDue: MoneyValue
  status: BillStatus
  dueDate?: string | null
  paidAt: string | null
  createdAt: string
}

export interface PaymentBillOption {
  key: string
  billId: number | null
  fundId: number
  fundName: string
  fundType: 'RECURRING' | 'EVENT'
  periodKey: string
  amountDue: MoneyValue
  dueDate?: string | null
  isFuture: boolean
}

export interface Payment {
  id: number
  billId: number | null
  houseId: number | null
  houseCode?: string | null
  fundId?: number
  fundName: string
  blockCode?: string | null
  periodKey?: string | null
  incomeSource?: string
  amountPaid: MoneyValue
  paymentMethod: 'TRANSFER' | 'CASH'
  proofUrl?: string | null
  notes?: string | null
  status: PaymentStatus
  rejectReason?: string | null
  voidReason?: string | null
  voidedAt?: string | null
  createdAt?: string
  submittedBy?: string
  verifiedAt?: string | null
  verifierName?: string | null
  treasuryReceivedAt?: string | null
}

export interface FinanceFund {
  id: number
  name: string
  type: 'RECURRING' | 'EVENT'
  amountPerHouse: MoneyValue
  description: string | null
  startDate: string | null
  endDate: string | null
  dueDay?: number | null
  status: 'ACTIVE' | 'CLOSED'
  createdAt: string
}

export interface PengurusMember {
  id: number
  position: string
  fullName: string
  blockCode: string
  houseNumber: string
  phone: string
  createdAt: string
  updatedAt: string
}

export interface PengurusHeader {
  eyebrowText: string
  titleText: string
  subtitleText: string
  updatedAt?: string | null
}

export interface PaymentSettings {
  maxPrepaymentMonths: number
  updatedAt?: string | null
}

export interface Expense {
  id: number
  fundId: number
  fundName: string
  title: string
  description: string | null
  amount: MoneyValue
  expenseDate: string
  proofUrl: string | null
  status: 'PENDING' | 'APPROVED' | 'VOID'
  voidReason?: string | null
  voidedAt?: string | null
  createdAt: string
}

export interface MonthlyTrendPoint {
  periodKey: string
  totalIncome: MoneyValue
  totalExpense: MoneyValue
  net: MoneyValue
}

export interface ComplianceSummary {
  periodKey: string
  totalHouses: number
  paidHouses: number
  pendingHouses: number
  unpaidHouses: number
  ratePercent: number
}

export interface FinancialTrends {
  monthly: MonthlyTrendPoint[]
  compliance: ComplianceSummary
}

export interface LedgerEntry {
  key: string
  direction: 'IN' | 'OUT'
  refId: number
  fundId: number
  fundName: string
  txDate: string
  description: string
  method: 'CASH' | 'TRANSFER' | 'EXPENSE'
  credit: MoneyValue
  debit: MoneyValue
  runningBalance: MoneyValue
}

export interface GeneralLedgerResponse {
  openingBalance: MoneyValue
  totalCredit: MoneyValue
  totalDebit: MoneyValue
  closingBalance: MoneyValue
  entries: LedgerEntry[]
}

export type HouseOccupancyStatus = 'OWNER_OCCUPIED' | 'RENTED' | 'VACANT'

export interface HouseArrears {
  houseId: number
  houseCode: string
  blockCode: string
  houseNumber: string
  headName: string
  occupancyStatus: HouseOccupancyStatus
  ownerPhone?: string | null
  wargaId?: number | null
  ktpVerified?: boolean
  kkVerified?: boolean
  isActive: boolean
  phoneMasked?: string | null
  phone?: string | null
  claimCode?: string | null
  hasAccount?: boolean
  outstandingBillCount: number
  outstandingAmount: MoneyValue
}

export interface ClaimableHouse {
  houseId: number
  houseCode: string
  blockCode: string
  houseNumber: string
  hasAccount: boolean
}

export interface UnpaidHouseBill {
  key: string
  billId: number | null
  houseId: number
  houseCode: string
  headName: string
  fundId: number
  fundName: string
  fundType: 'RECURRING' | 'EVENT'
  periodKey: string
  amountDue: MoneyValue
  dueDate: string | null
  isFuture: boolean
}

export interface WargaProfile {
  username: string
  fullName: string
  residentType: 'OWNER' | 'TENANT'
  houseCode: string
  blockCode: string
  houseNumber: string
  headName: string
  occupancyStatus: HouseOccupancyStatus
  ownerPhone?: string | null
  ktpVerified?: boolean
  kkVerified?: boolean
  phone: string | null
  phoneMasked?: string | null
  createdAt: string
}

export type ResidentDocumentType = 'KTP' | 'KK'
export type ResidentDocumentStatus = 'PENDING' | 'VERIFIED' | 'REJECTED'
export type ResidentDocumentSubmissionMethod = 'DIGITAL' | 'PHYSICAL'

export interface ResidentDocument {
  id: number
  houseId: number
  residentType: 'OWNER' | 'TENANT'
  residentName: string
  documentType: ResidentDocumentType
  submissionMethod: ResidentDocumentSubmissionMethod
  objectPath: string | null
  status: ResidentDocumentStatus
  reviewNote: string | null
  uploadedAt: string
  reviewedAt: string | null
}

export interface HouseResidentDocumentStatus {
  id: number | null
  userId: string | null
  wargaId: number | null
  houseId: number
  residentType: 'OWNER' | 'TENANT'
  residentName: string
  documentType: ResidentDocumentType
  submissionMethod: ResidentDocumentSubmissionMethod | null
  objectPath: string | null
  status: ResidentDocumentStatus | null
  reviewNote: string | null
  uploadedAt: string | null
  reviewedAt: string | null
}

export interface TenantAccount {
  id: string
  username: string
  fullName: string
  isActive: boolean
  createdAt: string
}
