import { useCallback, useEffect, useState } from "react";
import { accountDeletionsApi } from "../services/accountDeletionsApi";
import { useRpc } from "../hooks/useRpc";
import { IconSearch } from "../components/icons";
import PageToast from "../../../components/feedback/Toast";

// Help Desk > Deletion Requests (QA #21, 20261111090000): students' and
// educators' delete-account requests. Approve blocks the account in SQL
// (student blocked / educator suspended), then removes its sign-in and frees
// the email with admin-delete-student (QA 29 Nov; it used to ban only, so the
// person couldn't register again). A failure is a warning with Retry; an
// approved request also has "Remove sign-in" to finish an older approval.
// Reject notifies the user.
const PAGE_SIZE = 8;
const STATUSES = ["pending", "approved", "rejected", "cancelled", "all"];
const label = (value) => String(value || "").replaceAll("_", " ").replace(/\b\w/g, (c) => c.toUpperCase());
// The toast after a sign-in removal says the email can register again only when
// that was checked (free === true); still taken is a warning; unknown says nothing.
const removedToast = (row, free, lead) => (free === true
  ? { tone: "success", message: `${lead}; the email can register again.` }
  : free === false
    ? { tone: "warning", message: `${lead}, but ${row.email || "the email"} is still held by a sign-in, so it can't register again yet. Run Remove sign-in again, or check the user in Supabase Auth.` }
    : { tone: "success", message: `${lead}.` });
const when = (d, withTime) => (d ? (withTime ? new Date(d).toLocaleString() : new Date(d).toLocaleDateString()) : "—");

export default function DeletionRequestsTab({ api = accountDeletionsApi }) {
  const [search, setSearch] = useState("");
  const [status, setStatus] = useState("pending");
  const [page, setPage] = useState(1);
  const [selected, setSelected] = useState(null);
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const [toast, setToast] = useState("");
  const listRequest = useCallback(() => api.list({ search, status, page, size: PAGE_SIZE }), [api, search, status, page]);
  const list = useRpc(listRequest);
  useEffect(() => { setPage(1); }, [search, status]);

  // 2026-12-06: after the sign-in is removed, whether the email can register
  // again is checked (api.emailFree), never assumed: a sign-in that was only
  // banned still holds the address. -> { free: true | false | null } or null on failure
  const removeSignIn = (row) => Promise.resolve()
    .then(() => api.removeSignIn(row.userId, "Account deletion approved"))
    .then(async (r) => {
      if (r?.authDeleted === false) throw new Error(r.authError || "its sign-in couldn't be removed");
      const free = api.emailFree ? await api.emailFree(row.email).catch(() => null) : null;
      return { free };
    })
    .catch((e) => {
      setToast({
        tone: "warning",
        message: `${row.name || "The account"} is blocked in the app, but removing its sign-in failed: ${e?.message || "unknown error"}`,
        actionLabel: "Retry",
        onAction: () => removeSignIn(row).then((done) => done && setToast(removedToast(row, done.free, "Sign-in removed"))),
      });
      return null;
    });

  const finish = async () => {
    if (busy || !selected) return;
    setBusy(true);
    const row = selected;
    const done = await removeSignIn(row);
    if (done) {
      setToast(removedToast(row, done.free, `${row.name || "The account"}'s sign-in is removed`));
      setSelected(null);
    }
    setBusy(false);
  };

  const decide = async (decision) => {
    if (busy || !selected) return;
    setBusy(true);
    const row = selected;
    try {
      await api.resolve(row.id, decision, note);
      setSelected(null);
      list.refetch().catch(() => {});
      if (decision === "approved") {
        const done = await removeSignIn(row);
        if (done) setToast(removedToast(row, done.free, `Approved. ${row.name || "The account"} is deleted and can no longer sign in`));
      } else {
        setToast({ tone: "success", message: "Request rejected. The user has been notified." });
      }
    } catch (e) {
      setToast(e);
    } finally {
      setBusy(false);
    }
  };

  const rows = list.data?.rows || [];
  return <>
    <div className="ul-set-filters">
      <label className="ul-set-search"><IconSearch size={14} /><input placeholder="Search by name or email…" value={search} onChange={(e) => setSearch(e.target.value)} /></label>
      <select value={status} onChange={(e) => setStatus(e.target.value)} aria-label="Request status">
        {STATUSES.map((v) => <option key={v} value={v}>{v === "all" ? "All statuses" : label(v)}</option>)}
      </select>
    </div>
    {list.error && <div className="ul-set-error">{list.error.message} <button type="button" onClick={() => list.refetch()}>Retry</button></div>}
    <div className="ul-card"><div className="ul-set-table">
      <div className="ul-set-table__head"><span>Account</span><span>Role</span><span>Status</span><span>Requested</span><span /></div>
      {list.loading ? <p className="ul-audit-empty">Loading…</p> : !rows.length ? <p className="ul-audit-empty">No deletion requests.</p> : rows.map((row) => (
        <div className="ul-set-table__row" key={row.id}>
          <span><strong>{row.name || "Unknown"}</strong><small>{row.email}{row.reason ? ` · "${row.reason}"` : ""}</small></span>
          <span>{row.role === "educator" ? "Educator" : "Student"}</span>
          <span className="ul-status-badge">{row.selfService ? "Deleted by user" : label(row.status)}</span>
          <span>{when(row.createdAt)}</span>
          <button type="button" className="ul-btn ul-btn--ghost" onClick={() => { setSelected(row); setNote(""); }}>View</button>
        </div>
      ))}
    </div></div>
    <div className="ul-sup-export-row">
      <button type="button" className="ul-btn ul-btn--ghost" disabled={page <= 1} onClick={() => setPage(page - 1)}>Previous</button>
      <span>Page {page} · {list.data?.total || 0}</span>
      <button type="button" className="ul-btn ul-btn--ghost" disabled={!list.data || page * PAGE_SIZE >= list.data.total} onClick={() => setPage(page + 1)}>Next</button>
    </div>
    {selected && <div className="ul-audit-modal-backdrop" role="presentation"><div className="ul-audit-modal" role="dialog" aria-modal="true" aria-label="Deletion request">
      <h3>{selected.name || "Unknown"} · {selected.role === "educator" ? "Educator" : "Student"}</h3>
      <p>{selected.email} · {selected.selfService ? "deleted" : "requested"} {when(selected.createdAt, true)} · {selected.selfService ? "Deleted by the user (no approval needed)" : label(selected.status)}</p>
      <p>{selected.reason ? `Reason: ${selected.reason}` : "No reason given."}</p>
      {selected.status === "pending" ? <>
        <p>Approving deletes the account: it is blocked at once (a student is blocked, an educator suspended), its sign-in is removed and the email can be used to register again.</p>
        <textarea value={note} onChange={(e) => setNote(e.target.value)} placeholder="Note (shown to the user if rejected)" maxLength={1000} />
      </> : <p>
        {selected.decidedAt ? `Decided ${when(selected.decidedAt, true)}${selected.decidedByName ? ` by ${selected.decidedByName}` : ""}` : ""}
        {selected.decisionNote ? ` · ${selected.decisionNote}` : ""}
      </p>}
      <div className="ul-audit-modal__actions">
        {selected.status === "pending" && <button type="button" className="ul-btn ul-btn--primary" disabled={busy} onClick={() => decide("approved")}>Approve and block</button>}
        {selected.status === "pending" && <button type="button" className="ul-btn ul-btn--ghost" disabled={busy} onClick={() => decide("rejected")}>Reject</button>}
        {selected.status === "approved" && <button type="button" className="ul-btn ul-btn--ghost" disabled={busy} onClick={finish}
          title="Removes the sign-in and frees the email (for approvals made before 29 Nov, which only banned it)">Remove sign-in</button>}
        <button type="button" className="ul-btn ul-btn--ghost" onClick={() => setSelected(null)}>Close</button>
      </div>
    </div></div>}
    <PageToast message={toast} onDone={() => setToast("")} />
  </>;
}
