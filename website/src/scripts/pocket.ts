// iPhone showcase autoplay (#1210). The stories are radio inputs (Pocket.astro), so picking works without this; it only
// moves to the next story when the chosen one's progress rule finishes filling (CSS animation, `.pocket-autoplay`),
// paused while the section is off screen or hovered, and stopped for good once the person picks a story themselves.
// Reduced motion: no autoplay at all.
const root = document.querySelector<HTMLElement>('[data-pocket]');
if (root && !matchMedia('(prefers-reduced-motion: reduce)').matches && 'IntersectionObserver' in window) {
  const inputs = [...root.querySelectorAll<HTMLInputElement>('input[name="pocket-story"]')];
  const stop = () => root.classList.remove('pocket-autoplay', 'pocket-paused');
  let hovered = false;
  let visible = false;
  const sync = () => root.classList.toggle('pocket-paused', hovered || !visible);

  root.classList.add('pocket-autoplay', 'pocket-paused');
  new IntersectionObserver(
    ([entry]) => {
      visible = entry.isIntersecting;
      sync();
    },
    { threshold: 0.45 },
  ).observe(root);
  root.addEventListener('pointerenter', () => {
    hovered = true;
    sync();
  });
  root.addEventListener('pointerleave', () => {
    hovered = false;
    sync();
  });
  root.addEventListener('animationend', (event) => {
    if (event.animationName !== 'pocket-fill' || !root.classList.contains('pocket-autoplay')) return;
    const next = inputs[(inputs.findIndex((input) => input.checked) + 1) % inputs.length];
    next.checked = true;
  });
  // A person's pick (click, tap, arrow keys) ends autoplay; the script's own `checked =` fires no event.
  inputs.forEach((input) => input.addEventListener('change', stop));
}
