// Payment Oversight: recent paid transactions, refund requests and decided
// refunds (list_transactions, get_refund_stats, list_pending_refunds,
// list_refund_history, approve_refund, reject_refund; 20261206090300).
// Approving does not move money: it marks the request approved and the
// refund waits for the payment gateway ("Awaiting gateway").
import { useCallback, useState } from "react";
import { useRpc } from "../hooks/useRpc";
import { transactionsApi } from "../services/transactionsApi";
import { refundsApi } from "../services/refundsApi";
import ConfirmModal from "../components/ConfirmModal";
import PageToast from "../../../components/feedback/Toast";
import "../components/ConfirmModal.css";
import "./PaymentOversight.css";

const SIZE = 8;
const inr = (n) => `₹${Number(n || 0).toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const date = (d) => (d ? new Date(d).toLocaleDateString("en-IN", { day: "2-digit", month: "short", year: "numeric" }) : "—");
const STATUS = { paid: "Paid", partially_refunded: "Partly refunded", refunded: "Refunded" };
const GATEWAY = { not_started: "—", pending: "Awaiting gateway", processed: "Refunded", failed: "Gateway failed" };

function Pager({ page, setPage, total }) {
  if (total <= SIZE) return null;
  const pages = Math.ceil(total / SIZE);
  return (
    <div className="ul-edu-pagination">
      <span className="ul-edu-pagination__info">Page {page} of {pages}</span>
      <div className="ul-edu-pagination__controls">
        <button type="button" disabled={page <= 1} onClick={() => setPage(page - 1)}>Previous</button>
        <button type="button" disabled={page >= pages} onClick={() => setPage(page + 1)}>Next</button>
      </div>
    </div>
  );
}

function Failed({ what, result }) {
  return <div className="ul-edu-empty">Couldn't load {what}. {result.error?.message} <button type="button" className="ul-btn ul-btn--ghost" onClick={() => result.refetch().catch(() => {})}>Retry</button></div>;
}

function RefundHistory() {
  const [page, setPage] = useState(1);
  const [status, setStatus] = useState("all");
  const history = useRpc(useCallback(() => refundsApi.history({ status, page, size: SIZE }), [status, page]));
  const rows = history.data?.rows || [];
  return (
    <section className="ul-card">
      <div className="ul-card__head"><h3>Decided refunds</h3>
        <select className="ul-edu-select" value={status} onChange={(e) => { setStatus(e.target.value); setPage(1); }} aria-label="Decision"><option value="all">All decisions</option><option value="approved">Approved</option><option value="rejected">Rejected</option></select>
      </div>
      {history.loading ? <div className="ul-edu-empty">Loading decided refunds…</div>
        : history.error ? <Failed what="decided refunds" result={history} />
        : !rows.length ? <div className="ul-edu-empty">No refund has been decided yet.</div>
        : <div className="ul-edu-table-scroll"><table className="ul-edu-table"><thead><tr><th>Request</th><th>Order</th><th>Student</th><th>Amount</th><th>Decision</th><th>Refund</th><th>Decided</th></tr></thead><tbody>{rows.map((r) => (
          <tr key={r.id}><td>{r.code}</td><td>{r.order_code || "—"}</td><td>{r.student_name}</td><td>{inr(r.amount_inr)}</td>
            <td>{r.status === "approved" ? "Approved" : "Rejected"}{r.note && <span className="ul-dsc-sub" title={r.note}>{r.note}</span>}</td>
            <td>{r.status === "approved" ? (GATEWAY[r.gateway_status] || r.gateway_status) : "—"}{r.gateway_error && <span className="ul-dsc-sub">{r.gateway_error}</span>}</td>
            <td>{date(r.decided_at)}<span className="ul-dsc-sub">{r.decided_by_name || ""}</span></td></tr>))}</tbody></table></div>}
      <Pager page={page} setPage={setPage} total={history.data?.total || 0} />
    </section>
  );
}

export default function PaymentOversight() {
  const [txPage, setTxPage] = useState(1);
  const [refundPage, setRefundPage] = useState(1);
  const [showHistory, setShowHistory] = useState(false);
  const [dialog, setDialog] = useState(null);   // {kind: "approve" | "reject", row}
  const [note, setNote] = useState("");
  const [busy, setBusy] = useState(false);
  const [toast, setToast] = useState(null);
  // Stable requests: inline arrows re-ran every fetch on every render.
  const tx = useRpc(useCallback(() => transactionsApi.list({ page: txPage, size: SIZE }), [txPage]));
  const stats = useRpc(useCallback(() => refundsApi.stats(), []));
  const pending = useRpc(useCallback(() => refundsApi.pending(refundPage, SIZE), [refundPage]));
  const rows = tx.data?.rows || []; const refunds = pending.data?.rows || [];
  const s = stats.data || {};

  const open = (kind, row) => { setNote(""); setDialog({ kind, row }); };
  const decide = async () => {
    const { kind, row } = dialog;
    if (kind === "reject" && note.trim().length < 3) return;
    setBusy(true);
    try {
      if (kind === "approve") {
        const r = await refundsApi.approve(row.id, note.trim());
        setToast({ message: `Approved ${r?.code || row.code} (${inr(r?.amount_inr ?? row.amount_inr)}). The money goes back when the payment gateway processes the refund.`, tone: "success" });
      } else {
        await refundsApi.reject(row.id, note.trim());
        setToast({ message: `Rejected ${row.code}. The student has been told why.`, tone: "success" });
      }
      setDialog(null);
      pending.refetch().catch(() => {});
      stats.refetch().catch(() => {});
    } catch (e) {
      setToast({ message: `Couldn't ${kind} ${row.code}: ${e.message}`, tone: "error" });
      if (e.code === "UL409") { setDialog(null); pending.refetch().catch(() => {}); }
    } finally {
      setBusy(false);
    }
  };

  return <div>
    <PageToast message={toast} onDone={() => setToast(null)} />
    <div className="ul-edu-header"><div><h2 className="ul-edu-header__title">Payment Oversight</h2><p className="ul-edu-header__subtitle">Monitor payments and decide refund requests.</p></div></div>
    <div className="ul-stats">
      <div className="ul-stat-card">Pending refunds <strong>{stats.loading ? "…" : s.pending_count ?? 0}</strong></div>
      <div className="ul-stat-card">Pending amount <strong>{stats.loading ? "…" : inr(s.pending_amount_inr)}</strong></div>
      <div className="ul-stat-card">Awaiting gateway <strong>{stats.loading ? "…" : s.awaiting_gateway ?? 0}</strong></div>
      <div className="ul-stat-card">Gateway failed <strong>{stats.loading ? "…" : s.gateway_failed ?? 0}</strong></div>
    </div>
    {stats.error && <Failed what="refund totals" result={stats} />}

    <section className="ul-card"><h3>Refund requests</h3>
      {pending.loading ? <div className="ul-edu-empty">Loading refund requests…</div>
        : pending.error ? <Failed what="refund requests" result={pending} />
        : !refunds.length ? <div className="ul-edu-empty">No pending refunds.</div>
        : <div className="ul-edu-table-scroll"><table className="ul-edu-table"><thead><tr><th>Request</th><th>Order</th><th>Student</th><th>Item</th><th>Reason</th><th>Amount</th><th>Requested</th><th /></tr></thead><tbody>{refunds.map((r) => (
          <tr key={r.id}><td>{r.code}<span className="ul-dsc-sub">{r.requested_by_role === "admin" ? "Raised by an admin" : "By the student"}</span></td>
            <td>{r.order_code || "—"}{r.paid_inr != null && <span className="ul-dsc-sub">Paid {inr(r.paid_inr)}</span>}</td>
            <td>{r.student_name}</td><td>{r.item_title}</td><td>{r.reason}</td><td>{inr(r.amount_inr)}</td><td>{date(r.requested_at)}</td>
            <td style={{ whiteSpace: "nowrap" }}>
              <button type="button" className="ul-btn ul-btn--primary" onClick={() => open("approve", r)}>Approve</button>{" "}
              <button type="button" className="ul-btn ul-btn--ghost" onClick={() => open("reject", r)}>Reject</button>
            </td></tr>))}</tbody></table></div>}
      <Pager page={refundPage} setPage={setRefundPage} total={pending.data?.total || 0} />
    </section>

    <section className="ul-card"><h3>Recent transactions</h3>
      {tx.loading ? <div className="ul-edu-empty">Loading payments…</div>
        : tx.error ? <Failed what="payments" result={tx} />
        : !rows.length ? <div className="ul-edu-empty">No payments yet.</div>
        : <div className="ul-edu-table-scroll"><table className="ul-edu-table"><thead><tr><th>Order</th><th>Date</th><th>Student</th><th>Series</th><th>Amount</th><th>Status</th></tr></thead><tbody>{rows.map((r) => (
          <tr key={r.id}><td>{r.order_code || r.txn_code}</td><td>{date(r.paid_at)}</td><td>{r.student_name}</td><td>{r.series_title}</td>
            <td>{inr(r.amount_inr)}{Number(r.refunded_inr) > 0 && <span className="ul-dsc-sub">{inr(r.refunded_inr)} refunded</span>}</td>
            <td>{STATUS[r.status] || r.status || "Paid"}</td></tr>))}</tbody></table></div>}
      <Pager page={txPage} setPage={setTxPage} total={tx.data?.total || 0} />
    </section>

    {showHistory ? <RefundHistory /> : <button type="button" className="ul-btn ul-btn--ghost" onClick={() => setShowHistory(true)}>Show decided refunds</button>}

    <ConfirmModal
      open={!!dialog}
      title={dialog?.kind === "approve" ? `Approve refund ${dialog?.row.code}?` : `Reject refund ${dialog?.row.code}?`}
      description={dialog?.kind === "approve"
        ? `${dialog?.row.student_name} asked for ${inr(dialog?.row.amount_inr)} back for "${dialog?.row.item_title}". Approving records your decision; the money is returned when the payment gateway processes it, and a full refund then ends the student's access.`
        : `${dialog?.row.student_name} will be told the request was declined, with your note.`}
      confirmLabel={busy ? "Saving…" : dialog?.kind === "approve" ? "Approve" : "Reject"}
      tone={dialog?.kind === "reject" ? "danger" : "default"}
      confirmDisabled={busy || (dialog?.kind === "reject" && note.trim().length < 3)}
      onConfirm={decide}
      onCancel={() => { if (!busy) setDialog(null); }}
    >
      <label className="ul-confirm-modal__field">{dialog?.kind === "reject" ? "Reason (sent to the student)" : "Note (optional, for admins)"}
        <textarea value={note} maxLength={1000} rows={3} onChange={(e) => setNote(e.target.value)} />
      </label>
      {dialog?.kind === "reject" && note.trim().length < 3 && <span className="ul-dsc-sub">Write at least 3 characters.</span>}
    </ConfirmModal>
  </div>;
}
