// Pure helpers for the discount pages (form <-> get_discount JSON, history
// text). Kept out of the .jsx files so they can be unit tested.
import { fmtDateTime, inr, toLocalInput } from "./DiscountsShared";

export const EMPTY_DISCOUNT_FORM = {
  name: "", couponCode: "", offerType: "percentage", value: "", maxDiscount: "", minPurchase: "",
  usageLimit: "", perUserLimit: "1", startsAt: "", expiresAt: "", scope: "all_test_series", seriesIds: [], description: "",
};

export function formFromDiscount(d) {
  if (!d) return EMPTY_DISCOUNT_FORM;
  return {
    name: d.name || "", couponCode: d.coupon_code || "", offerType: d.offer_type || "percentage",
    value: d.value != null ? String(d.value) : "",
    maxDiscount: d.max_discount_inr != null ? String(d.max_discount_inr) : "",
    minPurchase: d.min_purchase_inr ? String(d.min_purchase_inr) : "",
    usageLimit: d.usage_limit != null ? String(d.usage_limit) : "",
    perUserLimit: String(d.per_user_limit ?? 1),
    startsAt: toLocalInput(d.starts_at), expiresAt: toLocalInput(d.expires_at),
    scope: d.scope || "all_test_series", seriesIds: Array.isArray(d.series_ids) ? d.series_ids : [],
    description: d.description || "",
  };
}

export const n = (v) => (v === "" || v == null ? null : Number(v));
export const iso = (v) => (v ? new Date(v).toISOString() : null);

export function validateDiscountForm(f) {
  const e = {};
  if (f.name.trim().length < 2 || f.name.trim().length > 120) e.name = "Enter a name of 2 to 120 characters.";
  if (!/^[A-Z0-9_-]{3,20}$/.test(f.couponCode.trim().toUpperCase())) e.couponCode = "3 to 20 letters, digits, - or _.";
  const v = n(f.value);
  if (v == null || !(v > 0)) e.value = "Enter a value above 0.";
  else if (f.offerType === "percentage" && v > 100) e.value = "A percentage can't be more than 100.";
  if (f.offerType === "percentage" && f.maxDiscount !== "" && !(n(f.maxDiscount) > 0)) e.maxDiscount = "Enter an amount above 0, or leave it empty.";
  if (f.minPurchase !== "" && !(n(f.minPurchase) >= 0)) e.minPurchase = "Can't be negative.";
  if (f.usageLimit !== "" && !(Number.isInteger(n(f.usageLimit)) && n(f.usageLimit) >= 1)) e.usageLimit = "A whole number of at least 1, or empty for unlimited.";
  if (!(Number.isInteger(n(f.perUserLimit)) && n(f.perUserLimit) >= 1)) e.perUserLimit = "A whole number of at least 1.";
  if (f.expiresAt && new Date(f.expiresAt) <= (f.startsAt ? new Date(f.startsAt) : new Date())) e.expiresAt = "Expiry must be after the start.";
  if (f.scope === "selected_series" && !f.seriesIds.length) e.seriesIds = "Select at least one test series.";
  return e;
}

export const DISCOUNT_EVENTS = {
  created: "Created", edited: "Edited", activated: "Activated", deactivated: "Deactivated",
  archived: "Archived", restored: "Restored", redeemed: "Coupon used", released: "Coupon use refunded",
};
const LABELS = {
  name: "name", description: "description", coupon_code: "coupon code", offer_type: "offer type", value: "value",
  max_discount_inr: "maximum discount", min_purchase_inr: "minimum purchase", usage_limit: "usage limit",
  per_user_limit: "per-student limit", starts_at: "start", expires_at: "expiry", scope: "applies to", series_ids: "test series",
  stored_status: "status",
};
const show = (v) => (v == null || v === "" ? "none" : Array.isArray(v) ? `${v.length} selected` : /^\d{4}-\d\d-\d\dT/.test(String(v)) ? fmtDateTime(v) : String(v));

export function describeEvent(e) {
  const d = e.detail || {};
  if (e.event_type === "redeemed" || e.event_type === "released") {
    const base = `${e.student_name || "A student"} · ${d.series_title || "test series"} · ${inr(d.order_amount_inr)} → ${inr(d.final_amount_inr)}`;
    return e.event_type === "released" && e.note ? `${base} (${e.note})` : base;
  }
  if (e.event_type === "edited") {
    const parts = Object.entries(d).filter(([key]) => LABELS[key]).map(([key, c]) => `${LABELS[key]}: ${show(c?.from)} → ${show(c?.to)}`);
    return parts.length ? parts.join("; ") : "No visible change";
  }
  if (d.from || d.to) return `${d.from || "—"} → ${d.to || "—"}${e.note ? ` · ${e.note}` : ""}`;
  return e.note || "—";
}
