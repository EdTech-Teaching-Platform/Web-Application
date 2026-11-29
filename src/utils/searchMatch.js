// Forgiving search used by the test series list (30 Nov).
//   * ignores upper/lower case, accents and punctuation ("full syllabus" finds "Full-Syllabus")
//   * partial words match ("chem" finds "Chemistry")
//   * several words match in any order, each as a partial ("maths 12" finds "Class 12 Maths Mastery")
// Plain string checks, no user-written regex, so nothing the visitor types can break it.
export function normalizeSearch(value) {
  return String(value ?? "")
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9ऀ-ॿ]+/g, " ")   // letters, digits, Devanagari; the rest is a space
    .trim();
}

export function matchesSearch(fields, query) {
  const words = normalizeSearch(query).split(" ").filter(Boolean);
  if (!words.length) return true;
  const haystack = ` ${(Array.isArray(fields) ? fields : [fields]).map(normalizeSearch).join(" ")} `;
  const squashed = haystack.replace(/ /g, "");
  // each typed word must appear somewhere; a word may also match across a
  // space or hyphen in the text ("fullsyllabus" finds "Full Syllabus")
  return words.every((w) => haystack.includes(w) || squashed.includes(w));
}
