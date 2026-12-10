// Transaction History: the paid ledger (list_transactions,
// get_transaction_stats, export_transactions; 20261206090300). Amounts are
// what the student was charged, GST included. Exports are recorded with log_export.
import { useCallback, useEffect, useState } from "react";
import { useRpc } from "../hooks/useRpc";
import { transactionsApi } from "../services/transactionsApi";
import PageToast from "../../../components/feedback/Toast";
import "../components/AdminChrome.css";
import "./AdminDashboard.css";
import "./TransactionHistory.css";

const SIZE = 10;
const inr = (n) => `₹${Number(n || 0).toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
const STATUS = { paid: "Paid", partially_refunded: "Partly refunded", refunded: "Refunded" };
const METHOD = { upi: "UPI", card: "Card", netbanking: "Net banking", wallet: "Wallet", other: "Other" };
const cell = (v) => { const t = String(v ?? ""); return /[",\n]/.test(t) ? `"${t.replace(/"/g, '""')}"` : t; };

export default function TransactionHistory() {
  const [search, setSearch] = useState(""); const [page, setPage] = useState(1); const [sort, setSort] = useState("newest");
  const [exporting, setExporting] = useState(false); const [toast, setToast] = useState(null);
  // Stable requests on the debounced search: inline arrows re-ran both fetches
  // on every render (and on every keystroke, besides the debounced refetch).
  const [debouncedSearch, setDebouncedSearch] = useState("");
  useEffect(() => { const t = setTimeout(() => { setDebouncedSearch(search); setPage(1); }, 300); return () => clearTimeout(t); }, [search]);
  const result = useRpc(useCallback(() => transactionsApi.list({ search: debouncedSearch, page, sort, size: SIZE }), [debouncedSearch, page, sort]));
  const stats = useRpc(useCallback(() => transactionsApi.stats({ search: debouncedSearch }), [debouncedSearch]));
  const rows = result.data?.rows || []; const total = result.data?.total || 0; const pages = Math.max(1, Math.ceil(total / SIZE));
  const s = stats.data || {};

  const exportCsv = async () => {
    setExporting(true);
    try {
      const data = (await transactionsApi.export({ search: debouncedSearch, sort })) || [];
      if (!data.length) { setToast({ message: "No transactions to export.", tone: "info" }); return; }
      const head = ["Order", "Paid at", "Student", "Email", "Test series", "Educator", "List price (₹)", "Discount (₹)", "Coupon", "Paid (₹)", "Method", "Gateway payment id"];
      const lines = [head, ...data.map((r) => [r.transaction_id, r.paid_at, r.student, r.student_email, r.test_series, r.educator, r.list_price_inr, r.discount_inr, r.coupon, r.amount_inr, r.method, r.gateway_payment_id])];
      const url = URL.createObjectURL(new Blob([lines.map((l) => l.map(cell).join(",")).join("\n")], { type: "text/csv;charset=utf-8;" }));
      const a = document.createElement("a"); a.href = url; a.download = "transactions.csv"; a.click();
      setTimeout(() => URL.revokeObjectURL(url), 500);
      transactionsApi.logExport({ search: debouncedSearch || null, sort }, data.length).catch(() => {});
      setToast({ message: `Exported ${data.length} transaction${data.length === 1 ? "" : "s"}.`, tone: "success" });
    } catch (e) {
      setToast({ message: `Couldn't export transactions: ${e.message}`, tone: "error" });
    } finally {
      setExporting(false);
    }
  };

  return <div>
    <PageToast message={toast} onDone={() => setToast(null)} />
    <div className="ul-edu-header"><div><h2 className="ul-edu-header__title">Transaction History</h2><p className="ul-edu-header__subtitle">Search the paid transaction ledger. Amounts include GST.</p></div>
      <button type="button" className="ul-btn ul-btn--ghost" disabled={exporting || !total} onClick={exportCsv}>{exporting ? "Exporting…" : "Export CSV"}</button></div>
    <div className="ul-edu-toolbar"><input placeholder="Search transaction, student, educator or series…" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search transactions" /><select value={sort} onChange={(e) => { setSort(e.target.value); setPage(1); }} aria-label="Sort"><option value="newest">Newest</option><option value="oldest">Oldest</option><option value="amount_desc">Highest amount</option><option value="amount_asc">Lowest amount</option></select></div>
    {stats.error ? <div className="ul-edu-empty">Couldn't load the totals. {stats.error.message} <button type="button" className="ul-btn ul-btn--ghost" onClick={() => stats.refetch().catch(() => {})}>Retry</button></div>
      : <div className="ul-stats"><div className="ul-stat-card">Revenue <strong>{stats.loading ? "…" : inr(s.total_revenue_inr)}</strong></div><div className="ul-stat-card">Transactions <strong>{stats.loading ? "…" : s.total_transactions ?? 0}</strong></div><div className="ul-stat-card">Average <strong>{stats.loading ? "…" : inr(s.avg_value_inr)}</strong></div><div className="ul-stat-card">Refunded <strong>{stats.loading ? "…" : inr(s.refunded_inr)}</strong></div></div>}
    <div className="ul-card ul-edu-table-card">{result.loading ? <div className="ul-edu-empty">Loading transactions…</div>
      : result.error ? <div className="ul-edu-empty">Couldn't load transactions. {result.error.message} <button type="button" className="ul-btn ul-btn--ghost" onClick={() => result.refetch().catch(() => {})}>Retry</button></div>
      : !rows.length ? <div className="ul-edu-empty">{debouncedSearch ? "No transactions match this search." : "No paid transactions yet."}</div>
      : <div className="ul-edu-table-scroll"><table className="ul-edu-table"><thead><tr><th>Transaction</th><th>Date</th><th>Student</th><th>Series</th><th>Educator</th><th>Method</th><th>Amount</th><th>Status</th></tr></thead><tbody>{rows.map((r) => (
        <tr key={r.id}><td>{r.txn_code}</td><td>{r.paid_at ? new Date(r.paid_at).toLocaleDateString("en-IN") : "—"}</td><td>{r.student_name}</td><td>{r.series_title}</td><td>{r.educator_name || "—"}</td>
          <td>{METHOD[r.method] || r.method || "—"}</td><td>{inr(r.amount_inr)}{Number(r.refunded_inr) > 0 && <span className="ul-dsc-sub">{inr(r.refunded_inr)} refunded</span>}</td><td>{STATUS[r.status] || r.status || "Paid"}</td></tr>))}</tbody></table></div>}
    </div>
    {total > SIZE && <div className="ul-edu-pagination"><span className="ul-edu-pagination__info">Page {page} of {pages}</span><div className="ul-edu-pagination__controls"><button type="button" className="ul-btn ul-btn--ghost" disabled={page <= 1} onClick={() => setPage(page - 1)}>Previous</button><button type="button" className="ul-btn ul-btn--ghost" disabled={page >= pages} onClick={() => setPage(page + 1)}>Next</button></div></div>}
  </div>;
}
