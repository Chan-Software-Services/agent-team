"use strict";

(() => {
  const repository = "https://github.com/Chan-Software-Services/agent-team";
  const themeKey = "guide-theme";
  const commit = document.querySelector('meta[name="guide-base"]')?.getAttribute("content");

  const make = (tag, attributes = {}, text = "") => {
    const element = document.createElement(tag);
    for (const [name, value] of Object.entries(attributes)) element.setAttribute(name, value);
    element.textContent = text;
    return element;
  };

  const address = (source) => {
    const match = /^(.+):(\d+)(?:-(\d+))?$/.exec(source);
    if (!match || !commit) return null;
    const [, path, first, last] = match;
    const plain = path.endsWith(".md") ? "?plain=1" : "";
    const lines = last ? `L${first}-L${last}` : `L${first}`;
    return `${repository}/blob/${commit}/${path.split("/").map(encodeURIComponent).join("/")}${plain}#${lines}`;
  };

  const linkSources = () => {
    for (const cite of document.querySelectorAll("cite")) {
      const source = cite.textContent.trim();
      const href = address(source);
      if (!href) continue;
      cite.textContent = "";
      cite.append(make("a", { href, title: source, "aria-label": `Source: ${source}` }, "source"));
    }
  };

  const filterParts = () => {
    const table = document.querySelector("#parts");
    const rows = [...(table?.querySelectorAll("tbody tr") ?? [])];
    if (rows.length === 0) return;
    const words = rows.map((row) => `${row.children[0].textContent} ${row.children[1].textContent}`.toLowerCase());
    const input = make("input", { id: "filter", name: "filter", type: "search", autocomplete: "off" });
    const count = make("output", { for: "filter" });
    const filter = () => {
      const wanted = input.value.trim().toLowerCase();
      let shown = 0;
      rows.forEach((row, index) => {
        row.hidden = !words[index].includes(wanted);
        if (!row.hidden) shown += 1;
      });
      count.textContent = `${shown} of ${rows.length} shown`;
    };
    const field = make("p", { class: "filter" });
    field.append(make("label", { for: "filter" }, "Filter the parts"), input, count);
    table.before(field);
    input.addEventListener("input", filter);
    filter();
  };

  const stored = () => {
    try {
      return localStorage.getItem(themeKey);
    } catch {
      return null;
    }
  };

  const keep = (theme) => {
    try {
      if (theme) localStorage.setItem(themeKey, theme);
      else localStorage.removeItem(themeKey);
    } catch {
      return;
    }
  };

  const switchTheme = () => {
    const system = matchMedia("(prefers-color-scheme: dark)");
    const root = document.documentElement;
    const button = make("button", { type: "button" }, "Dark theme");
    let choice = stored();
    if (choice !== "light" && choice !== "dark") choice = null;
    const dark = () => (choice ? choice === "dark" : system.matches);
    const show = () => {
      if (choice) root.setAttribute("data-theme", choice);
      else root.removeAttribute("data-theme");
      button.setAttribute("aria-pressed", String(dark()));
    };
    button.addEventListener("click", () => {
      const wanted = !dark();
      choice = wanted === system.matches ? null : wanted ? "dark" : "light";
      keep(choice);
      show();
    });
    system.addEventListener("change", show);
    document.querySelector("header h1")?.after(button);
    show();
  };

  addEventListener("beforeprint", () => {
    for (const fold of document.querySelectorAll("details")) fold.setAttribute("open", "");
  });
  switchTheme();
  linkSources();
  filterParts();
})();
