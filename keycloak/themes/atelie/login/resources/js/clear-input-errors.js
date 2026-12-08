document.addEventListener('input', function (event) {
  const field = event.target;
  if (!(field instanceof HTMLInputElement) || field.getAttribute('aria-invalid') !== 'true') return;
  field.setAttribute('aria-invalid', 'false');
  field.classList.remove('pf-m-error');
  const group = field.closest('.pf-c-form__group, .form-group');
  group?.querySelectorAll('.pf-m-error, #input-error').forEach(function (message) {
    message.hidden = true;
  });
});
