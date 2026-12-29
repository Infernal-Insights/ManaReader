// The setup commands remain selectable without JavaScript or clipboard access.
for (const code of document.querySelectorAll('.step pre code')) {
  const button = document.createElement('button');
  button.type = 'button';
  button.className = 'copy';
  button.textContent = 'Copy';
  button.setAttribute('aria-live', 'polite');
  button.setAttribute('aria-describedby', code.parentElement.closest('section').querySelector('h3').id);
  let reset;
  button.addEventListener('click', async () => {
    clearTimeout(reset);
    try {
      await navigator.clipboard.writeText(code.textContent);
      button.textContent = 'Copied';
    } catch {
      const range = document.createRange();
      range.selectNodeContents(code);
      const selection = window.getSelection();
      selection.removeAllRanges();
      selection.addRange(range);
      button.textContent = 'Selected';
    }
    reset = setTimeout(() => { button.textContent = 'Copy'; }, 2500);
  });
  code.parentElement.classList.add('with-copy');
  code.after(button);
}
