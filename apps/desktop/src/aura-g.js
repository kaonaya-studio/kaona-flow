/* Kaona — boutons « Aura », et sélecteur à bulle (.k-seg).
   Un seul écouteur de chaque sorte pour toute la page. */
(function () {
  // Aura : position du curseur sur le bouton (--mx, --my).
  document.addEventListener("pointermove", function (e) {
    var t = e.target && e.target.closest && e.target.closest(".k-aura");
    if (!t) return;
    var r = t.getBoundingClientRect();
    t.style.setProperty("--mx", e.clientX - r.left + "px");
    t.style.setProperty("--my", e.clientY - r.top + "px");
  }, { passive: true });

  // Sélecteur à bulle : place la bulle sous le choix actif.
  function sel(b) { return b.getAttribute("aria-checked") === "true" || b.getAttribute("aria-pressed") === "true"; }
  function place(seg, instant) {
    var th = seg.querySelector(":scope > .k-seg__th"); if (!th) return;
    var cur = Array.prototype.find.call(seg.querySelectorAll(":scope > button"), sel);
    if (!cur) { th.style.width = "0"; return; }
    if (instant) th.style.transition = "none";
    th.style.width = cur.offsetWidth + "px";
    th.style.transform = "translateX(" + cur.offsetLeft + "px)";
    if (instant) { void th.offsetWidth; th.style.transition = ""; }
  }
  // Une bulle neuve, ou dont la taille change (police chargée, onglet affiché), se place sans animer.
  var ro = new ResizeObserver(function (es) { es.forEach(function (e) { place(e.target, true); }); });
  function adopt() {
    document.querySelectorAll(".k-seg:not([data-k-seg])").forEach(function (s) { s.setAttribute("data-k-seg", ""); ro.observe(s); place(s, true); });
  }
  // L'appli change aria-checked/aria-pressed (React, Vue ou à la main) : la bulle suit.
  new MutationObserver(function (ms) {
    var seen = new Set(), fresh = false;
    ms.forEach(function (m) {
      if (m.type === "childList") { fresh = true; return; }
      var s = m.target.closest && m.target.closest(".k-seg"); if (s) seen.add(s);
    });
    seen.forEach(function (s) { place(s, false); });
    if (fresh) { adopt(); }
  }).observe(document.documentElement, { subtree: true, childList: true, attributes: true, attributeFilter: ["aria-checked", "aria-pressed"] });
  function init() {
    adopt();
    if (document.fonts) document.fonts.ready.then(function () { document.querySelectorAll(".k-seg").forEach(function (s) { place(s, true); }); });
  }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", init); else init();
})();
