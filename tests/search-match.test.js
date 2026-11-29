import { describe, expect, it } from "vitest";
import { matchesSearch } from "../src/utils/searchMatch";

const fields = ["CBSE Class 12 Mathematics Full-Syllabus Board Mock Test Series (2026-27)", "Chemistry", "Board Exams"];

describe("test series search (30 Nov)", () => {
  it("ignores case and surrounding spaces", () => {
    expect(matchesSearch(fields, "MATHEMATICS")).toBe(true);
    expect(matchesSearch(fields, "  chem  ")).toBe(true);
  });
  it("matches partial words, any order, and punctuation differences", () => {
    expect(matchesSearch(fields, "math")).toBe(true);
    expect(matchesSearch(fields, "12 class")).toBe(true);
    expect(matchesSearch(fields, "full syllabus")).toBe(true);
    expect(matchesSearch(fields, "2026-27")).toBe(true);
  });
  it("still rejects what is not there, and an empty search shows everything", () => {
    expect(matchesSearch(fields, "physics")).toBe(false);
    expect(matchesSearch(fields, "")).toBe(true);
    expect(matchesSearch(fields, "(")).toBe(true);
  });
});
