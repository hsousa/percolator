// Scroll-in reveals (#1203): marks `[data-reveal]` elements `.in` the first time they enter the viewport. Under reduced
// motion the CSS already shows everything, so there is nothing to observe.
const targets = document.querySelectorAll<HTMLElement>('[data-reveal]');
if (!matchMedia('(prefers-reduced-motion: reduce)').matches && 'IntersectionObserver' in window) {
  const observer = new IntersectionObserver(
    (entries) => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        entry.target.classList.add('in');
        observer.unobserve(entry.target);
      }
    },
    { rootMargin: '0px 0px -8% 0px' },
  );
  targets.forEach((target) => observer.observe(target));
} else {
  targets.forEach((target) => target.classList.add('in'));
}
