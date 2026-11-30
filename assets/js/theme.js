const root = document.documentElement
const preference = window.matchMedia("(prefers-color-scheme: dark)")
const storageKey = "phx:theme"

function storedChoice() {
  try {
    return window.localStorage.getItem(storageKey)
  } catch {
    return null
  }
}

function validChoice(theme) {
  return theme === "light" || theme === "dark"
}

let choice = storedChoice()

function applyTheme() {
  let theme = root.dataset.theme
  if (!theme || validChoice(theme)) {
    theme = validChoice(choice) ? choice : preference.matches ? "dark" : "light"
    root.dataset.theme = theme
  }
  for (const button of document.querySelectorAll("[data-theme-choice]")) {
    button.setAttribute("aria-pressed", String(button.dataset.themeChoice === theme))
  }
}

applyTheme()
preference.addEventListener("change", applyTheme)
window.addEventListener("matara:sync-theme", applyTheme)
window.addEventListener("storage", event => {
  if (event.key === storageKey || event.key === null) {
    choice = storedChoice()
    applyTheme()
  }
})

document.addEventListener("click", event => {
  const button = event.target.closest("button[data-theme-choice]")
  if (!button || !validChoice(button.dataset.themeChoice)) return

  choice = button.dataset.themeChoice
  root.dataset.theme = choice
  applyTheme()
  try {
    window.localStorage.setItem(storageKey, choice)
  } catch {
    // Keep the choice for this page when storage is unavailable.
  }
})
