import { callRpc, listResult } from "./adminApi";
import { invokeFunction } from "../../../services/edgeFunctions";
import { mapDeletionRequest } from "../../../services/accountDeletionApi";

// Admin side of delete-account requests (QA #21, 20261111090000).
export const accountDeletionsApi = {
  list: async ({ status = "pending", search = "", page = 1, size = 8 } = {}) => {
    const result = listResult(await callRpc("list_account_deletion_requests", {
      p_status: status, p_search: search.trim() || null, p_page: page, p_size: size,
    }));
    return { ...result, rows: result.rows.map(mapDeletionRequest) };
  },
  // Approving blocks the account in SQL; the Auth-level ban follows (set-user-ban).
  resolve: async (id, decision, note) => mapDeletionRequest(await callRpc("resolve_account_deletion_request", {
    p_id: id, p_decision: decision, p_note: note?.trim() || null,
  })),
  ban: (userId, reason) => invokeFunction("set-user-ban", { userId, ban: true, reason: reason || null }),
  // QA 29 Nov: approving deletes the account for real (admin-delete-student):
  // the sign-in is removed and the email freed, not only banned. Safe to run
  // again on an approved request (it finishes a deletion that only banned).
  // -> { authDeleted, authError? }
  removeSignIn: (userId, reason) => invokeFunction("admin-delete-student", { userId, confirm: "DELETE", reason: reason || null }),
  // 2026-12-06: whether the address can register again, checked rather than
  // assumed: true only when no Auth user holds it any more (public_account_notice,
  // 20261130100000). false = still taken; null = couldn't tell.
  emailFree: async (email) => {
    if (!email) return null;
    try {
      const notice = await callRpc("public_account_notice", { p_email: String(email).trim() });
      return Boolean(notice?.deleted && notice?.email_free);
    } catch {
      return null;
    }
  },
};

export default accountDeletionsApi;
