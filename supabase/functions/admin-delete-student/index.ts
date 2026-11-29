// An admin deletes a student's or educator's account (QA 28 Nov, Bug 4;
// QA 29 Nov: educators, re-runs). Admin only.
// Body: { userId, confirm: "DELETE", reason? }   (validate.ts)
//   1. The caller must be a platform admin (requireAdmin, the caller's JWT).
//   2. adm_account_delete_by_admin (service role only, 20261130090000): checks
//      the admin again, refuses admins and yourself, records the deletion once
//      (a second run on a deleted account keeps that record), blocks a student
//      / suspends an educator, ends their sessions, audits.
//   3. Auth: auth.admin.deleteUser(id, true), a soft delete, which also scrambles
//      the email so the address can register again (rows in the lead's tables
//      stay for the retention job). Before it, the email is set to
//      deleted+<id>@deleted.invalid (best effort; Auth may refuse that domain).
//      If the delete fails the account is banned and the response says so
//      (authDeleted: false, authError), so the admin can run it again.
// Returns { deleted: true, userId, authDeleted, authError?, alreadyDeleted }.
// Errors: { error, field? } with 400 / 403 / 404 / 405 / 500.
import { clients, fail, json, options, requireAdmin } from "../_shared/auth.ts";
import { BAN_DURATION, tombstoneEmail } from "../delete-account/validate.ts";
import { AdminDeleteError, isAuthUserGone, statusForCode, validateAdminDeleteRequest } from "./validate.ts";

Deno.serve(async (req) => {
  const preflight = options(req); if (preflight) return preflight;
  try {
    if (req.method !== "POST") return json({ error: "Use POST" }, 405);
    const { userClient, admin } = clients(req);
    const caller = await requireAdmin(req, userClient);

    let body: unknown;
    try { body = await req.json(); } catch { body = null; }
    const request = validateAdminDeleteRequest(body);

    const { data: record, error: rpcError } = await admin.rpc("adm_account_delete_by_admin", {
      p_admin: caller.id, p_user: request.userId, p_reason: request.reason,
    });
    if (rpcError) throw new AdminDeleteError(rpcError.message, statusForCode(rpcError.code));
    const alreadyDeleted = Boolean((record as { already_deleted?: boolean } | null)?.already_deleted);

    const { data: target, error: getError } = await admin.auth.admin.getUserById(request.userId);
    if (getError && isAuthUserGone(getError)) {
      // already removed from Auth (an earlier run or a self-deletion): nothing left to do
      return json({ deleted: true, userId: request.userId, authDeleted: true, alreadyDeleted });
    }

    const { error: emailError } = await admin.auth.admin.updateUserById(request.userId, {
      email: tombstoneEmail(request.userId), email_confirm: true,
      user_metadata: { ...(target?.user?.user_metadata || {}), deleted: true },
    });
    if (emailError) console.error("admin-delete-student: tombstone email refused", emailError.message);

    const { error: deleteError } = await admin.auth.admin.deleteUser(request.userId, true);
    if (deleteError && !isAuthUserGone(deleteError)) {
      console.error("admin-delete-student: auth delete failed", deleteError.message);
      const { error: banError } = await admin.auth.admin.updateUserById(request.userId, { ban_duration: BAN_DURATION });
      if (banError) console.error("admin-delete-student: ban failed too", banError.message);
      return json({
        deleted: true, userId: request.userId, authDeleted: false, alreadyDeleted,
        authError: `The account is blocked, but its sign-in couldn't be removed (${deleteError.message}).${banError ? " The sign-in ban failed too." : " Sign-in is banned."} Try again.`,
      });
    }
    return json({ deleted: true, userId: request.userId, authDeleted: true, alreadyDeleted });
  } catch (error) {
    if (error instanceof AdminDeleteError) return json({ error: error.message, field: error.field }, error.status);
    return fail(error);
  }
});
