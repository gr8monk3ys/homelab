// pi-lab accessibility fixes for Homepage's service tiles (applied on every
// render, since tiles re-render as widgets refresh).
//
// Each tile has an icon and, when it has an href, two links to the same URL: the icon and the title. The icon
// link is announced by its file name ("pi-hole.png") and doubles every tab
// stop, so it is hidden from assistive tech and the tab order; the title link
// (service name + description) stays the single, well-named target.
(() => {
  const fix = () => {
    document.querySelectorAll(".service-icon").forEach((icon) => {
      if (icon.dataset.pilab) return;
      icon.dataset.pilab = "1";
      icon.setAttribute("aria-hidden", "true");
      if (icon.tagName === "A") icon.setAttribute("tabindex", "-1");
      icon.querySelectorAll("img").forEach((img) => img.setAttribute("alt", ""));
    });
    // Landmarks: the status header and the service grid.
    const header = document.getElementById("information-widgets");
    if (header && !header.getAttribute("role")) {
      header.setAttribute("role", "region");
      header.setAttribute("aria-label", "System status");
    }
    const grid = document.getElementById("layout-groups");
    if (grid && !grid.getAttribute("role")) {
      grid.setAttribute("role", "main");
      // Group names are h2s; give the page the h1 they hang from (screen readers only).
      const h1 = document.createElement("h1");
      h1.className = "sr-only";
      h1.textContent = document.title || "pi-lab";
      grid.prepend(h1);
    }
  };
  fix();
  new MutationObserver(fix).observe(document.body, { childList: true, subtree: true });
})();
