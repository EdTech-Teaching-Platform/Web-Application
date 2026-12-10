# Student RPC contract

The student portal reaches test series, attempts and reports **only** through
these RPCs. They are defined in `supabase/migrations/20261026100200`–`100400`
(preflight `100000`, tables `100100`).

How to call them:
- Call them with `supabase.rpc(name, params)`.
- Every function returns **one `jsonb` value**.
- Keys are stable; new keys may be added, but existing keys won't be renamed.

The shapes below were captured from a real run of the migrations: PGlite, an
in-memory Postgres, with the fixtures in `supabase/tests/student_rpcs.sql`.

## Rules every RPC follows

- **Who the caller is:** the student is always `auth.uid()`. No RPC takes a
  student id.
- **Who can call:** only `public_list_series` and `public_get_series` are open
  to anon. Everything else is for signed-in users only; anon gets `42501`
  (permission denied).
- **What is never returned:**
  - correct answers or explanations before submission;
  - options for fill-in-the-blank or short-answer questions, because for those
    types the options are the accepted answers;
  - any other student's identity.
- **Which series are visible.** A series is *live* when:
  - `test_series.is_published` and `is_active` are true;
  - its admin status is `published` (or it has no admin row);
  - it isn't deleted, and `available_until` hasn't passed.

  A test is visible when its `quiz_admin.status` is `published` (or it has no
  admin row).
- **What enrolment means.** A student has *access* to a series when either:
  - they have a direct enrolment (`admin_series_enrollments`, not revoked, not
    expired); or
  - they are enrolled in the series' course (`enrollments.is_active`, not
    expired). The hidden house course never counts.
- **Server clock:** deadlines use the server clock. Responses carry
  `server_now`, so the client can correct for its own clock being off.

### Errors

The browser receives `error.code` (the SQLSTATE) and `error.message` (a
human-readable sentence you can show the user).

| SQLSTATE | Meaning | Examples |
|---|---|---|
| `UL403` | **Account blocked** (20261102090000). Every `student_*` RPC refuses a blocked caller with message `account_blocked` (hint `account_blocked`, detail: a generic sentence). The frontend shows the full-page blocked screen. | `account_blocked` |
| `42501` | Not signed in, not allowed, or not enrolled | "Sign in to continue.", "Enrol in this test series to take its tests.", "Your account is blocked. Contact support.", "Your access to this series was revoked. Contact support." |
| `P0002` | Not found, or not yours (same error on purpose) | "Test series not found.", "Test not found.", "Attempt not found.", "No detailed report is available for this attempt." |
| `P0001` | A rule blocks the action | "You have used all 2 attempts for this test.", "Time is up for this attempt.", "This attempt has already been submitted.", "This attempt has not been submitted yet.", "This test opens at …", "This test has closed.", "This test has no questions yet.", "Your profile is not set up yet…" |
| `22023` | Bad input | "Question is not part of this test.", "Unknown option for this question.", "Unknown proctor event: …" |
| `UL402` | Payment required (20261206090200) | "Please buy this series." (hint `payment_required`; `student_enroll` on a paid series). Was `0A000` before the payments core. Detect with `isPaymentRequired(error)`. |
| `UL412` | Refund policy (20261206090200) | "The refund window of 7 days has passed.", "A refund isn't possible after you have started a test in this series." (hints `window_passed`, `attempted`). Not `UL403`, which means a blocked account. |

### `student_get_account_status()` → `{blocked, status, reason_public}`

- **Never refused for a block:** the blocked screen calls it on load and focus.
- **`reason_public`:** a generic message when blocked (`null` otherwise); the
  admin's internal reason is never returned.
- **Error:** `42501` when signed out.

## Shared shapes

### Series card

`cover_path` is the series banner: a path in the public bucket `test-assets`
(`<uploader>/banner/<uuid>.webp`), or `null`. The UI turns it into a URL with
`assetUrl(path)` (`src/services/assetsApi.js`) and shows the colour block when
there is none or it fails to load. Question figures (`image_path`) work the
same way.

Returned by `public_list_series`, `student_list_series` items, and
`recommended_series`, and used as the base of `public_get_series`,
`student_get_series` and `student_my_series` items.

```json
{
  "id": "uuid", "title": "text", "description": "text|null",
  "subject": "text|null", "category_id": "uuid|null", "level": "text|null", "exam": "text|null",
  "pricing": "free|paid", "price_inr": 0, "is_free": true,
  "cover_path": "text|null", "available_from": "timestamptz|null", "available_until": "timestamptz|null",
  "access_days": "int|null",
  "tests_count": 2, "questions_count": 5, "total_duration_mins": 40
}
```

Signed-in callers also get `"is_enrolled": bool` and `"attempts_count": int`.
All counts cover published tests only.

---

## Anon catalogue

### `public_list_series(p_limit int = 10)` → `card[]`
- **Who:** anon and signed-in users.
- **What:** the newest live series. `p_limit` is clamped to 1–50.
- **Keys:** the public card only, with no enrolment keys.

### `public_get_series(p_series_id uuid)` → `card + {instructions, tests[]}`
- **Who:** anon and signed-in users.
- **Error:** `P0002` if the series isn't live.

```json
"tests": [{ "id": "uuid", "title": "text", "description": "text|null", "position": 1,
            "time_limit_mins": 30, "questions_count": 4, "total_marks": 9,
            "max_attempts": 2, "passing_percentage": 50 }]
```

## Series (signed in)

### `student_list_series(p_search text = null, p_category uuid = null, p_page int = 1, p_size int = 12)`
- **Search:** `p_search` matches the title, description, subject, exam or
  category. `%` and `_` are taken literally.
- **Filter:** `p_category` is a `categories.id`.
- **Paging:** `p_size` is clamped to 1–50.

```json
{ "items": ["card + is_enrolled + attempts_count"], "total": 1, "page": 1, "size": 12, "total_pages": 1,
  "categories": [{ "id": "uuid", "name": "text" }] }
```

`categories` lists the categories of every live series, for the filter
dropdown.

### `student_get_series(p_series_id uuid)`
- **Visibility:** the series is visible when it's live, or when the caller is
  enrolled (so access continues after it ends).
- **Error:** `P0002` otherwise.

```json
{ "...card", "is_enrolled": true, "attempts_count": 0, "instructions": "text|null",
  "enrollment": { "enrolled_at": "…", "expires_at": "…|null", "source": "direct|course" } ,
  "tests": [{
    "id": "uuid", "title": "text", "description": "text|null", "position": 1,
    "time_limit_mins": 30, "is_proctored": false, "questions_count": 4, "total_marks": 9,
    "passing_percentage": 50, "opens_at": "…|null", "closes_at": "…|null",
    "attempts_used": 0, "attempts_allowed": 2, "attempts_remaining": 2,
    "best_score": null, "best_percentage": null, "passed": false,
    "latest_attempt_id": null, "latest_status": "in_progress|submitted|timed_out|abandoned|null",
    "in_progress_attempt_id": null }] }
```

`enrollment` is `null` when the caller isn't enrolled.

### `student_enroll(p_series_id uuid)`
- **Idempotent.**
- **Free series:** creates a direct enrolment. It expires `access_days` after
  enrolling, when the series sets `access_days`.
- **Expired enrolment:** renewed.
- **Revoked enrolment:** refused with `42501`.
- **Paid series:** `UL402` "Please buy this series." (hint `payment_required`, 20261206090200). Paid access is granted only by
  `adm_complete_payment` (docs/PAYMENTS_CORE_CONTRACT.md). The payment RPCs (`student_validate_coupon`,
  `student_my_orders`, `student_get_order`, `student_request_refund`) and the `has_access` / `price` keys of
  `student_get_series` are documented there.

```json
{ "series_id": "uuid", "enrolled": true, "already_enrolled": false, "enrolled_at": "…", "expires_at": "…|null" }
```

### `student_my_series()` → `item[]`
Returns the series the caller currently has access to, newest enrolment first.
Each item is the card plus:

```json
{ "enrolled_at": "…", "expires_at": "…|null", "source": "direct|course",
  "tests_attempted": 1, "progress_percentage": 50.0,
  "best_score": 1, "best_percentage": 11.11, "latest_score": 1, "latest_percentage": 11.11,
  "latest_attempt_at": "…" }
```

`progress_percentage` = distinct tests with a finished attempt ÷ published
tests.

## Taking a test

### `student_get_test_intro(p_test_id uuid)`
- **Requires:** access to the test's series (`42501` without it).
- **Error:** `P0002` for a draft test, or a test whose series isn't live.
- **Never returns questions.**

```json
{ "test_id": "uuid", "test_title": "text", "series_id": "uuid", "series_title": "text",
  "series_instructions": "text|null", "test_instructions": "text|null", "instructions_extra": "text|null",
  "series_cover_path": "text|null",
  "duration_mins": 30, "questions_count": 4, "total_marks": 9,
  "negative_marking": true, "max_negative_marks": 0.25, "passing_percentage": 50,
  "attempts_used": 0, "attempts_allowed": 2, "attempts_remaining": 2,
  "violation_limit": 2, "is_proctored": false, "show_answers_after": "submission|passing|never",
  "opens_at": "…|null", "closes_at": "…|null",
  "in_progress_attempt_id": "uuid|null", "can_start": true,
  "blocked_reason": "no_questions|not_open_yet|closed|attempts_exhausted|null",
  "server_now": "…",
  "sections": [{ "name": "General", "questions": 4 }] }
```

- **`can_start`** is true whenever there's an unexpired in-progress attempt to
  resume.
- **`test_instructions`** comes from `quizzes.description`.

### `student_start_attempt(p_test_id uuid)`
- **Requires:** access to the series, an account that isn't blocked, and a
  `profiles` row.
- **Resume:** an unexpired `in_progress` attempt is resumed (`resumed: true`).
- **Expired attempt:** an expired one is graded first (`timed_out`), then a new
  attempt starts if any are left.
- **Checks before a new attempt:** the window (`opens_at` / `closes_at`), that
  the test has questions, and `max_attempts`.
- **Concurrency:** starts are serialized per student and test.

```json
{ "attempt_id": "uuid", "test_id": "uuid", "test_title": "text", "series_id": "uuid", "series_cover_path": "text|null",
  "attempt_number": 1, "resumed": false, "started_at": "…", "deadline": "…|null", "server_now": "…",
  "duration_mins": 30, "is_proctored": false, "violation_limit": 2, "violations_count": 0,
  "questions": [{
    "id": "uuid", "position": 1, "text": "text",
    "type": "multiple_choice|true_false|fill_in_blank|short_answer",
    "ui_type": "mcq_single|mcq_multi|true_false|fill_blank|numerical|subjective|…",
    "multi_select": false, "points": 1, "negative_marks": 0.25,
    "section": "General", "section_position": 0, "topic": "text|null", "difficulty": "easy|medium|hard|null",
    "image_path": "text|null", "image_alt": "text|null", "answer_instructions": "text|null",
    "options": [{ "id": "uuid", "text": "text" }] }],
  "saved_answers": [{ "question_id": "uuid", "answer_text": "text|null", "selected_option_ids": ["uuid"] }] }
```

- **Question order:** `questions` comes in the attempt's order. If
  `quizzes.shuffle_questions` is set, the order is shuffled, but always the
  same way for a given attempt, so a resume shows the same order.
- **Option order:** options follow `quiz_admin.shuffle_options` in the same
  way.
- **`options`:** empty for `fill_in_blank` and `short_answer`.
- **`multi_select`:** true when a `multiple_choice` question has more than one
  correct option, so the UI can show checkboxes. This tells the student
  "select all that apply"; it doesn't reveal which options are correct.
- **`deadline`:** `started_at + time_limit_mins`, or `null` for an untimed test.

### `student_save_answer(p_attempt_id uuid, p_question_id uuid, p_answer jsonb)`
- **Autosave:** call it on every change; debouncing on the client is fine.
- **`p_answer` shape:**
  - `{"selected_option_ids": ["uuid", …]}` for `multiple_choice` /
    `true_false`;
  - `{"answer_text": "…"}` otherwise (trimmed, at most 20,000 characters);
  - `null`, `{}` or an empty value clears the answer.
- **Option ids** must belong to that question (`22023`).
- **Refused with `P0002`** if it isn't the caller's attempt.
- **Refused with `P0001`** if the attempt is finished, or more than **10
  seconds** past the deadline.

```json
{ "saved": true, "cleared": false, "question_id": "uuid", "saved_at": "…", "server_now": "…", "deadline": "…|null" }
```

### `student_log_proctor_event(p_attempt_id uuid, p_event_type text, p_meta jsonb = '{}')`
Records an event and returns the violation status.

- **Violation types:** `visibility_hidden`, `window_blur`, `fullscreen_exit`,
  `copy`, `cut`, `paste`, `contextmenu`, `print`, `devtools`.
- **Informational types,** recorded but never counted: `fullscreen_enter`,
  `attempt_resumed`, `warning_acknowledged`.
- **Anything else** gets `22023`.
- **Debounce:** a violation within 3 seconds of the previous counted one is
  recorded with `counted: false`. One tab switch fires both blur and
  visibilitychange.
- **`p_meta`:** stored with the event, and truncated if it's over 4 KB.
- **Limit:** when the counted violations go **over** `violation_limit`
  (`quiz_admin.max_violations`, default 3), the attempt is submitted
  automatically: `auto_submitted: true`, `auto_submit_reason: "proctor_limit"`.
  That's also noted in the report.
- **Past the deadline:** an event logged more than 10 seconds past the deadline
  grades the attempt (`auto_submit_reason: "time_up"`).

```json
{ "attempt_id": "uuid", "recorded": true, "counted": true, "violations_count": 1, "violation_limit": 2,
  "remaining": 1, "auto_submitted": false, "auto_submit_reason": "proctor_limit|time_up|null",
  "status": "in_progress|submitted|timed_out" }
```

`remaining` = how many more violations are allowed before the next one
auto-submits.

### `student_submit_attempt(p_attempt_id uuid)` → report
- **Idempotent:** a second call returns the stored report.
- **Late submission:** a submit more than 15 seconds after the deadline is
  recorded as `timed_out`.
- **Error:** `P0002` if it isn't the caller's attempt.

### `student_get_report(p_attempt_id uuid)` → report
- **Images (20261029110000):** both report RPCs add `series_cover_path` and,
  per question, the current `image_path` / `image_alt` when the report is read.
  The stored snapshot is not rewritten, and nothing about answers is added.
- **Returns:** the stored report for the caller's own attempt.
- **Expired attempts:** an `in_progress` attempt past its deadline is graded
  first.
- **Running attempts:** refused with `P0001`.
- **Attempts finished outside this port** (for example by the lead's app) have
  no report: `P0002`.

## Scoring

Scoring is server-side only.

| Question | Rule |
|---|---|
| any, unanswered | `skipped`: 0 points, no penalty; still counts toward `max_score` |
| `multiple_choice`, `true_false` | the selected set must equal the correct set (multi-correct is all-or-nothing) |
| `fill_in_blank` | trimmed, case-insensitive match against any `is_correct` option (the accepted answers) |
| `short_answer` (incl. long answer / subjective), or `needs_manual_grading` | `pending`: not scored, and left out of `score` / `max_score` / `percentage` until graded |

- **Points:** a correct answer earns `quiz_questions.points`. A wrong answer
  loses `quiz_question_admin.negative_marks` (default 0).
- **Percentage:** `score / max_score × 100`, never below 0.
- **Pass:** `passed` = percentage ≥ `quizzes.passing_score`. When anything is
  pending, `provisional` is true.
- **What gets written:** each question gets a `quiz_answers` row
  (`is_correct`: true / false / null for pending; `points_earned`; skipped rows
  record false / 0). The attempt row gets `score`, `max_score`, `percentage`,
  `passed`, `submitted_at`, `time_taken_secs` and `status`.

## Report

The report is a snapshot stored in `attempt_reports`. Rank and comparisons are
as of submission time.

```json
{ "version": 1, "attempt_id": "uuid", "test_id": "uuid", "test_title": "text",
  "series_id": "uuid", "series_title": "text",
  "summary": {
    "status": "submitted|timed_out", "attempt_number": 1, "started_at": "…", "submitted_at": "…",
    "time_taken_secs": 0, "time_limit_mins": 30,
    "score": 1, "max_score": 9, "total_marks": 9, "percentage": 11.11, "passing_percentage": 50,
    "passed": false, "provisional": false,
    "correct_count": 1, "incorrect_count": 0, "skipped_count": 3, "pending_count": 0, "pending_marks": 0,
    "rank": 1, "total_attempts": 1, "percentile": 100, "class_average": 11.11, "topper_percentage": 11.11,
    "violations_count": 1, "violation_limit": 2,
    "auto_submitted": false, "auto_submit_reason": "proctor_limit|time_up|null",
    "answers_hidden": false },
  "questions": [{
    "position": 1, "question_id": "uuid", "text": "text", "type": "multiple_choice", "ui_type": "mcq_single",
    "section": "General", "section_position": 0, "topic": "Algebra", "difficulty": "easy|medium|hard|unrated",
    "status": "correct|incorrect|skipped|pending",
    "student_answer": "text|null", "selected_option_ids": ["uuid"],
    "correct_answer": "text|null", "explanation": "text|null",
    "options": [{ "id": "uuid", "text": "Right", "selected": true, "is_correct": true }],
    "points": 1, "negative_marks": 0.25, "points_earned": "number|null", "time_spent_secs": null }],
  "breakdowns": {
    "by_section":    [{ "name": "General", "position": 0, "...bucket" }],
    "by_topic":      [{ "name": "Algebra", "...bucket" }],
    "by_difficulty": [{ "name": "easy", "...bucket" }] },
  "strengths":  [{ "topic": "Algebra", "accuracy": 100.0 }],
  "weaknesses": [{ "topic": "…", "accuracy": 40.0 }],
  "comparison": { "your_percentage": 11.11, "average_percentage": 11.11, "topper_percentage": 11.11,
                  "your_score": 1, "average_score": 1.00, "topper_score": 1,
                  "difference_from_average": 0.00, "difference_from_topper": 0.00 } }
```

Each breakdown bucket has these keys:

```json
{ "total": 2, "attempted": 1, "correct": 1, "incorrect": 0, "skipped": 1, "pending": 0, "graded": 1,
  "accuracy": 100.0, "marks_earned": 1, "marks_possible": 3 }
```

Notes on the report:
- **Accuracy:** `accuracy` = correct ÷ graded (correct + incorrect).
- **Strengths and weaknesses:** at most 3 topics each, from topics with at
  least one graded answer. Strengths have accuracy ≥ 60, weaknesses below 60.
- **Hidden answers:** answers follow the lead's `quizzes.show_answers_after`:
  `submission` = shown, `passing` = only when passed, `never` = hidden. When
  they're hidden, `answers_hidden` is true, `correct_answer` and `explanation`
  are null, and `options[].is_correct` is left out.
- **Placeholder:** the manual-grading placeholder (`Manual grading: see
  rubric`) is never shown as a correct answer.
- **Rank and percentile:**
  - they cover every finished attempt of the test, including other attempts by
    the same student;
  - tied scores share a rank;
  - `percentile` = the share of other attempts with a lower percentage.
- **Per-question time:** not tracked yet, so `time_spent_secs` is always
  `null`.

## History, stats, dashboard

### `student_my_history(p_page int = 1, p_size int = 20)`
Returns every attempt by the caller, newest first. `p_size` is clamped to
1–100.

```json
{ "total": 3, "page": 1, "size": 20, "total_pages": 1,
  "items": [{ "attempt_id": "uuid", "test_id": "uuid", "test_title": "text", "series_id": "uuid", "series_title": "text",
              "attempt_number": 1, "status": "in_progress|submitted|timed_out|abandoned",
              "is_expired": false, "deadline": "…|null",
              "score": 1, "max_score": 9, "percentage": 11.11, "passed": false,
              "started_at": "…", "submitted_at": "…|null", "time_taken_secs": 0, "time_limit_mins": 30,
              "has_report": true }] }
```

`is_expired` means the attempt is `in_progress` but past its deadline. Calling
`student_get_report` on it grades it.

### `student_get_stats()`
Totals for the Account page.

```json
{ "tests_taken": 1, "attempts_taken": 1, "tests_passed": 0, "series_enrolled": 1,
  "average_percentage": 11.1, "best_percentage": 11.11, "total_time_secs": 0,
  "current_streak": 1, "accuracy_percentage": 100.0 }
```

Definitions:
- **Tests taken / passed:** distinct tests with a finished / passed attempt.
- **Accuracy:** correct ÷ graded answers.
- **Streak:** consecutive days in the Asia/Kolkata time zone with a finished
  attempt, counted back from today, or from yesterday if today has none yet.

### `student_dashboard()`

```json
{ "continue_learning": [{ "attempt_id": "uuid", "test_id": "uuid", "test_title": "text", "series_id": "uuid",
                          "series_title": "text", "attempt_number": 1, "started_at": "…", "deadline": "…|null",
                          "answered": 2, "questions_count": 4 }],
  "enrolled_series":    ["student_my_series item (newest 6)"],
  "recent_history":     [{ "attempt_id": "uuid", "test_id": "uuid", "test_title": "text", "series_id": "uuid",
                           "series_title": "text", "attempt_number": 1, "status": "submitted", "score": 1, "max_score": 9,
                           "percentage": 11.11, "passed": false, "submitted_at": "…", "time_taken_secs": 0,
                           "has_report": true }],
  "stats": { "tests_taken": 1, "tests_passed": 0, "average_percentage": 11.1, "current_streak": 1, "series_enrolled": 1 },
  "recommended_series": ["card + is_enrolled + attempts_count (live, not enrolled, same subject first, 6)"] }
```

- **`continue_learning`:** unexpired in-progress attempts, at most 5.
- **`recent_history`:** finished attempts, at most 5.

## Feedback, queries and issue reports

Defined in `supabase/migrations/20261027100200_feedback_rpc_student.sql`. Admins
handle the items on the Content Moderation page (`20261027100300`).

### `student_submit_feedback(p_attempt_id uuid, p_kind text, p_rating int = null, p_category text = null, p_question_id uuid = null, p_message text = null)` → `uuid`

Returns the new item's id.

- **Attempt:** must be the caller's (`P0002` otherwise) and finished, meaning
  `submitted` or `timed_out` (`P0001` "Submit the test before sending
  feedback."). The series and test come from the attempt.
- **`p_kind`:** `feedback` | `query` | `issue` (`22023` otherwise).
- **`p_rating`:** 1–5, **required for `feedback`**, and ignored (stored as
  null) for the other kinds.
- **`p_category`** (optional): `wrong_answer` | `unclear_question` |
  `technical_problem` | `other`.
- **`p_question_id`** (optional): must be a question of the attempt's test.
- **`p_message`:** trimmed, 5–2000 characters.
- **Daily limit:** at most **5 per student per series per calendar day**
  (Asia/Kolkata). The 6th gets `P0001` "You can send up to 5 messages per test
  series each day. Try again tomorrow."
- **Account:** signed in, has a profile, not blocked (`42501`).

### `student_my_feedback(p_series_id uuid = null)` → `item[]`

The caller's own items, newest first (at most 100). `null` means every
series.

```json
[{ "id": "uuid", "kind": "feedback|query|issue", "rating": 4, "category": "wrong_answer|…|null",
   "message": "text", "status": "new|in_review|resolved|dismissed", "admin_note": "text|null",
   "series_id": "uuid", "series_title": "text", "test_id": "uuid|null", "test_title": "text|null",
   "attempt_id": "uuid|null", "question_id": "uuid|null", "question_position": 3,
   "created_at": "…", "reviewed_at": "…|null" }]
```

- **`admin_note`:** the admin's reply. It's required when an item is
  resolved or dismissed.
- **Notification:** a resolved item also notifies the student in the lead's
  `notifications` (category `support_ticket`, `reference_type`
  `test_feedback`).

## Notifications (20261107090000)

The student's own rows of the lead's `notifications` table. An admin resolving
a report writes one (`reference_type` `test_feedback`, `action_url`
`/student/test-series/<series id>`, body = the admin's note). All three RPCs
refuse a blocked student (`UL403`) and a signed-out caller (`42501`).

### `student_list_notifications(p_unread_only boolean = false, p_limit int = 30)` → `{rows, unread}`

- `rows`: newest first, at most `p_limit` (1–100). Each row has `id`,
  `category`, `title`, `body`, `action_url`, `reference_type`,
  `reference_id`, `is_read`, `read_at` and `created_at`.
- `action_url` is null unless it starts with `/student/`.
- `unread`: the caller's total unread count, not capped by `p_limit`.

### `student_mark_notification_read(p_id uuid)` → `int`

Returns 1 when one of the caller's unread rows became read, otherwise 0 (not
theirs, unknown or already read).

### `student_mark_all_notifications_read()` → `int`

Returns the number of rows marked read.

## AI evaluation of written answers (20261115090000)

Short, long and subjective answers are "pending" after submit. The report page
starts the evaluation through the Edge Function `evaluate-subjective` and
follows it with:

- `student_ai_eval_request(p_attempt_id uuid)` → `{status, claimed, can_retry?}`.
  Used by the Edge Function with the student's JWT. `status` is one of
  `running`, `done`, `failed`, `not_needed` or `not_ready`.
  `claimed: true` means "run it now": one job at a time, at most 3 tries, and
  a job stuck for 3 minutes can be claimed again.
- `student_ai_eval_status(p_attempt_id uuid)` → `{status, tries, can_retry, completed_at}`.
  `status` is one of `none`, `running`, `done` or `failed`. No internal
  error text is returned.

Both refuse another student's attempt (`P0002`), a signed-out caller
(`42501`) and a blocked student (`UL403`).

When it's done, `student_get_report` returns the updated report:
- each graded written row has `status` `correct`, `partial` or
  `incorrect`, `points_earned`, and `ai_evaluation`:
  `{marks_awarded, verdict, feedback, strengths[], improvements[], key_points_missed[]}`;
- `summary` has the final score, percentage, passed, `partial_count`,
  `provisional: false` and `ai_evaluated: true`;
- breakdowns, strengths / weaknesses and comparison are rebuilt;
- `ai` is `{status: "done", model, evaluated_at, evaluated_count, summary,
  strengths[], areas_to_improve[], study_tips[]}`.

## Delete account requests (20261111090000)

Shared with educators; the caller is `auth.uid()` (students and educators
only, `42501` otherwise). A blocked student can still ask.

- `account_request_deletion(p_reason text = null)` → `{id, role, reason, status, created_at, decided_at, decision_note}`:
  creates a pending request, or returns the existing pending one.
- `account_get_deletion_request()` → the latest request or null.
- `account_cancel_deletion_request()` → the withdrawn request, or null when nothing was pending.

An admin approves (the account is blocked) or rejects (a `system`
notification) with `resolve_account_deletion_request`.

## Not covered (by design, for now)

- **Lesson quizzes outside a test series** (`quizzes.series_id` is null).
- **Paid enrolment** (F4).
- **Manual grading by an educator or admin.** Pending answers stay pending.
- **Per-question time tracking.**
