// The hero word's intro: the lit dots start as a field of stars and settle
// into letters. Some 490 SVG circles moving and fading one by one is more
// than a browser repaints smoothly, so while they fly the dots are drawn on
// one canvas lying exactly over the SVG; at the end the SVG takes over again.

import { gsap } from 'gsap';

type Dot = { cx: number; cy: number; r: number; fill: string; x: number; y: number; scale: number; opacity: number };

const dotsOf = (word: SVGSVGElement, group: string): Dot[] =>
  [...word.querySelectorAll<SVGCircleElement>(`${group} circle`)].map((c) => ({
    cx: c.cx.baseVal.value,
    cy: c.cy.baseVal.value,
    r: c.r.baseVal.value,
    fill: getComputedStyle(c).fill,
    x: 0, y: 0, scale: 1, opacity: 1,
  }));

/** Adds the word's intro to the start of the timeline. */
export function dotIntro(tl: gsap.core.Timeline, word: SVGSVGElement) {
  const canvas = document.createElement('canvas');
  const ctx = canvas.getContext('2d');
  if (!ctx) return; // the word simply stands there

  const box = word.viewBox.baseVal;
  const on = dotsOf(word, '.dotword-on');
  const off = dotsOf(word, '.dotword-off');
  const offCircle = word.querySelector('.dotword-off circle');

  // No size of its own, so the layout stays put. In the normal flow and
  // moved only by margins (a transform would lift it above the phone that
  // reaches into the word), so it scrolls along and paints just where the
  // SVG did. flow-root keeps those margins from collapsing into the h1's.
  const holder = document.createElement('div');
  holder.setAttribute('aria-hidden', 'true');
  holder.style.cssText = 'display:flow-root;width:0;height:0;pointer-events:none';
  canvas.style.cssText = 'display:block;max-width:none';
  holder.append(canvas);
  word.before(holder);
  word.style.opacity = '0'; // still there for screen readers

  let k = 1; // canvas pixels per SVG unit
  let ox = 0, oy = 0; // the SVG's corner on the canvas
  const place = () => {
    const r = word.getBoundingClientRect();
    const dpr = Math.min(devicePixelRatio, 2);
    // The whole scatter, but no wider than the page (a wider canvas would
    // make it scroll sideways) and not above its top.
    const left = Math.max(0, Math.floor(r.left - r.width * 0.32));
    const right = Math.min(document.documentElement.clientWidth, Math.ceil(r.right + r.width * 0.32));
    const top = Math.max(Math.ceil(-scrollY), Math.floor(r.top - r.height * 3.1));
    const bottom = Math.ceil(r.bottom + r.height * 2.6);
    const w = Math.max(0, right - left);
    const h = Math.max(0, bottom - top);
    canvas.width = Math.round(w * dpr);
    canvas.height = Math.round(h * dpr);
    canvas.style.width = `${w}px`;
    canvas.style.height = `${h}px`;
    const at = holder.getBoundingClientRect();
    canvas.style.marginLeft = `${left - at.left}px`;
    canvas.style.marginTop = `${top - at.top}px`;
    k = (r.width / box.width) * dpr;
    ox = (r.left - left) * dpr;
    oy = (r.top - top) * dpr;
  };

  const paint = (d: Dot, fill: string) => {
    if (d.opacity <= 0 || d.scale <= 0) return;
    ctx.globalAlpha = Math.min(1, d.opacity);
    ctx.fillStyle = fill;
    ctx.beginPath();
    ctx.arc(ox + (d.cx + d.x) * k, oy + (d.cy + d.y) * k, d.r * d.scale * k, 0, Math.PI * 2);
    ctx.fill();
  };
  const draw = () => {
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    // read every time: the theme can change while the dots are flying
    const offFill = offCircle ? getComputedStyle(offCircle).fill : '';
    for (const d of off) paint(d, offFill);
    for (const d of on) paint(d, d.fill);
  };
  const onResize = () => { place(); draw(); };

  tl.from(on, {
    x: () => gsap.utils.random(-box.width * 0.3, box.width * 0.3),
    y: () => gsap.utils.random(-box.height * 3, box.height * 2.5),
    scale: () => gsap.utils.random(0.2, 1.4),
    opacity: 0,
    duration: 1.6,
    stagger: { amount: 0.9, from: 'random' },
  }, 0);
  tl.from(off, { opacity: 0, duration: 1.2, stagger: { amount: 0.6, from: 'random' }, ease: 'power2.out' }, 0.5);
  // one drawing per frame, after all dots have moved
  const end = tl.duration();
  tl.to({}, {
    duration: end,
    onUpdate: draw,
    onComplete: () => {
      removeEventListener('resize', onResize);
      word.style.opacity = '';
      holder.remove();
    },
  }, 0);

  place();
  draw();
  addEventListener('resize', onResize);
}
