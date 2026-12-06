/** @vitest-environment jsdom */
// QA 29 Nov (20261130090000).
//   Bug 1  no explanation field for written questions (it read as a model answer)
//   Bug 2  a deleted account gets a message on sign-in
//   Bug 3  forgot password on a deleted account says so (no reset email)
//   Bug 4  sign-up with a deleted account's email explains instead of "already exists"
// The admin side (Deletion Requests removes the sign-in, Retry) is in
// tests/qa-nov11.test.jsx; the Users page warning is below.
import React from "react";
globalThis.React = React;
import "@testing-library/jest-dom/vitest";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";

const { rpc, auth, invoke } = vi.hoisted(() => ({
  rpc: vi.fn(async () => ({ data: null, error: null })),
  auth: {
    signInWithPassword: vi.fn(),
    resetPasswordForEmail: vi.fn(async () => ({ error: null })),
    signUp: vi.fn(),
    onAuthStateChange: () => ({ data: { subscription: { unsubscribe() {} } } }),
  },
  invoke: vi.fn(),
}));
vi.mock("../src/services/supabaseClient", () => ({
  supabase: { rpc: (...a) => rpc(...a), auth, functions: { invoke: (...a) => invoke(...a) } },
}));

import { deletedAccountMessage, login, register, requestPasswordReset } from "../src/auth/services/authApi";
import { questionPayload } from "../src/portals/admin/data/questionTypes";
import { QuestionEditor } from "../src/portals/admin/pages/TestSeriesWizardParts";
import UserManagement from "../src/portals/admin/pages/UserManagement";
import { isAuthUserGone } from "../supabase/functions/admin-delete-student/validate.ts";

beforeEach(() => {
  rpc.mockReset(); rpc.mockResolvedValue({ data: null, error: null });
  auth.signInWithPassword.mockReset(); auth.resetPasswordForEmail.mockClear(); auth.signUp.mockReset(); invoke.mockReset();
});
afterEach(() => cleanup());

const notice = (over = {}) => ({ data: { deleted: true, by_admin: true, email_free: true, ...over }, error: null });

describe("Bug 2: sign-in", () => {
  it("a deleted account: says an admin deleted it (and that the email can register again)", async () => {
    auth.signInWithPassword.mockResolvedValue({ data: null, error: { status: 400, message: "Invalid login credentials" } });
    rpc.mockResolvedValue(notice());
    await expect(login({ email: " riya@x.in ", password: "pw123456" })).rejects.toMatchObject({
      code: "account_deleted",
      message: "This account was deleted by the administrator, so it can no longer be used to sign in. You can create a new account with this email.",
    });
    expect(rpc).toHaveBeenCalledWith("public_account_notice", { p_email: "riya@x.in" });
  });

  it("a banned (only blocked) deleted account says so too, with a support pointer while the email isn't free", async () => {
    auth.signInWithPassword.mockResolvedValue({ data: null, error: { status: 400, code: "user_banned", message: "User is banned" } });
    rpc.mockResolvedValue(notice({ email_free: false }));
    await expect(login({ email: "riya@x.in", password: "x" })).rejects.toThrow(/deleted by the administrator.*Contact support/);
  });

  it("anything else keeps the usual message (wrong password, unknown email)", async () => {
    auth.signInWithPassword.mockResolvedValue({ data: null, error: { status: 400, message: "Invalid login credentials" } });
    rpc.mockResolvedValue({ data: { deleted: false }, error: null });
    await expect(login({ email: "a@x.in", password: "x" })).rejects.toThrow(/Unable to sign in/);
    rpc.mockRejectedValue(new Error("offline"));
    await expect(login({ email: "a@x.in", password: "x" })).rejects.toThrow(/Unable to sign in/);
  });

  it("the user's own deletion reads differently", () => {
    expect(deletedAccountMessage({ deleted: true, by_admin: false, email_free: true })).toMatch(/^This account has been deleted/);
  });
});

describe("Bug 3: forgot password", () => {
  it("a deleted account gets the message and no reset email", async () => {
    rpc.mockResolvedValue(notice());
    await expect(requestPasswordReset({ email: "riya@x.in" })).rejects.toThrow(/deleted by the administrator/);
    expect(auth.resetPasswordForEmail).not.toHaveBeenCalled();
  });
  it("other emails get the reset email as before", async () => {
    await requestPasswordReset({ email: "a@x.in" });
    expect(auth.resetPasswordForEmail).toHaveBeenCalledWith("a@x.in", expect.any(Object));
  });
});

describe("Bug 4: sign-up", () => {
  it("'already exists' for a deleted account's email explains it", async () => {
    auth.signUp.mockResolvedValue({ data: null, error: { status: 422, code: "user_already_exists", message: "User already registered" } });
    rpc.mockResolvedValue(notice({ email_free: false }));
    await expect(register({ email: "riya@x.in", password: "pw123456", fullName: "Riya" })).rejects.toThrow(/deleted by the administrator.*Contact support/);
  });
  it("2026-12-06: Auth refused the address, so it never says 'You can create a new account' (even if the notice says free)", async () => {
    auth.signUp.mockResolvedValue({ data: { user: { identities: [] }, session: null }, error: null });
    rpc.mockResolvedValue(notice({ email_free: true }));
    const err = await register({ email: "riya@x.in", password: "pw123456", fullName: "Riya" }).catch((e) => e);
    expect(err).toMatchObject({ code: "account_deleted", emailFree: false });
    expect(err.message).toMatch(/deleted by the administrator.*Contact support/);
    expect(err.message).not.toMatch(/create a new account/);
  });
  it("a live account still says 'already exists'", async () => {
    auth.signUp.mockResolvedValue({ data: { user: { identities: [] }, session: null }, error: null });
    await expect(register({ email: "a@x.in", password: "pw123456", fullName: "A" })).rejects.toThrow("An account with this email already exists. Log in instead.");
  });
  it("a freed email signs up normally", async () => {
    auth.signUp.mockResolvedValue({ data: { user: { id: "u2", identities: [{ provider: "email" }] }, session: null }, error: null });
    await expect(register({ email: "riya@x.in", password: "pw123456", fullName: "Riya" })).resolves.toMatchObject({ needsConfirmation: true });
  });
});

describe("Bug 1: no explanation for written questions", () => {
  it("the wizard's editor hides it for subjective, keeps it for MCQ", () => {
    const { unmount } = render(<QuestionEditor initial={{ wid: "q1", type: "subjective", text: "Explain", marks: 5, explanation: "" }} onSave={vi.fn()} onClose={vi.fn()} />);
    expect(screen.queryByText("Explanation (optional)")).toBeNull();
    expect(screen.queryByText(/model answer/i)).toBeNull();
    unmount();
    render(<QuestionEditor initial={{ wid: "q2", type: "mcq_single", text: "One?", marks: 4, explanation: "" }} onSave={vi.fn()} onClose={vi.fn()} />);
    expect(screen.getByText("Explanation (optional)")).toBeInTheDocument();
  });
  it("saving a written question clears an old explanation", () => {
    expect(questionPayload({ type: "long_answer", text: "Q", marks: 5, explanation: "Because." })).toMatchObject({ explanation: "" });
    expect(questionPayload({ type: "fill_blank", text: "Q", marks: 1, acceptedAnswer: "x", explanation: "Because." })).toMatchObject({ explanation: "Because." });
  });
});

describe("admin delete: an Auth failure is a warning with Retry", () => {
  it("shows the reason instead of 'deleted'", async () => {
    rpc.mockImplementation((name) => Promise.resolve(name === "list_students"
      ? { data: [{ row_data: { id: "s1", full_name: "Riya Sen", email: "r@x.in", status: "active" }, total_count: 1 }], error: null }
      : { data: { total: 1, active: 1, blocked: 0 }, error: null }));
    invoke.mockResolvedValue({ data: { deleted: true, authDeleted: false, authError: "The account is blocked, but its sign-in couldn't be removed (boom). Try again." }, error: null });
    render(<MemoryRouter><UserManagement /></MemoryRouter>);
    fireEvent.click(await screen.findByRole("button", { name: "Delete Riya Sen's account" }));
    const dialog = screen.getByRole("alertdialog");
    fireEvent.change(within(dialog).getByLabelText("Type DELETE to confirm"), { target: { value: "DELETE" } });
    await act(async () => { fireEvent.click(within(dialog).getByRole("button", { name: "Delete Account" })); });
    expect(await screen.findByText(/sign-in couldn't be removed \(boom\)/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Retry" })).toBeInTheDocument();
  });

  it("the function treats a user already gone from Auth as done", () => {
    expect(isAuthUserGone({ status: 404, message: "User not found" })).toBe(true);
    expect(isAuthUserGone({ code: "user_not_found" })).toBe(true);
    expect(isAuthUserGone({ status: 500, message: "Database error" })).toBe(false);
    expect(isAuthUserGone(null)).toBe(false);
  });
});
