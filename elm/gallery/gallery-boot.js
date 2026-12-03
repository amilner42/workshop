// The gallery's start (dev only; docs/client.md, "The gallery"):
// `?s=<surface>&scheme=light|dark` draws one surface; no `s`, the list.
(function () {
  "use strict";
  var surfaces = [
    "01b-born-line", "01c-line-states",
    "02a-cited-collapsed", "02b-cited-expanded",
    "03a-always-read-collapsed", "03b-always-read-expanded", "03c-always-read-member",
    "04a-knowledge-live", "04b-knowledge-verify", "04c-knowledge-unreviewed",
    "04d-knowledge-flagged", "04e-knowledge-ended", "04f-knowledge-empty",
    "05-truth-page", "05b-truth-page-member", "05c-truth-page-ended",
    "06a-correction-open", "06c-correction-disputer", "06d-correction-member",
    "06b-correction-resolved", "06e-correction-kept",
    "07a-dispute-ask", "07b-dispute-refused",
    "08-bell", "08-row", "09-switch-off"
  ];
  var params = new URLSearchParams(window.location.search);
  var scheme = params.get("scheme") === "dark" ? "dark" : "light";
  document.documentElement.setAttribute("data-theme", scheme);
  document.documentElement.style.colorScheme = scheme;
  var surface = params.get("s");

  if (!surface) {
    var nav = document.getElementById("g-nav");
    nav.hidden = false;
    var h = document.createElement("h1");
    h.textContent = "Workshop gallery: the knowledge base";
    nav.appendChild(h);
    var list = document.createElement("ul");
    surfaces.forEach(function (name) {
      var li = document.createElement("li");
      ["light", "dark"].forEach(function (s) {
        var a = document.createElement("a");
        a.href = "?s=" + encodeURIComponent(name) + "&scheme=" + s;
        a.textContent = name + " (" + s + ")";
        li.appendChild(a);
      });
      list.appendChild(li);
    });
    nav.appendChild(list);
    return;
  }

  window.Elm.Gallery.init({
    node: document.getElementById("g-root"),
    flags: { surface: surface }
  });
})();
