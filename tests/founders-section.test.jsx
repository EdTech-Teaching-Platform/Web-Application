/** @vitest-environment jsdom */
import React from "react";
globalThis.React = React;
import "@testing-library/jest-dom/vitest";
import { afterEach, describe, it, expect } from "vitest";
import { cleanup, render, screen, fireEvent } from "@testing-library/react";
import FoundersSection from "../src/public/components/landing/FoundersSection";

afterEach(cleanup);

describe("landing founders section", () => {
  it("renders the heading and six founder tabs, and a failed photo falls back to initials", () => {
    const { container } = render(<FoundersSection />);
    expect(container.querySelector("#founders")).not.toBeNull();
    expect(screen.getByText("Meet the founders")).toBeInTheDocument();
    expect(screen.getAllByRole("tab")).toHaveLength(6);
    const img = screen.getByAltText(/Salim/);
    img.dispatchEvent(new Event("error"));
    expect(screen.getAllByText("S").length).toBeGreaterThan(0);
  });

  it("shows the selected founder's story, by click and by arrow keys", () => {
    render(<FoundersSection />);
    const panel = () => screen.getByRole("tabpanel");
    expect(panel()).toHaveTextContent("Salim");
    expect(panel()).toHaveTextContent("Founder");
    fireEvent.click(screen.getAllByRole("tab")[3]);
    expect(panel()).toHaveTextContent("Muhammad Ahmad");
    fireEvent.keyDown(screen.getAllByRole("tab")[3], { key: "ArrowRight" });
    expect(panel()).toHaveTextContent("Rehan");
    fireEvent.keyDown(screen.getAllByRole("tab")[4], { key: "End" });
    expect(panel()).toHaveTextContent("Ananya Iyer");
  });

  it("puts Deepak Gupta third, with his experience and expertise laid out", () => {
    render(<FoundersSection />);
    const tabs = screen.getAllByRole("tab");
    expect(tabs[2]).toHaveTextContent("Deepak Gupta");
    expect(tabs[2]).toHaveTextContent("Co-Founder");
    expect(tabs[2]).not.toHaveTextContent(/Educational Platform/i);
    fireEvent.click(tabs[2]);
    const panel = screen.getByRole("tabpanel");
    expect(panel).toHaveTextContent("Co-Founder – Universal Learning Platform");
    expect(panel).toHaveTextContent("20 years");
    expect(panel).toHaveTextContent("Class 11 & 12");
    expect(panel).toHaveTextContent("Structured test-series design");
    expect(panel).toHaveTextContent("Conceptual problem-solving");
    expect(panel).toHaveTextContent("Academic mentoring");
    expect(panel.querySelectorAll("strong").length).toBeGreaterThan(0);
    expect(screen.getByAltText(/Deepak Gupta/)).toHaveAttribute("src", "/founders/deepak-gupta.jpg");
  });

  it("puts Anuragi Raman second, with his institutes and experience highlighted", () => {
    render(<FoundersSection />);
    const tabs = screen.getAllByRole("tab");
    expect(tabs[1]).toHaveTextContent("Anuragi Raman");
    expect(tabs[1]).toHaveTextContent("Mentor");
    expect(tabs[1]).not.toHaveTextContent("Education");
    fireEvent.click(tabs[1]);
    const panel = screen.getByRole("tabpanel");
    expect(panel).toHaveTextContent("Mentor");
    expect(panel).toHaveTextContent("Co-founder & CEO, CollegeDoors");
    expect(panel).toHaveTextContent("30 years");
    expect(panel).toHaveTextContent("IIT Kharagpur");
    expect(panel).toHaveTextContent("IIM Ahmedabad");
    expect(panel).toHaveTextContent("Studied at");
    expect(panel).toHaveTextContent("Entrepreneurship");
    expect(screen.getByRole("link", { name: /Anuragi Raman on LinkedIn/ })).toHaveAttribute("href", "https://www.linkedin.com/in/anuragiraman/");
    expect(screen.queryByText("Muhammad Ahmed")).toBeNull();
  });
});
