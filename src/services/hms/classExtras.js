// Small pure helpers for the live class extras (ClassExtras.jsx):
// emoji reactions, "be right back", polls and quizzes. No React here so they
// can be tested on their own.

// Reactions travel as 100ms broadcast messages of this type; the chat panel
// only shows messages without a type (or type "chat"), so they never show there.
export const REACTION_TYPE = "EMOJI_REACTION";
export const REACTIONS = ["👍", "👏", "❤️", "😂", "😮", "🎉", "🙏", "🤔"];
export const isReaction = (m) => m?.type === REACTION_TYPE && REACTIONS.includes(String(m.message));

// Peer metadata is a JSON string set with hmsActions().changeMetadata().
export function peerMetadata(peer) {
  if (!peer?.metadata) return {};
  try {
    const value = JSON.parse(peer.metadata);
    return value && typeof value === "object" ? value : {};
  } catch {
    return {};
  }
}
export const isBeRightBack = (peer) => peerMetadata(peer).isBRBOn === true;
export const withBeRightBack = (peer, on) => JSON.stringify({ ...peerMetadata(peer), isBRBOn: Boolean(on) });

// A poll or quiz with one single-choice question, as the teacher fills it in.
//   { type: "poll" | "quiz", question, options: string[], correct: index | null }
// Returns { error } or { params } for hmsActions().interactivityCenter.startPoll().
export function buildPoll({ type = "poll", question, options = [], correct = null }) {
  const text = String(question || "").trim();
  const choices = options.map((o) => String(o || "").trim()).filter(Boolean);
  if (text.length < 3) return { error: "Write a question (3+ characters)." };
  if (text.length > 250) return { error: "Keep the question under 250 characters." };
  if (choices.length < 2) return { error: "Add at least two options." };
  if (choices.length > 6) return { error: "Use at most six options." };
  if (new Set(choices.map((c) => c.toLowerCase())).size !== choices.length) return { error: "Options must be different." };
  const isQuiz = type === "quiz";
  // `correct` points into the options as typed; blanks were dropped above.
  const correctText = isQuiz && correct != null ? String(options[correct] || "").trim() : "";
  if (isQuiz && !correctText) return { error: "Pick the correct answer for the quiz." };
  return {
    params: {
      title: text.slice(0, 100),
      type: isQuiz ? "quiz" : "poll",
      questions: [{
        text,
        type: "single-choice",
        skippable: false,
        options: choices.map((c) => ({ text: c, ...(isQuiz ? { isCorrectAnswer: c === correctText } : {}) })),
        ...(isQuiz ? { weight: 1 } : {}),
      }],
    },
  };
}

// Vote counts for a question's options as { index, text, votes, percent }.
export function optionResults(question) {
  const options = question?.options || [];
  const total = options.reduce((n, o) => n + (o.voteCount || 0), 0);
  return options.map((o) => ({
    index: o.index,
    text: o.text,
    votes: o.voteCount || 0,
    percent: total ? Math.round(((o.voteCount || 0) / total) * 100) : 0,
  }));
}

// The option index (1-based, as 100ms numbers them) this peer chose, if any.
export function myAnswer(question, localPeerId) {
  const mine = (question?.responses || []).find((r) => r.peer?.peerid === localPeerId);
  return mine ? mine.option ?? mine.options?.[0] ?? null : null;
}

export const correctOption = (question) => question?.answer?.option ?? question?.answer?.options?.[0] ?? null;
