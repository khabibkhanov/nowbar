// Jonli kartalar faqat ekranda ko'rinib turganda harakatlanadi, fikr formasi /api/feedback'ga yuboradi.
const watch = new IntersectionObserver((entries) => {
  for (const { target, isIntersecting } of entries) target.classList.toggle('live', isIntersecting);
}, { threshold: 0.3 });
document.querySelectorAll('.scene').forEach((scene) => watch.observe(scene));

const form = document.getElementById('feedback');
const status = document.getElementById('feedback-status');
const submit = form.querySelector('[type="submit"]');

async function send() {
  try {
    const response = await fetch('/api/feedback', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ ...Object.fromEntries(new FormData(form)), source: 'site' }),
    });
    if (response.ok) return 'sent';
    return response.status === 429 ? 'limited' : 'failed';
  } catch {
    return 'failed';
  }
}

form.addEventListener('submit', async (event) => {
  event.preventDefault();
  submit.disabled = true;
  const result = await send();
  submit.disabled = false;
  status.textContent = form.dataset[result];
  if (result === 'sent') form.reset();
});
