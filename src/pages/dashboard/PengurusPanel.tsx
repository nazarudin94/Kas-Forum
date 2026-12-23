import { useMemo, useRef, useState, type FormEvent } from "react";
import {
  MapPin,
  Pencil,
  Phone,
  Plus,
  Search,
  Trash2,
  UsersRound,
  X,
} from "lucide-react";
import { useAuth } from "../../auth/AuthContext";
import { Button, Card, LoadingState, Notice } from "../../components/UI";
import { api, jsonBody } from "../../lib/api";
import { useResource } from "../../hooks/useResource";
import type { PengurusHeader, PengurusMember } from "../../types";

const EMPTY_MEMBERS: PengurusMember[] = [];
const DEFAULT_HEADER: PengurusHeader = {
  eyebrowText: "FORUM WARGA · BUANA CICALENGKA RAYA 2",
  titleText: "Pengurus Blok F&B",
  subtitleText: "Kenali pengurus dan hubungi mereka untuk keperluan warga.",
};

function initials(fullName: string) {
  return fullName
    .trim()
    .split(/\s+/)
    .slice(0, 2)
    .map((part) => part[0] ?? "")
    .join("")
    .toUpperCase();
}

export function PengurusPanel() {
  const { user } = useAuth();
  const permission = user?.menus.find((menu) => menu.key === "pengurus");
  const canCreate = Boolean(permission?.canCreate);
  const canUpdate = Boolean(permission?.canUpdate);
  const canDelete = Boolean(permission?.canDelete);
  const resource = useResource<PengurusMember[]>("/api/pengurus/members");
  const headerResource = useResource<PengurusHeader | null>("/api/pengurus/header");
  const dialogRef = useRef<HTMLDialogElement>(null);
  const headerDialogRef = useRef<HTMLDialogElement>(null);
  const [editingMember, setEditingMember] = useState<PengurusMember | null>(
    null,
  );
  const [position, setPosition] = useState("");
  const [fullName, setFullName] = useState("");
  const [blockCode, setBlockCode] = useState("");
  const [houseNumber, setHouseNumber] = useState("");
  const [phone, setPhone] = useState("");
  const [eyebrowText, setEyebrowText] = useState(DEFAULT_HEADER.eyebrowText);
  const [titleText, setTitleText] = useState(DEFAULT_HEADER.titleText);
  const [subtitleText, setSubtitleText] = useState(DEFAULT_HEADER.subtitleText);
  const [headerFormError, setHeaderFormError] = useState<string | null>(null);
  const [headerBusy, setHeaderBusy] = useState(false);
  const [search, setSearch] = useState("");
  const [formError, setFormError] = useState<string | null>(null);
  const [actionError, setActionError] = useState<string | null>(null);
  const [success, setSuccess] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [deletingId, setDeletingId] = useState<number | null>(null);
  const members = resource.data ?? EMPTY_MEMBERS;
  const activeHeader = headerResource.data ?? DEFAULT_HEADER;
  const canEditHeader = canUpdate || canCreate;

  const filteredMembers = useMemo(() => {
    const query = search.trim().toLocaleLowerCase("id");
    if (!query) return members;
    return members.filter((member) =>
      `${member.position} ${member.fullName} ${member.blockCode} ${member.houseNumber}`
        .toLocaleLowerCase("id")
        .includes(query),
    );
  }, [members, search]);

  function openCreateDialog() {
    setEditingMember(null);
    setPosition("");
    setFullName("");
    setBlockCode("");
    setHouseNumber("");
    setPhone("");
    setFormError(null);
    setSuccess(null);
    dialogRef.current?.showModal();
  }

  function openEditDialog(member: PengurusMember) {
    setEditingMember(member);
    setPosition(member.position);
    setFullName(member.fullName);
    setBlockCode(member.blockCode);
    setHouseNumber(member.houseNumber);
    setPhone(member.phone);
    setFormError(null);
    setSuccess(null);
    dialogRef.current?.showModal();
  }

  function closeDialog() {
    dialogRef.current?.close();
  }

  function openHeaderDialog() {
    setEyebrowText(activeHeader.eyebrowText);
    setTitleText(activeHeader.titleText);
    setSubtitleText(activeHeader.subtitleText);
    setHeaderFormError(null);
    setSuccess(null);
    headerDialogRef.current?.showModal();
  }

  function closeHeaderDialog() {
    if (headerBusy) return;
    headerDialogRef.current?.close();
  }

  async function handleSaveHeader(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setHeaderBusy(true);
    setHeaderFormError(null);
    setActionError(null);
    setSuccess(null);

    try {
      await api("/api/pengurus/header", {
        method: "PUT",
        body: jsonBody({
          eyebrowText: eyebrowText.trim(),
          titleText: titleText.trim(),
          subtitleText: subtitleText.trim(),
        }),
      });
      setSuccess("Label header pengurus berhasil disimpan.");
      headerDialogRef.current?.close();
      await headerResource.reload();
    } catch (reason) {
      setHeaderFormError(
        reason instanceof Error
          ? reason.message
          : "Label header pengurus gagal disimpan.",
      );
    } finally {
      setHeaderBusy(false);
    }
  }

  async function handleResetHeader() {
    if (!window.confirm("Reset label header pengurus ke teks default?")) return;
    setHeaderBusy(true);
    setHeaderFormError(null);
    setActionError(null);
    setSuccess(null);
    try {
      await api("/api/pengurus/header", { method: "DELETE" });
      setSuccess("Label header pengurus dikembalikan ke default.");
      headerDialogRef.current?.close();
      await headerResource.reload();
    } catch (reason) {
      setHeaderFormError(
        reason instanceof Error
          ? reason.message
          : "Label header pengurus gagal direset.",
      );
    } finally {
      setHeaderBusy(false);
    }
  }

  async function handleSave(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setBusy(true);
    setFormError(null);
    setActionError(null);
    setSuccess(null);

    const payload = {
      position: position.trim(),
      fullName: fullName.trim(),
      blockCode: blockCode.trim(),
      houseNumber: houseNumber.trim(),
      phone: phone.trim(),
    };

    try {
      if (editingMember) {
        await api(`/api/pengurus/members/${editingMember.id}`, {
          method: "PUT",
          body: jsonBody(payload),
        });
        setSuccess(`Data ${payload.fullName} berhasil diperbarui.`);
      } else {
        await api("/api/pengurus/members", {
          method: "POST",
          body: jsonBody(payload),
        });
        setSuccess(`Pengurus ${payload.fullName} berhasil ditambahkan.`);
      }
      closeDialog();
      await resource.reload();
    } catch (reason) {
      setFormError(
        reason instanceof Error
          ? reason.message
          : "Data pengurus gagal disimpan.",
      );
    } finally {
      setBusy(false);
    }
  }

  async function handleDelete(member: PengurusMember) {
    if (!window.confirm(`Hapus data pengurus ${member.fullName}?`)) return;

    setDeletingId(member.id);
    setActionError(null);
    setSuccess(null);
    try {
      await api(`/api/pengurus/members/${member.id}`, { method: "DELETE" });
      setSuccess(`Data ${member.fullName} berhasil dihapus.`);
      await resource.reload();
    } catch (reason) {
      setActionError(
        reason instanceof Error
          ? reason.message
          : "Data pengurus gagal dihapus.",
      );
    } finally {
      setDeletingId(null);
    }
  }

  return (
    <Card>
      <div className="pengurus-hero">
        <div className="pengurus-hero-copy">
          <span className="pengurus-hero-mark" aria-hidden="true">
            <UsersRound size={25} />
          </span>
          <div className="pengurus-hero-text">
            <span className="pengurus-hero-eyebrow">
              {activeHeader.eyebrowText}
            </span>
            <h2>{activeHeader.titleText}</h2>
            {activeHeader.subtitleText && <p>{activeHeader.subtitleText}</p>}
          </div>
        </div>
        {(canEditHeader || canCreate) && (
          <div className="pengurus-hero-actions">
            {canEditHeader && (
              <Button
                className="pengurus-hero-action"
                type="button"
                variant="secondary"
                onClick={openHeaderDialog}
              >
                <Pencil size={15} /> Ubah label
              </Button>
            )}
            {canCreate && (
              <Button
                className="pengurus-hero-action"
                type="button"
                onClick={openCreateDialog}
              >
                <Plus size={16} /> Tambah pengurus
              </Button>
            )}
          </div>
        )}
      </div>

      {success && <Notice variant="success">{success}</Notice>}
      {actionError && <Notice>{actionError}</Notice>}
      {resource.error && <Notice>{resource.error}</Notice>}

      <div className="pengurus-toolbar">
        <label className="pengurus-search">
          <Search size={17} aria-hidden="true" />
          <input
            type="search"
            value={search}
            onChange={(event) => setSearch(event.target.value)}
            placeholder="Cari nama, jabatan, atau blok..."
            aria-label="Cari pengurus"
          />
        </label>
        <span className="pengurus-count">
          <UsersRound size={15} aria-hidden="true" />
          {filteredMembers.length} pengurus
        </span>
      </div>

      {resource.loading && !resource.data ? (
        <LoadingState label="Memuat daftar pengurus..." />
      ) : filteredMembers.length === 0 ? (
        <div className="pengurus-empty-state">
          <span className="pengurus-empty-icon">
            <UsersRound size={22} />
          </span>
          <strong>
            {search ? "Pengurus tidak ditemukan" : "Belum ada data pengurus"}
          </strong>
          <p>
            {search
              ? "Coba kata kunci lain."
              : canCreate
                ? "Tambahkan data pengurus agar warga dapat melihat informasi dan menghubungi mereka."
                : "Informasi pengurus akan ditampilkan di sini setelah ditambahkan oleh Admin."}
          </p>
          {!search && canCreate && (
            <Button
              type="button"
              variant="secondary"
              onClick={openCreateDialog}
            >
              <Plus size={15} /> Tambah pengurus pertama
            </Button>
          )}
        </div>
      ) : (
        <div className="pengurus-member-grid">
          {filteredMembers.map((member) => (
            <article className="pengurus-member-card" key={member.id}>
              <div className="pengurus-member-heading">
                <span className="pengurus-avatar" aria-hidden="true">
                  {initials(member.fullName)}
                </span>
                <div className="pengurus-member-title">
                  <span className="pengurus-position">{member.position}</span>
                  <h3>{member.fullName}</h3>
                </div>
                {(canUpdate || canDelete) && (
                  <div className="pengurus-member-actions">
                    {canUpdate && (
                      <Button
                        type="button"
                        variant="ghost"
                        className="button-small"
                        onClick={() => openEditDialog(member)}
                        aria-label={`Ubah data ${member.fullName}`}
                        title="Ubah data"
                      >
                        <Pencil size={15} />
                      </Button>
                    )}
                    {canDelete && (
                      <Button
                        type="button"
                        variant="ghost"
                        className="button-small"
                        onClick={() => void handleDelete(member)}
                        disabled={deletingId === member.id}
                        aria-label={`Hapus ${member.fullName}`}
                        title="Hapus data"
                      >
                        <Trash2 size={15} />
                      </Button>
                    )}
                  </div>
                )}
              </div>

              <div className="pengurus-member-details">
                <div>
                  <MapPin size={16} aria-hidden="true" />
                  <span>
                    Blok {member.blockCode} · Rumah {member.houseNumber}
                  </span>
                </div>
                <a href={`tel:${member.phone.replace(/[^\d+]/g, "")}`}>
                  <Phone size={16} aria-hidden="true" />
                  <span>{member.phone}</span>
                </a>
              </div>
            </article>
          ))}
        </div>
      )}

      <dialog ref={dialogRef} className="pengurus-dialog">
        <form onSubmit={(event) => void handleSave(event)}>
          <div className="pengurus-dialog-header">
            <div>
              <span className="eyebrow">
                {editingMember ? "PERBARUI DATA" : "DATA PENGURUS"}
              </span>
              <h3>{editingMember ? "Ubah pengurus" : "Tambah pengurus"}</h3>
            </div>
            <button
              type="button"
              className="pengurus-dialog-close"
              onClick={closeDialog}
              aria-label="Tutup"
            >
              <X size={19} />
            </button>
          </div>

          <div className="pengurus-form-fields">
            <label className="field">
              <span>Jabatan</span>
              <input
                autoFocus
                required
                maxLength={80}
                value={position}
                onChange={(event) => setPosition(event.target.value)}
                placeholder="Contoh: Ketua"
              />
            </label>
            <label className="field">
              <span>Nama lengkap</span>
              <input
                required
                maxLength={120}
                value={fullName}
                onChange={(event) => setFullName(event.target.value)}
                placeholder="Nama pengurus"
              />
            </label>
            <div className="pengurus-address-fields">
              <label className="field">
                <span>Blok</span>
                <input
                  required
                  maxLength={20}
                  value={blockCode}
                  onChange={(event) =>
                    setBlockCode(event.target.value.toUpperCase())
                  }
                  placeholder="Contoh: F"
                />
              </label>
              <label className="field">
                <span>Nomor rumah</span>
                <input
                  required
                  maxLength={30}
                  value={houseNumber}
                  onChange={(event) => setHouseNumber(event.target.value)}
                  placeholder="Contoh: 12"
                />
              </label>
            </div>
            <label className="field">
              <span>Nomor HP</span>
              <input
                type="tel"
                required
                maxLength={30}
                pattern="[0-9+() -]{6,30}"
                title="Gunakan angka, spasi, +, tanda kurung, atau tanda hubung."
                value={phone}
                onChange={(event) => setPhone(event.target.value)}
                placeholder="Contoh: 0812 3456 7890"
              />
            </label>
          </div>

          {formError && <Notice>{formError}</Notice>}
          <div className="pengurus-dialog-actions">
            <Button
              type="button"
              variant="secondary"
              onClick={closeDialog}
              disabled={busy}
            >
              Batal
            </Button>
            <Button type="submit" disabled={busy}>
              {busy
                ? "Menyimpan..."
                : editingMember
                  ? "Simpan perubahan"
                  : "Simpan pengurus"}
            </Button>
          </div>
        </form>
      </dialog>

      <dialog ref={headerDialogRef} className="pengurus-dialog">
        <form onSubmit={(event) => void handleSaveHeader(event)}>
          <div className="pengurus-dialog-header">
            <div>
              <span className="eyebrow">LABEL LINGKUNGAN</span>
              <h3>Ubah header pengurus</h3>
            </div>
            <button
              type="button"
              className="pengurus-dialog-close"
              onClick={closeHeaderDialog}
              aria-label="Tutup"
              disabled={headerBusy}
            >
              <X size={19} />
            </button>
          </div>

          <div className="pengurus-form-fields">
            <label className="field">
              <span>Label atas</span>
              <input
                autoFocus
                required
                maxLength={120}
                value={eyebrowText}
                onChange={(event) => setEyebrowText(event.target.value)}
                placeholder="Contoh: FORUM WARGA · BUANA CICALENGKA RAYA 2"
              />
            </label>
            <label className="field">
              <span>Judul utama</span>
              <input
                required
                maxLength={120}
                value={titleText}
                onChange={(event) => setTitleText(event.target.value)}
                placeholder="Contoh: Pengurus Blok F&B"
              />
            </label>
            <label className="field">
              <span>Deskripsi singkat <small>(opsional)</small></span>
              <input
                maxLength={240}
                value={subtitleText}
                onChange={(event) => setSubtitleText(event.target.value)}
                placeholder="Contoh: Kenali pengurus dan hubungi mereka untuk keperluan warga."
              />
            </label>
          </div>

          {headerFormError && <Notice>{headerFormError}</Notice>}
          <div className="pengurus-dialog-actions">
            {canDelete && headerResource.data && (
              <Button
                type="button"
                variant="ghost"
                onClick={() => void handleResetHeader()}
                disabled={headerBusy}
              >
                <Trash2 size={15} /> Reset default
              </Button>
            )}
            <Button
              type="button"
              variant="secondary"
              onClick={closeHeaderDialog}
              disabled={headerBusy}
            >
              Batal
            </Button>
            <Button type="submit" disabled={headerBusy}>
              {headerBusy ? "Menyimpan..." : "Simpan label"}
            </Button>
          </div>
        </form>
      </dialog>
    </Card>
  );
}
