// iPhone showcase (#1210, Pocket.astro). The stories are radio inputs, so picking works without this script.
// Scroll mode (the story's conditions, #1231): the showcase is sticky over one step marker per story; the marker crossing
// mid-viewport checks its story and the chosen story's rule fills as the scroll moves through it (`--p`). A pick scrolls
// to its marker, so the scroll and the phone agree.
// Otherwise autoplay: moves to the next story when the chosen one's rule finishes filling (CSS animation,
// `.pocket-autoplay`), paused while the section is off screen or hovered, stopped for good once the person picks a story.
// Reduced motion: neither.
const root = document.querySelector<HTMLElement>('[data-pocket]');
const markers = [...document.querySelectorAll<HTMLElement>('.pocket .pstep')];
const scrollMode = matchMedia('(min-width: 900px) and (min-height: 600px) and (prefers-reduced-motion: no-preference)');

if (root && 'IntersectionObserver' in window && scrollMode.matches && markers.length) {
  const inputs = [...root.querySelectorAll<HTMLInputElement>('input[name="pocket-story"]')];
  const inputFor = (id: string | undefined) => inputs.find((input) => input.value === id);
  let current = markers[0];

  const io = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        current = entry.target as HTMLElement;
        const input = inputFor(current.dataset.story);
        if (input) input.checked = true;
        progress();
      }
    },
    { rootMargin: '-50% 0px -50% 0px' },
  );
  markers.forEach((marker) => io.observe(marker));

  // Progress through the current marker: 0 when its top crosses mid-viewport, 1 one step-height later.
  let queued = false;
  function progress() {
    queued = false;
    const rect = current.getBoundingClientRect();
    const span = Math.min(rect.height, innerHeight * 0.7);
    const p = Math.max(0, Math.min(1, (innerHeight / 2 - rect.top) / span));
    root.style.setProperty('--p', p.toFixed(3));
  }
  addEventListener(
    'scroll',
    () => {
      if (queued) return;
      queued = true;
      requestAnimationFrame(progress);
    },
    { passive: true },
  );
  progress();

  // A person's pick (click, tap, arrow keys): scroll to its marker, just past mid-viewport.
  inputs.forEach((input) =>
    input.addEventListener('change', () => {
      const marker = markers.find((m) => m.dataset.story === input.value);
      if (!marker) return;
      scrollTo({ top: scrollY + marker.getBoundingClientRect().top - innerHeight / 2 + 2, behavior: 'smooth' });
    }),
  );
} else if (root && !matchMedia('(prefers-reduced-motion: reduce)').matches && 'IntersectionObserver' in window) {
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
