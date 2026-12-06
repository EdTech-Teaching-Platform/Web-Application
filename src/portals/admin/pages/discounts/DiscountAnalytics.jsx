// Detailed discount reports: by test series and offer type, and the
// redemptions export (get_discount_analytics / export_discount_redemptions,
// 20261206090300). Exports are recorded with log_export, as on the other pages.
import { useCallback, useState } from "react";
import { useRpc } from "../../hooks/useRpc";
import { discountsApi } from "../../services/discountsApi";
import { BarList, dayRange, exportCsv, fmtDateTime, inr, useToast } from "./DiscountsShared";

const OFFER = { percentage: "Percentage off", fixed: "Fixed amount off" };

export default function DiscountAnalytics() {
  const [days, setDays] = useState(30);
  const [exporting, setExporting] = useState(false);
  const [, setToast, toastEl] = useToast();
  const { from, to } = dayRange(days);
  // Stable request (date strings): an inline arrow re-ran the fetch on every render.
  const result = useRpc(useCallback(() => discountsApi.analytics(from, to), [from, to]));
  const data = result.data || {}; const k = data.kpis || {};

  const exportRedemptions = async () => {
    setExporting(true);
    try {
      const rows = (await discountsApi.exportRedemptions(from, to)) || [];
      if (!rows.length) { setToast({ message: "No redemptions in this period to export.", tone: "info" }); return; }
      exportCsv(`discount-redemptions-${from}-to-${to}.csv`, [
        ["Discount", "Name", "Coupon", "Student", "Test series", "Order (₹)", "Discount (₹)", "Paid (₹)", "Status", "Redeemed at"],
        ...rows.map((r) => [r.code, r.name, r.coupon_code, r.student, r.series, r.order_amount_inr, r.discount_amount_inr, r.final_amount_inr, r.status, fmtDateTime(r.redeemed_at)]),
      ]);
      discountsApi.logExport("discount-redemptions", { from, to }, rows.length).catch(() => {});
      setToast({ message: `Exported ${rows.length} redemption${rows.length === 1 ? "" : "s"}.`, tone: "success" });
    } catch (e) {
      setToast({ message: `Couldn't export redemptions: ${e.message}`, tone: "error" });
    } finally {
      setExporting(false);
    }
  };

  return (
    <section className="ul-card">
      {toastEl}
      <div className="ul-card__head">
        <h3>Discount reports</h3>
        <div className="ul-rh-header-actions">
          <select className="ul-edu-select" value={days} onChange={(e) => setDays(Number(e.target.value))} aria-label="Report period">
            <option value="7">Last 7 days</option><option value="30">Last 30 days</option><option value="90">Last 90 days</option>
          </select>
          <button type="button" className="ul-btn ul-btn--ghost" disabled={exporting} onClick={exportRedemptions}>{exporting ? "Exporting…" : "Export redemptions"}</button>
        </div>
      </div>
      {result.loading ? <div className="ul-edu-empty">Loading reports…</div>
        : result.error ? <div className="ul-edu-empty">Couldn't load the reports. {result.error.message} <button type="button" className="ul-btn ul-btn--ghost" onClick={() => result.refetch().catch(() => {})}>Retry</button></div>
        : (
          <>
            <div className="ul-stats">
              <div className="ul-stat-card">Redemptions <strong>{k.redemptions ?? 0}</strong></div>
              <div className="ul-stat-card">Discount given <strong>{inr(k.discount_given_inr)}</strong></div>
              <div className="ul-stat-card">Revenue after discount <strong>{inr(k.revenue_after_discount_inr)}</strong></div>
              <div className="ul-stat-card">Average discount <strong>{inr(k.avg_discount_inr)}</strong></div>
            </div>
            <div className="ul-dov-row">
              <section className="ul-dov-card">
                <header className="ul-dov-card__head"><div><h4>By test series</h4><p>Redemptions and discount given</p></div></header>
                <BarList rows={(data.by_series || []).map((s) => ({ label: s.title || "Deleted series", sub: `${inr(s.discount_inr)} given`, value: Number(s.redemptions || 0) }))}
                  empty="No coupon was redeemed in this period." />
              </section>
              <section className="ul-dov-card">
                <header className="ul-dov-card__head"><div><h4>By offer type</h4><p>Redemptions and discount given</p></div></header>
                <BarList rows={(data.by_offer_type || []).map((s) => ({ label: OFFER[s.offer_type] || s.offer_type, sub: `${inr(s.discount_inr)} given`, value: Number(s.redemptions || 0) }))}
                  empty="No coupon was redeemed in this period." />
              </section>
            </div>
          </>
        )}
    </section>
  );
}
