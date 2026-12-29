// Evaluate in the open page, at each width. Lists what a reader would trip over.
(() => {
  const small = new Set(), cutOff = new Set();
  for (const e of document.querySelectorAll("body *")) {
    const hasText = [...e.childNodes].some((n) => n.nodeType === 3 && n.textContent.trim());
    if (!hasText || !e.getClientRects().length) continue;
    const words = e.textContent.trim().slice(0, 40);
    const scale = e instanceof SVGElement ? e.getScreenCTM().a : 1;
    if (parseFloat(getComputedStyle(e).fontSize) * scale < 12.5) small.add(words);
    if (e.getBoundingClientRect().right > innerWidth + 1 && !e.closest("nav, .shot, .scroll")) cutOff.add(words);
  }
  return {
    sidewaysOverflow: Math.max(0, document.documentElement.scrollWidth - innerWidth),
    smallText: [...small],
    cutOff: [...cutOff],
    visibleWords: document.body.innerText.trim().split(/\s+/).length,
    sectionsWithoutFigure: [...document.querySelectorAll("section[id]")].filter((s) => !s.querySelector("figure, .flow, .steps, table")).map((s) => s.id),
  };
})();
