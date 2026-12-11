/** @vitest-environment jsdom */
import React from "react";
globalThis.React = React;
import "@testing-library/jest-dom/vitest";
import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { defaultRoomCode, displayNameFor, parseRoomCode } from "../src/services/hms/roomCode";

vi.mock("../src/services/supabaseClient", () => ({ supabase: { functions: { invoke: vi.fn() } } }));
vi.mock("../src/hooks/useAuth", () => ({ useAuth: () => ({ user: { id: "u1", name: "Asha Rao", email: "asha@example.com" } }) }));

describe("parseRoomCode", () => {
  it("accepts a plain code, any case, with spaces around it", () => {
    expect(parseRoomCode("  ABC-defg-hij ")).toBe("abc-defg-hij");
  });
  it("takes the code from a 100ms meeting link", () => {
    expect(parseRoomCode("https://school.app.100ms.live/meeting/abc-defg-hij")).toBe("abc-defg-hij");
    expect(parseRoomCode("https://school.app.100ms.live/meeting/abc-defg-hij/")).toBe("abc-defg-hij");
  });
  it("rejects anything else", () => {
    for (const bad of ["", null, "abc", "abc-defg", "https://example.com/", "not a link", "abc-defg-hij; drop"]) {
      expect(parseRoomCode(bad)).toBeNull();
    }
  });
});

describe("defaultRoomCode / displayNameFor", () => {
  const env = { VITE_HMS_TEACHER_ROOM_CODE: "tch-abcd-efg", VITE_HMS_STUDENT_ROOM_CODE: "stu-abcd-efg" };
  it("picks the code for the portal", () => {
    expect(defaultRoomCode("teacher", env)).toBe("tch-abcd-efg");
    expect(defaultRoomCode("student", env)).toBe("stu-abcd-efg");
    expect(defaultRoomCode("student", {})).toBe("");
  });
  it("uses the profile name, else the email name", () => {
    expect(displayNameFor({ name: "Asha Rao" })).toBe("Asha Rao");
    expect(displayNameFor({ name: "", email: "asha@example.com" })).toBe("asha");
    expect(displayNameFor(null)).toBe("Guest");
  });
});

describe("LiveClassRoom setup screen", () => {
  afterEach(cleanup);
  it("prefills the name and a code from the URL, and checks the code before joining", async () => {
    const { default: LiveClassRoom } = await import("../src/components/liveclass/LiveClassRoom");
    render(
      <MemoryRouter initialEntries={["/student/live-class?code=abc-defg-hij"]}>
        <LiveClassRoom portal="student" />
      </MemoryRouter>,
    );
    expect(screen.getByRole("heading", { name: "Join live class" })).toBeInTheDocument();
    expect(screen.getByLabelText("Your name")).toHaveValue("Asha Rao");
    const code = screen.getByLabelText(/Room code/);
    expect(code).toHaveValue("abc-defg-hij");
    fireEvent.change(code, { target: { value: "nope" } });
    fireEvent.click(screen.getByRole("button", { name: "Join class" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("Enter a room code like abc-defg-hij");
  });

  it("shows the teacher wording in the teacher portal", async () => {
    const { default: LiveClassRoom } = await import("../src/components/liveclass/LiveClassRoom");
    render(<MemoryRouter><LiveClassRoom portal="teacher" /></MemoryRouter>);
    expect(screen.getByRole("heading", { name: "Start your live class" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Start class" })).toBeInTheDocument();
  });
});
