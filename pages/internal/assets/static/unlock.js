"use strict";
// The unlock page (docs/design/interactive-pages.md §6.3). A link carries the password in
// its fragment (`#key=…`), which the browser never sends: it is read here, taken out of
// the address bar at once, and posted to /_flow/unlock like a typed one.
(() => {
  const form = document.getElementById("unlock-form");
  const input = document.getElementById("password");
  const error = document.getElementById("unlock-error");
  const button = form.querySelector("button");

  function showError(text) {
    error.textContent = text;
    error.hidden = !text;
  }

  async function unlock(key, fromLink) {
    button.disabled = true;
    showError("");
    try {
      const res = await fetch("/_flow/unlock", {
        method: "POST",
        headers: { "X-Flow-Page": "1", "Content-Type": "application/json" },
        credentials: "same-origin",
        cache: "no-store",
        body: JSON.stringify({ key }),
      });
      if (res.status === 204) {
        location.reload();
        return;
      }
      if (res.status === 401) {
        showError(fromLink ? "The password in this link is not right. Enter it here." : "That password is not right.");
      } else if (res.status === 429) {
        showError("Too many attempts, try later.");
      } else {
        let text = "The page could not be opened. Try again.";
        try {
          const data = await res.json();
          if (data && typeof data.error === "string") text = data.error;
        } catch (_) {
          // keep the generic text
        }
        showError(text);
      }
    } catch (_) {
      showError("The page could not be reached. Check your connection and try again.");
    } finally {
      button.disabled = false;
    }
    input.focus();
  }

  form.addEventListener("submit", (event) => {
    event.preventDefault();
    if (!input.value) {
      input.focus();
      return;
    }
    unlock(input.value, false);
  });

  const hash = location.hash.slice(1);
  if (hash.startsWith("key=")) {
    let key = "";
    try {
      key = decodeURIComponent(hash.slice(4));
    } catch (_) {
      key = hash.slice(4);
    }
    history.replaceState(null, "", location.pathname + location.search);
    if (key) unlock(key, true);
  }
})();
