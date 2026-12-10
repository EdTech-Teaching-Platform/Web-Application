/** @vitest-environment jsdom */
import React from "react";
globalThis.React = React;
import "@testing-library/jest-dom/vitest";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { selectLocalPeer, selectPollsMap } from "@100mslive/hms-video-store";
import {
  buildPoll, correctOption, isBeRightBack, isReaction, myAnswer, optionResults, peerMetadata, REACTION_TYPE, withBeRightBack,
} from "../src/services/hms/classExtras";

// A fake 100ms store and actions for the components.
const state = { polls: [], localPeer: { id: "me", name: "Asha" } };
// Stable map, like the real store: rebuilt only when the test sets state.polls.
let pollsMap = {};
const setPolls = (list) => { state.polls = list; pollsMap = Object.fromEntries(list.map((p) => [p.id, p])); };
const actions = {
  interactivityCenter: {
    getPolls: vi.fn().mockResolvedValue([]),
    startPoll: vi.fn().mockResolvedValue(),
    stopPoll: vi.fn().mockResolvedValue(),
    addResponsesToPoll: vi.fn().mockResolvedValue(),
    fetchLeaderboard: vi.fn().mockResolvedValue({ entries: [] }),
  },
};
vi.mock("../src/services/hms/hmsClient", () => ({
  hmsActions: () => actions,
  useHmsStore: (selector) => {
    if (selector === selectPollsMap) return pollsMap;
    if (selector === selectLocalPeer) return state.localPeer;
    return undefined;
  },
}));

afterEach(cleanup);

describe("polls and quizzes: building one", () => {
  it("checks the question and options", () => {
    expect(buildPoll({ question: "Hi", options: ["a", "b"] }).error).toMatch(/question/);
    expect(buildPoll({ question: "Clear?", options: ["Yes", ""] }).error).toMatch(/two options/);
    expect(buildPoll({ question: "Clear?", options: ["Yes", "yes"] }).error).toMatch(/different/);
    expect(buildPoll({ type: "quiz", question: "2 + 2?", options: ["3", "4"], correct: null }).error).toMatch(/correct answer/);
  });

  it("makes a single-choice poll", () => {
    const { params } = buildPoll({ question: " Did you follow? ", options: ["Yes", " No ", ""] });
    expect(params).toEqual({
      title: "Did you follow?", type: "poll",
      questions: [{ text: "Did you follow?", type: "single-choice", skippable: false, options: [{ text: "Yes" }, { text: "No" }] }],
    });
  });

  it("marks the right quiz answer even when a blank option came before it", () => {
    const { params } = buildPoll({ type: "quiz", question: "2 + 2?", options: ["3", "", "4"], correct: 2 });
    expect(params.type).toBe("quiz");
    expect(params.questions[0].options).toEqual([{ text: "3", isCorrectAnswer: false }, { text: "4", isCorrectAnswer: true }]);
  });

  it("works out results, your answer and the correct option", () => {
    const q = { options: [{ index: 1, text: "A", voteCount: 3 }, { index: 2, text: "B", voteCount: 1 }], responses: [{ peer: { peerid: "me" }, option: 2 }], answer: { option: 1 } };
    expect(optionResults(q)).toEqual([{ index: 1, text: "A", votes: 3, percent: 75 }, { index: 2, text: "B", votes: 1, percent: 25 }]);
    expect(myAnswer(q, "me")).toBe(2);
    expect(myAnswer(q, "someone-else")).toBeNull();
    expect(correctOption(q)).toBe(1);
    expect(optionResults({ options: [{ index: 1, text: "A" }] })[0].percent).toBe(0);
  });
});

describe("be right back and reactions", () => {
  it("keeps other metadata when switching be right back", () => {
    const peer = { metadata: JSON.stringify({ name: "x" }) };
    expect(isBeRightBack(peer)).toBe(false);
    const meta = withBeRightBack(peer, true);
    expect(JSON.parse(meta)).toEqual({ name: "x", isBRBOn: true });
    expect(isBeRightBack({ metadata: meta })).toBe(true);
    expect(peerMetadata({ metadata: "not json" })).toEqual({});
  });

  it("only treats known emoji of the reaction type as reactions", () => {
    expect(isReaction({ type: REACTION_TYPE, message: "👍" })).toBe(true);
    expect(isReaction({ type: REACTION_TYPE, message: "<img src=x>" })).toBe(false);
    expect(isReaction({ type: "chat", message: "👍" })).toBe(false);
  });
});

describe("polls panel", () => {
  beforeEach(() => { vi.clearAllMocks(); setPolls([]); });
  const livePoll = {
    id: "p1", type: "poll", state: "started", startedAt: new Date(),
    questions: [{ index: 1, text: "Did you follow?", options: [{ index: 1, text: "Yes" }, { index: 2, text: "No" }], responses: [] }],
  };

  it("lets a student answer a live poll once", async () => {
    setPolls([livePoll]);
    const { PollsPanel } = await import("../src/components/liveclass/ClassExtras");
    render(<PollsPanel isHost={false} />);
    expect(screen.queryByRole("button", { name: /New poll/ })).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: /No/ }));
    await waitFor(() => expect(actions.interactivityCenter.addResponsesToPoll).toHaveBeenCalledWith("p1", [{ questionIndex: 1, option: 2 }]));
    expect(await screen.findByText("Answer sent.")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /No · your answer/ })).toBeDisabled();
  });

  it("lets the teacher start a quiz and end a live poll", async () => {
    setPolls([livePoll]);
    const { PollsPanel } = await import("../src/components/liveclass/ClassExtras");
    render(<PollsPanel isHost />);
    fireEvent.click(screen.getByRole("button", { name: "End poll" }));
    await waitFor(() => expect(actions.interactivityCenter.stopPoll).toHaveBeenCalledWith("p1"));

    fireEvent.click(screen.getByRole("button", { name: "+ New poll or quiz" }));
    fireEvent.click(screen.getByRole("radio", { name: "Quiz" }));
    fireEvent.change(screen.getByRole("textbox", { name: "Question" }), { target: { value: "2 + 2?" } });
    fireEvent.change(screen.getByRole("textbox", { name: "Option 1" }), { target: { value: "3" } });
    fireEvent.change(screen.getByRole("textbox", { name: "Option 2" }), { target: { value: "4" } });
    fireEvent.click(screen.getByRole("button", { name: "Start quiz" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("Pick the correct answer");
    fireEvent.click(screen.getByRole("radio", { name: "Option 2 is correct" }));
    fireEvent.click(screen.getByRole("button", { name: "Start quiz" }));
    await waitFor(() => expect(actions.interactivityCenter.startPoll).toHaveBeenCalledWith(expect.objectContaining({
      type: "quiz", questions: [expect.objectContaining({ options: [{ text: "3", isCorrectAnswer: false }, { text: "4", isCorrectAnswer: true }] })],
    })));
  });
});

describe("people panel", () => {
  it("shows raised hands first, with Lower hand for the teacher", async () => {
    const { PeopleList } = await import("../src/components/liveclass/RoomSidePanel");
    const onLowerHand = vi.fn();
    render(<PeopleList onLowerHand={onLowerHand} people={[
      { id: "t", name: "Ms. Sharma", isTeacher: true, isLocal: true },
      { id: "s1", name: "Kabir Singh", handRaised: true },
      { id: "s2", name: "Diya Iyer", away: true },
    ]} />);
    expect(screen.getByText("Raised hands (1)")).toBeInTheDocument();
    expect(screen.getByText("Students (2)")).toBeInTheDocument();
    expect(screen.getByText("Away")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Lower hand" }));
    expect(onLowerHand).toHaveBeenCalledWith(expect.objectContaining({ id: "s1" }));
  });
});
