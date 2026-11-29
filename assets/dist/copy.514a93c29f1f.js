// Copy button of the token page: copies the text of the element named by data-copy.
document.querySelectorAll("button[data-copy]").forEach((button) => {
  button.addEventListener("click", async () => {
    const target = document.querySelector(button.dataset.copy);
    if (target && navigator.clipboard) {
      await navigator.clipboard.writeText(target.textContent.trim());
      button.textContent = "Copied";
    }
  });
});
