// Create / edit a discount (create_discount, update_discount, get_discount;
// 20261206090300). Editing prefills every field from get_discount and sends
// all of them as the update patch. Rules mirror the server's checks so most
// mistakes show next to the form before a round trip.
import { useCallback, useState } from "react";
import { useRpc } from "../../hooks/useRpc";
import { discountsApi } from "../../services/discountsApi";
import { PageHeader, setFlash, useDiscountNavigate, useDiscountSearchParams, useToast } from "./DiscountsShared";
import { EMPTY_DISCOUNT_FORM as EMPTY, formFromDiscount, n, iso, validateDiscountForm } from "./discountForm";

// Paid test series for the "selected series" scope; loaded only when shown.
function SeriesPicker({ selected, onToggle, error }) {
  const series = useRpc(useCallback(() => discountsApi.seriesOptions(), []));
  const opts = series.data || [];
  return (
    <fieldset className={`ul-dsc-series${error ? " has-error" : ""}`}>
      <legend>Test series</legend>
      {series.loading ? <span className="ul-dsc-sub">Loading test series…</span>
        : series.error ? <span className="ul-dsc-err">Couldn't load test series. <button type="button" className="ul-btn ul-btn--ghost" onClick={() => series.refetch().catch(() => {})}>Retry</button></span>
        : !opts.length ? <span className="ul-dsc-sub">No paid test series yet.</span>
        : opts.map((s) => (
          <label key={s.id} className="ul-dsc-check"><input type="checkbox" checked={selected.includes(s.id)} onChange={() => onToggle(s.id)} /> {s.title} <span className="ul-dsc-sub">₹{s.price}</span></label>
        ))}
      {error && <span className="ul-dsc-err">{error}</span>}
    </fieldset>
  );
}

export default function CreateDiscount() {
  const [params] = useDiscountSearchParams(); const id = params.get("edit"); const navigate = useDiscountNavigate();
  // Stable request: an inline arrow re-ran the fetch on every render.
  const detail = useRpc(useCallback(() => discountsApi.get(id), [id]), { immediate: !!id });
  const d = detail.data;
  if (id && detail.loading) return <div className="ul-edu-empty">Loading discount…</div>;
  if (id && detail.error) return <div className="ul-edu-empty">Couldn't load this discount. {detail.error.message} <button type="button" className="ul-btn ul-btn--ghost" onClick={() => detail.refetch().catch(() => {})}>Retry</button></div>;
  if (id && !d) return <div className="ul-edu-empty">This discount doesn't exist any more. <button type="button" className="ul-btn ul-btn--ghost" onClick={() => navigate("/admin/discounts")}>Back to discounts</button></div>;
  // The editor mounts once the discount has loaded, so the form starts prefilled
  // (the edit form used to open empty).
  return <DiscountEditor key={d?.id || "new"} id={id} d={id ? d : null} navigate={navigate} />;
}

function DiscountEditor({ id, d, navigate }) {
  const [form, setForm] = useState(() => (d ? formFromDiscount(d) : EMPTY));
  const [errors, setErrors] = useState({});
  const [saving, setSaving] = useState(false);
  const [, setToast, toastEl] = useToast();
  const set = (k) => (e) => setForm((f) => ({ ...f, [k]: e.target.value }));
  const used = d ? Number(d.used_count || 0) + Number(d.reserved_count || 0) : 0;
  const archived = d?.stored_status === "archived";

  const save = async (activate) => {
    const e = validateDiscountForm(form);
    setErrors(e);
    if (Object.keys(e).length) { setToast({ message: "Check the highlighted fields.", tone: "warning" }); return; }
    const pct = form.offerType === "percentage";
    setSaving(true);
    try {
      if (id) {
        await discountsApi.update(id, {
          name: form.name.trim(), description: form.description.trim(), coupon_code: form.couponCode.trim().toUpperCase(),
          offer_type: form.offerType, value: n(form.value), ...(pct ? { max_discount_inr: n(form.maxDiscount) } : {}),
          min_purchase_inr: n(form.minPurchase) ?? 0, usage_limit: n(form.usageLimit), per_user_limit: n(form.perUserLimit),
          starts_at: iso(form.startsAt), expires_at: iso(form.expiresAt), scope: form.scope,
          series_ids: form.scope === "selected_series" ? form.seriesIds : [],
        });
        setFlash(`Saved changes to "${form.name.trim()}".`);
      } else {
        await discountsApi.create({
          name: form.name.trim(), couponCode: form.couponCode.trim().toUpperCase(), offerType: form.offerType, value: n(form.value),
          maxDiscount: pct ? n(form.maxDiscount) : null, minPurchase: n(form.minPurchase) ?? 0,
          usageLimit: n(form.usageLimit), perUserLimit: n(form.perUserLimit),
          startsAt: iso(form.startsAt), expiresAt: iso(form.expiresAt), scope: form.scope,
          seriesIds: form.scope === "selected_series" ? form.seriesIds : [], description: form.description.trim(), activate,
        });
        setFlash(activate ? `Discount "${form.name.trim()}" created and active.` : `Discount "${form.name.trim()}" saved as inactive.`);
      }
      navigate("/admin/discounts");
    } catch (err) {
      setToast({ message: `Couldn't save the discount: ${err.message}`, tone: "error" });
      if (err.code === "UL409" && /coupon code/i.test(err.message)) setErrors((x) => ({ ...x, couponCode: err.message }));
    } finally {
      setSaving(false);
    }
  };

  const field = (key, label, input, hint) => (
    <label className={errors[key] ? "has-error" : undefined}>{label}{input}{errors[key] ? <span className="ul-dsc-err">{errors[key]}</span> : hint ? <span className="ul-dsc-sub">{hint}</span> : null}</label>
  );
  const toggleSeries = (sid) => setForm((f) => ({ ...f, seriesIds: f.seriesIds.includes(sid) ? f.seriesIds.filter((x) => x !== sid) : [...f.seriesIds, sid] }));

  return (
    <div>
      {toastEl}
      <PageHeader title={id ? `Edit discount ${d?.code || ""}` : "Create discount"} subtitle="Discounts apply to paid test series. Amounts are in rupees." />
      {archived && <p className="ul-dsc-err">This discount is archived. Restore it from Manage Discounts before editing.</p>}
      <div className="ul-card ul-dsc-form">
        {field("name", "Name", <input value={form.name} maxLength={120} onChange={set("name")} />)}
        {field("couponCode", "Coupon code", <input value={form.couponCode} maxLength={20} disabled={id && used > 0} onChange={(e) => setForm((f) => ({ ...f, couponCode: e.target.value.toUpperCase() }))} />,
          id && used > 0 ? "The code can't change after it has been used." : "Students type this at checkout.")}
        {field("offerType", "Offer type", <select value={form.offerType} onChange={set("offerType")}><option value="percentage">Percentage off</option><option value="fixed">Fixed amount off (₹)</option></select>)}
        {field("value", form.offerType === "percentage" ? "Percent off" : "Amount off (₹)", <input type="number" min="0" step="0.01" value={form.value} onChange={set("value")} />)}
        {form.offerType === "percentage" && field("maxDiscount", "Maximum discount (₹)", <input type="number" min="0" step="0.01" value={form.maxDiscount} onChange={set("maxDiscount")} />, "Optional cap on the rupee discount.")}
        {field("minPurchase", "Minimum purchase (₹)", <input type="number" min="0" step="0.01" value={form.minPurchase} onChange={set("minPurchase")} />, "Optional. The series price must be at least this.")}
        {field("usageLimit", "Total uses", <input type="number" min="1" step="1" value={form.usageLimit} onChange={set("usageLimit")} />, "Empty = unlimited.")}
        {field("perUserLimit", "Uses per student", <input type="number" min="1" step="1" value={form.perUserLimit} onChange={set("perUserLimit")} />)}
        {field("startsAt", "Starts", <input type="datetime-local" value={form.startsAt} onChange={set("startsAt")} />, "Empty = now.")}
        {field("expiresAt", "Expires", <input type="datetime-local" value={form.expiresAt} onChange={set("expiresAt")} />, "Empty = never.")}
        {field("scope", "Applies to", <select value={form.scope} onChange={set("scope")}><option value="all_test_series">All paid test series</option><option value="selected_series">Selected test series</option></select>)}
        {form.scope === "selected_series" && <SeriesPicker selected={form.seriesIds} onToggle={toggleSeries} error={errors.seriesIds} />}
        {field("description", "Description", <textarea value={form.description} maxLength={1000} onChange={set("description")} />, "Optional, for admins.")}
        <div className="ul-rh-header-actions">
          <button type="button" className="ul-btn ul-btn--primary" disabled={saving || archived} onClick={() => save(true)}>{saving ? "Saving…" : id ? "Save changes" : "Create and activate"}</button>
          {!id && <button type="button" className="ul-btn ul-btn--ghost" disabled={saving} onClick={() => save(false)}>Save as inactive</button>}
          <button type="button" className="ul-btn ul-btn--ghost" disabled={saving} onClick={() => navigate("/admin/discounts")}>Cancel</button>
        </div>
      </div>
    </div>
  );
}
