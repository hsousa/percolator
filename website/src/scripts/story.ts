// The home story (#1231, Story.astro). Cinema mode (CSS shows it on wide screens with motion and JS): one observer picks
// the step marker crossing mid-viewport; the stage's overlays and captions (`data-on` = steps) and the chapter tube
// follow. The running turn's timer ticks while the stage is on screen. Elsewhere the strip of cards needs no script.
// `?step=N` pins a state (screenshots and review).
const stage = document.querySelector<HTMLElement>('.story .stage');
const steps = [...document.querySelectorAll<HTMLElement>('.story .step')];
const cinema = matchMedia('(min-width: 900px) and (min-height: 600px) and (prefers-reduced-motion: no-preference)');

if (stage && steps.length && 'IntersectionObserver' in window) {
  const dots = [...stage.querySelectorAll<HTMLElement>('.tube-nav li')];
  const fill = stage.querySelector<HTMLElement>('.tube-nav .fill');
  const timer = stage.querySelector<HTMLElement>('[data-timer]');
  const shown = [...stage.querySelectorAll<HTMLElement>('[data-on]')].map(
    (el) => [el, (el.dataset.on ?? '').split(' ')] as const,
  );

  const set = (step: number) => {
    stage.dataset.step = String(step);
    for (const [el, on] of shown) el.classList.toggle('show', on.includes(String(step)));
    dots.forEach((dot, i) => {
      dot.classList.toggle('on', i === step);
      dot.classList.toggle('done', i < step);
    });
    fill?.style.setProperty('--fill', String(step / (steps.length - 1)));
  };

  const pinned = new URLSearchParams(location.search).get('step');
  set(pinned === null ? 0 : Number(pinned));

  if (pinned === null) {
    const io = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (entry.isIntersecting) set(Number((entry.target as HTMLElement).dataset.step));
        }
      },
      { rootMargin: '-50% 0px -50% 0px' },
    );
    steps.forEach((step) => io.observe(step));
  }

  // The turn's timer, from the capture's own reading (light and dark were captured at different moments).
  if (timer && cinema.matches) {
    let visible = false;
    new IntersectionObserver(([entry]) => {
      visible = entry.isIntersecting;
    }).observe(stage);
    const dark = matchMedia('(prefers-color-scheme: dark)');
    const start = () => (dark.matches ? 184 : 181);
    let seconds = start();
    const render = () => {
      timer.textContent = `${Math.floor(seconds / 60)}m ${String(seconds % 60).padStart(2, '0')}s`;
    };
    render();
    dark.addEventListener('change', () => {
      seconds = start();
      render();
    });
    setInterval(() => {
      if (!visible) return;
      seconds += 1;
      render();
    }, 1000);
  }
}
