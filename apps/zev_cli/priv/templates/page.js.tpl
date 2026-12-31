// Native browser modules run after HTML parsing; no bundler is required.
const page = document.querySelector('[data-zev-page="@@TEMPLATE@@"]');
if (page) {
  const button = page.querySelector("button");
  const status = page.querySelector('[role="status"]');
  button.addEventListener("click", () => {
    // HTML attributes carry escaped server text; textContent displays it safely.
    status.textContent = `Ready, ${page.dataset.title}.`;
  });
}
