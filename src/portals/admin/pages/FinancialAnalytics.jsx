// Financial Analytics (get_financial_analytics, 20261206090300). Gross = what
// students were charged in the range (GST included; a sale refunded later still
// counts); refunds = refunds the gateway processed in the range; net = gross -
// refunds - payouts paid.
import { useCallback, useState } from "react";
import { useRpc } from "../hooks/useRpc";
import { financialApi } from "../services/financialApi";
import "./FinancialAnalytics.css";

const inr = (n) => `₹${Number(n || 0).toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

export default function FinancialAnalytics() {
  const [range, setRange] = useState("last_30_days"); const result = useRpc(useCallback(() => financialApi.analytics(range), [range]));   // stable: no refetch on every render
  const d = result.data || {}; const trend = d.trend || []; const perf = d.payment_performance || {};
  const empty = !Number(d.transactions) && !Number(d.refunds_inr) && !Number(d.payouts_paid_inr);
  return <div className="ul-fin-page"><div className="ul-dash-welcome ul-fin-welcome"><div><h2 className="ul-dash-welcome__title">Financial Analytics</h2><p className="ul-dash-welcome__subtitle">Revenue, payouts and refund performance.</p></div><select value={range} onChange={(e) => setRange(e.target.value)} aria-label="Range"><option value="last_7_days">Last 7 days</option><option value="last_30_days">Last 30 days</option><option value="last_90_days">Last 90 days</option><option value="all_time">All time</option></select></div>
    {result.loading ? <div className="ul-edu-empty">Loading financial analytics…</div>
      : result.error ? <div className="ul-edu-empty">Couldn't load financial analytics. {result.error.message} <button type="button" className="ul-btn ul-btn--ghost" onClick={() => result.refetch().catch(() => {})}>Retry</button></div>
      : <>
        <div className="ul-stats ul-fin-stats">
          <div className="ul-stat-card">Gross revenue <strong>{inr(d.gross_revenue_inr)}</strong></div>
          <div className="ul-stat-card">Refunds <strong>{inr(d.refunds_inr)}</strong></div>
          <div className="ul-stat-card">Payouts paid <strong>{inr(d.payouts_paid_inr)}</strong></div>
          <div className="ul-stat-card">Net revenue <strong>{inr(d.net_revenue_inr)}</strong></div>
        </div>
        <div className="ul-stats ul-fin-stats">
          <div className="ul-stat-card">Transactions <strong>{d.transactions ?? 0}</strong></div>
          <div className="ul-stat-card">GST collected <strong>{inr(d.gst_inr)}</strong></div>
          <div className="ul-stat-card">Platform fees <strong>{inr(d.platform_fees_inr)}</strong></div>
          <div className="ul-stat-card">Educator earnings <strong>{inr(d.educator_earnings_inr)}</strong></div>
          <div className="ul-stat-card">Pending payouts <strong>{inr(d.pending_payouts_inr)}</strong></div>
          <div className="ul-stat-card">Payment success <strong>{perf.success_rate_pct == null ? "—" : `${perf.success_rate_pct}%`}</strong>{perf.attempts ? <span className="ul-dsc-sub">{perf.successful} of {perf.attempts} attempts</span> : null}</div>
        </div>
        <section className="ul-card"><h3>Revenue trend</h3>{empty ? <div className="ul-edu-empty">No payments, refunds or payouts in this period.</div> : <div className="ul-edu-table-scroll"><table className="ul-edu-table"><thead><tr><th>Period</th><th>Revenue</th><th>Refunds</th><th>Payouts</th><th>Net</th><th>Transactions</th></tr></thead><tbody>{trend.length ? trend.map((r) => <tr key={r.bucket}><td>{r.bucket}</td><td>{inr(r.revenue_inr)}</td><td>{inr(r.refunds_inr)}</td><td>{inr(r.payouts_inr)}</td><td>{inr(r.net_inr)}</td><td>{r.transactions ?? 0}</td></tr>) : <tr><td colSpan="6">No trend data.</td></tr>}</tbody></table></div>}</section>
      </>}
  </div>;
}
