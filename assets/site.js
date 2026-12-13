// Adds a "Copy" button to every code block. The page works without it.
(() => {
  const COPIED_MS = 1600;

  const addCopyButton = (pre) => {
    const code = pre.querySelector('code');
    if (!code || pre.closest('[aria-hidden="true"]')) return;
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'copy-button';
    button.textContent = 'Copy';
    button.addEventListener('click', async () => {
      try {
        await navigator.clipboard.writeText(code.textContent);
        button.textContent = 'Copied';
        button.dataset.state = 'copied';
      } catch {
        button.textContent = 'Copy failed';
      }
      setTimeout(() => {
        button.textContent = 'Copy';
        delete button.dataset.state;
      }, COPIED_MS);
    });
    pre.append(button);
  };

  if (navigator.clipboard) document.querySelectorAll('pre').forEach(addCopyButton);
})();
