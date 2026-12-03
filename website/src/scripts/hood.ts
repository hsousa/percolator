// Home, the sections from #1232: SMIL packets in the architecture diagram ignore CSS motion queries, so they are paused under
// reduced motion. The agents' call log replays a demo session, lighting the tool chip each call uses; paused off
// screen; under reduced motion it shows a fixed excerpt.
const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;

if (reduce) {
  document.querySelectorAll<SVGSVGElement>('.diagram svg').forEach((svg) => svg.pauseAnimations?.());
}

const log = document.querySelector<HTMLElement>('[data-log]');
if (log) {
  const script: [direction: 'to' | 'from', name: string, text: string][] = [
    ['to', 'session_plan', '2 children: Shame the Snooze Button, Wing-Flap Haptics'],
    ['from', 'approved', 'by you, in the sidebar'],
    ['to', 'simulator_open', 'Goose Alarm on its own iPhone 17 Pro'],
    ['to', 'simulator_tap', '"Snooze"'],
    ['to', 'simulator_screenshot', '→ honk level 11, goose visibly larger'],
    ['to', 'workspace_reveal', 'Diff tab, so you see the new goose.png'],
    ['to', 'session_report', 'done'],
  ];
  const chips = new Map(
    [...document.querySelectorAll<HTMLElement>('[data-tools] [data-tool]')].map((chip) => [chip.dataset.tool, chip]),
  );
  const line = ([direction, name, text]: (typeof script)[number]) => {
    const row = document.createElement('div');
    const head = document.createElement('span');
    head.className = direction;
    head.textContent = `${direction === 'to' ? '→' : '←'} ${name}`;
    row.append(head, `  ${text}`);
    return row;
  };

  if (reduce) {
    script.slice(2).forEach((step) => {
      const row = line(step);
      row.className = 'on';
      log.append(row);
    });
    chips.get('simulator_tap')?.classList.add('hot');
  } else {
    let i = 0;
    let lit: HTMLElement | undefined;
    let visible = false;
    new IntersectionObserver(([entry]) => {
      visible = entry.isIntersecting;
    }).observe(log);
    const tick = () => {
      if (visible) {
        const step = script[i % script.length];
        if (i % script.length === 0) log.replaceChildren();
        const row = line(step);
        log.append(row);
        requestAnimationFrame(() => row.classList.add('on'));
        while (log.children.length > 5) log.firstElementChild?.remove();
        lit?.classList.remove('hot');
        lit = chips.get(step[1]);
        lit?.classList.add('hot');
        i += 1;
      }
      setTimeout(tick, i % script.length === 0 ? 2600 : 1300);
    };
    tick();
  }
}
