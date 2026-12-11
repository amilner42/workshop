// The gallery's start (dev only; docs/client.md, "The gallery"):
// `?s=<surface>&scheme=light|dark` draws one surface; no `s`, the list.
(function () {
  "use strict";
  var surfaces = [
    "01-list", "02-doc", "03-old-version", "04-history",
    "05-edit", "05b-edit-preview", "06-orientation", "07-tags", "08-new", "09-search"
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
    h.textContent = "Workshop gallery: Docs";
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
