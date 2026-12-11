import React, { useEffect, useRef } from 'react';
import type { ThemeMode } from '../hooks/useTheme';
import { PRISM_SEEDS, type PrismSeedId } from '../types/theme';

interface WorkspacePreviewProps {
  theme: ThemeMode;
  seed: PrismSeedId;
  onSelectSeed: (seed: PrismSeedId) => void;
}

const DEMO_W = 880;
const DEMO_H = 590;
const LOOP_MS = 19200;

interface Point {
  x: number;
  y: number;
}

interface CursorAct {
  t0: number;
  t1: number;
  to: () => Point;
}

interface TimelineEvent {
  at: number;
  fn: () => void;
}

interface ChannelSeed {
  id: string;
  name: string;
  kind: 'voice' | 'music' | 'locked';
  spacerBefore?: string;
  members: Array<{
    id: string;
    name: string;
    initials: string;
    color: string;
    badge?: 'flspeak' | 'bot';
    muted?: boolean;
  }>;
}

const CHANNELS: ChannelSeed[] = [
  {
    id: 'lobby',
    name: 'Lobby',
    kind: 'voice',
    members: [],
  },
  {
    id: 'lounge',
    name: 'Voice Lounge',
    kind: 'voice',
    spacerBefore: 'Voice Rooms',
    members: [
      {
        id: 'leo',
        name: 'Leo',
        initials: 'LE',
        color: '#3f7f9a',
        muted: true,
      },
    ],
  },
  {
    id: 'music',
    name: 'Music Room',
    kind: 'music',
    members: [
      {
        id: 'tsclaw',
        name: 'TSClaw',
        initials: 'TC',
        color: '#b07a2e',
        badge: 'bot',
      },
      {
        id: 'mia',
        name: 'Mia',
        initials: 'MI',
        color: '#7a5ea8',
        badge: 'flspeak',
      },
    ],
  },
  {
    id: 'study',
    name: 'Quiet Study',
    kind: 'locked',
    spacerBefore: 'Quiet',
    members: [
      {
        id: 'kai',
        name: 'Kai',
        initials: 'KA',
        color: '#4c8a5c',
      },
    ],
  },
];

// Winc-inspired smootherstep easing with slightly front-loaded progression
function easeMotion(t: number): number {
  const clamped = Math.max(0, Math.min(1, t));
  const u = Math.pow(clamped, 0.86);
  return u * u * u * (10 - 15 * u + 6 * u * u);
}

const SVG_SPEAKER =
  '<svg class="dm-ic" viewBox="0 0 24 24"><path d="M11 5 6 9H3v6h3l5 4zM15.5 8.5a5 5 0 0 1 0 7M18.5 5.5a9 9 0 0 1 0 13"/></svg>';
const SVG_MUSIC =
  '<svg class="dm-ic" viewBox="0 0 24 24"><path d="M9 18V5l12-2v13"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="16" r="3"/></svg>';
const SVG_LOCK =
  '<svg class="dm-ic dm-lock" viewBox="0 0 24 24"><rect x="5" y="11" width="14" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/></svg>';
const SVG_MUTE =
  '<svg class="dm-ic" viewBox="0 0 24 24"><path d="M12 2a3 3 0 0 0-3 3v4m0 4a3 3 0 0 0 5.1 2.1M19 10v2a7 7 0 0 1-.4 2.3M5 10v2a7 7 0 0 0 10.6 6M12 19v3M3 3l18 18"/></svg>';
const SVG_BOLT =
  '<svg class="dm-badge-ic is-fls" viewBox="0 0 24 24" aria-hidden="true"><path d="M13 2 4 14h7l-1 8 10-12h-7z"/></svg>';
const SVG_BOT =
  '<svg class="dm-badge-ic is-bot" viewBox="0 0 24 24" aria-hidden="true"><rect x="4" y="8" width="16" height="12" rx="4"/><path d="M12 4v4M9 13h.01M15 13h.01M9.5 17h5"/></svg>';

export const WorkspacePreview: React.FC<WorkspacePreviewProps> = ({
  theme,
  seed,
  onSelectSeed,
}) => {
  const stageRef = useRef<HTMLDivElement | null>(null);
  const winRef = useRef<HTMLDivElement | null>(null);

  useEffect(() => {
    const stage = stageRef.current;
    const win = winRef.current;
    if (!stage || !win) return;

    const q = <T extends HTMLElement = HTMLElement>(sel: string): T | null =>
      win.querySelector<T>(sel);

    const railHome = q('#dm-rail-home');
    const railSrv = q('#dm-rail-srv');
    const railInd = q('#dm-rail-ind');
    const railDot = q('#dm-rail-dot');
    const homeView = q('#dm-home');
    const wsView = q('#dm-ws');
    const srvRow = q('#dm-srv-row');
    const rowStatus = q('#dm-row-status');
    const treeEl = q('#dm-tree');
    const dockChannel = q('#dm-dock-ch');
    const chatTitle = q('#dm-chat-title');
    const msgsEl = q('#dm-msgs');
    const composer = q('#dm-composer');
    const typedEl = q('#dm-typed');
    const phEl = q('#dm-ph');
    const sendBtn = q('#dm-send');
    const cmdPopup = q('#dm-cmd-popup');
    const cmdItem = q('#dm-cmd-item');
    const meterEl = q('#dm-meter');
    const cursorEl = q('#dm-cursor');
    const cursorIcon = q('#dm-cursor-icon');

    if (
      !railHome ||
      !railSrv ||
      !railInd ||
      !railDot ||
      !homeView ||
      !wsView ||
      !srvRow ||
      !rowStatus ||
      !treeEl ||
      !dockChannel ||
      !chatTitle ||
      !msgsEl ||
      !composer ||
      !typedEl ||
      !phEl ||
      !sendBtn ||
      !cmdPopup ||
      !cmdItem ||
      !meterEl ||
      !cursorEl ||
      !cursorIcon
    ) {
      return;
    }

    // Build 16 voice meter bars matching the floating voice dock in real client
    const BAR_COUNT = 16;
    meterEl.innerHTML = '<i></i>'.repeat(BAR_COUNT);
    const bars = Array.from(meterEl.children) as HTMLElement[];
    const barLevels = new Float32Array(BAR_COUNT);

    // Responsive uniform scaling of the 880x590 desktop window
    const updateScale = () => {
      const available = stage.clientWidth;
      if (!available) return;
      const ratio = Math.min(1, available / DEMO_W);
      win.style.transform = `scale(${ratio})`;
      stage.style.height = `${Math.round(DEMO_H * ratio)}px`;
    };
    updateScale();
    const ro = new ResizeObserver(updateScale);
    ro.observe(stage);

    const getScale = () => {
      const rect = win.getBoundingClientRect();
      return rect.width > 0 ? rect.width / DEMO_W : 1;
    };

    const pointOf = (target: HTMLElement | string, dx = 0.5, dy = 0.5): Point => {
      const el = typeof target === 'string' ? q(target) : target;
      if (!el) return { x: 640, y: 500 };
      const r = el.getBoundingClientRect();
      const w = win.getBoundingClientRect();
      const s = getScale();
      return {
        x: (r.left - w.left + r.width * dx) / s,
        y: (r.top - w.top + r.height * dy) / s,
      };
    };

    const moveIndicator = (target: HTMLElement) => {
      const p = pointOf(target, 0.5, 0.5);
      railInd.style.transform = `translateY(${p.y - 10}px)`;
    };

    const timeouts = new Set<number>();
    const schedule = (fn: () => void, ms: number) => {
      const id = window.setTimeout(() => {
        timeouts.delete(id);
        fn();
      }, ms);
      timeouts.add(id);
    };
    const clearScheduled = () => {
      timeouts.forEach((id) => window.clearTimeout(id));
      timeouts.clear();
    };

    const createMemberEl = (
      id: string,
      name: string,
      initials: string,
      color: string,
      delayIdx: number,
      opts?: { badge?: 'flspeak' | 'bot'; muted?: boolean; self?: boolean }
    ) => {
      const el = document.createElement('div');
      el.className = `dm-mem dm-enter${opts?.self ? ' is-self' : ''}`;
      el.dataset.member = id;
      el.style.setProperty('--d', `${delayIdx * 45}ms`);
      const badgeHtml =
        opts?.badge === 'flspeak'
          ? SVG_BOLT
          : opts?.badge === 'bot'
            ? SVG_BOT
            : '';
      const muteHtml = opts?.muted ? `<span class="dm-flag">${SVG_MUTE}</span>` : '';
      el.innerHTML = `<span class="dm-mav" style="background:${color}">${initials}</span><span class="dm-mname">${name}</span>${badgeHtml}${muteHtml}`;
      return el;
    };

    const buildTree = () => {
      treeEl.innerHTML = '';
      let idx = 0;
      for (const ch of CHANNELS) {
        if (ch.spacerBefore) {
          const sp = document.createElement('div');
          sp.className = 'dm-spacer dm-enter';
          sp.style.setProperty('--d', `${idx++ * 40}ms`);
          sp.textContent = `───  ${ch.spacerBefore}  ───`;
          treeEl.append(sp);
        }
        const row = document.createElement('div');
        row.className = `dm-ch dm-enter${ch.id === 'lobby' ? ' is-cur' : ''}`;
        row.id = `dm-ch-${ch.id}`;
        row.style.setProperty('--d', `${idx++ * 45}ms`);
        const iconHtml = ch.kind === 'music' ? SVG_MUSIC : SVG_SPEAKER;
        const lockHtml = ch.kind === 'locked' ? SVG_LOCK : '';
        row.innerHTML = `<span class="dm-ch-ic">${iconHtml}</span><span class="dm-ch-name">${ch.name}</span>${lockHtml}`;

        const list = document.createElement('div');
        list.className = 'dm-mlist';
        list.id = `dm-ml-${ch.id}`;

        if (ch.id === 'lobby') {
          list.append(
            createMemberEl('self', 'Alex', 'AL', 'var(--dm-primary)', idx++, {
              badge: 'flspeak',
              self: true,
            })
          );
        }
        for (const m of ch.members) {
          list.append(
            createMemberEl(m.id, m.name, m.initials, m.color, idx++, {
              badge: m.badge,
              muted: m.muted,
            })
          );
        }
        treeEl.append(row, list);
      }
    };

    const addMessage = (opts: {
      who: string;
      initials: string;
      color: string;
      time: string;
      text: string;
      badge?: 'bot' | 'flspeak';
      system?: boolean;
      code?: string;
    }) => {
      const item = document.createElement('div');
      item.className = `dm-msg dm-enter${opts.system ? ' is-sys' : ''}`;
      const badgeHtml =
        opts.badge === 'bot'
          ? '<span class="dm-msg-tag">BOT</span>'
          : opts.badge === 'flspeak'
            ? SVG_BOLT
            : '';
      const codeHtml = opts.code ? `<span class="dm-msg-code">${opts.code}</span>` : '';
      item.innerHTML = `
        <span class="dm-mav dm-msg-av" style="background:${opts.color}">${opts.initials}</span>
        <div class="dm-msg-body">
          <div class="dm-msg-head"><b>${opts.who}</b>${badgeHtml}<time>${opts.time}</time></div>
          <div class="dm-msg-text">${codeHtml}${opts.text}</div>
        </div>
      `;
      msgsEl.append(item);
    };

    const seedLobbyMessages = () => {
      msgsEl.innerHTML = '';
      const heading = document.createElement('div');
      heading.className = 'dm-server-banner';
      heading.textContent = 'Server Messages';
      msgsEl.append(heading);
      addMessage({
        who: 'Northstar Voice',
        initials: 'NV',
        color: 'var(--dm-primary)',
        time: '14:20',
        text: 'Welcome to Northstar Voice. Self-hosted TeamSpeak — direct Opus audio, zero cloud relay.',
        system: true,
      });
    };

    const seedMusicMessages = () => {
      msgsEl.innerHTML = '';
      addMessage({
        who: 'TSClaw',
        initials: 'TC',
        color: '#b07a2e',
        time: '14:28',
        badge: 'bot',
        text: 'Now playing: Night Drive — Synthwave Radio (48 kHz Opus)',
      });
      addMessage({
        who: 'Mia',
        initials: 'MI',
        color: '#7a5ea8',
        time: '14:31',
        badge: 'flspeak',
        text: 'wait did you catch that synth drop? clip the last 15s',
      });
    };

    const fadeThrough = (from: HTMLElement, to: HTMLElement, ms = 300) => {
      from
        .animate([{ opacity: 1 }, { opacity: 0 }], {
          duration: ms * 0.3,
          easing: 'cubic-bezier(.4,0,1,1)',
          fill: 'forwards',
        })
        .addEventListener('finish', () => {
          from.hidden = true;
          from.getAnimations().forEach((a) => a.cancel());
          to.hidden = false;
          to.animate(
            [
              { opacity: 0, transform: 'scale(.94)' },
              { opacity: 1, transform: 'none' },
            ],
            {
              duration: ms * 0.7,
              easing: 'cubic-bezier(0,0,.2,1)',
            }
          );
        });
    };

    const flipMove = (node: HTMLElement, newParent: HTMLElement) => {
      const a = node.getBoundingClientRect();
      newParent.append(node);
      const b = node.getBoundingClientRect();
      const s = getScale();
      node.classList.remove('dm-enter');
      node.animate(
        [
          {
            transform: `translate(${(a.left - b.left) / s}px, ${(a.top - b.top) / s}px)`,
          },
          { transform: 'none' },
        ],
        { duration: 380, easing: 'cubic-bezier(.65,0,.35,1)' }
      );
    };

    const speaking: Record<string, boolean> = {};
    const setSpeaking = (id: string, on: boolean) => {
      const el = win.querySelector<HTMLElement>(`.dm-mem[data-member="${id}"]`);
      if (el) el.classList.toggle('is-speaking', on);
      speaking[id] = on;
    };

    const spawnRipple = (p: Point) => {
      const r = document.createElement('i');
      r.className = 'dm-ripple';
      r.style.left = `${p.x}px`;
      r.style.top = `${p.y}px`;
      win.append(r);
      r.addEventListener('animationend', () => r.remove());
    };

    let downUntil = 0;
    let nowT = 0;
    const BASE_ANGLE = Math.atan2(-1, -1);
    const restPoint = (): Point => ({ x: 700, y: 520 });
    let cursorPos: Point = restPoint();
    let heading = BASE_ANGLE;
    let actFrom: Point | null = null;
    let activeAct: CursorAct | null = null;

    const placeCursor = (p: Point, aim: boolean) => {
      const dx = p.x - cursorPos.x;
      const dy = p.y - cursorPos.y;
      if (!aim) {
        heading += (BASE_ANGLE - heading) * 0.14;
      } else if (Math.hypot(dx, dy) > 0.7) {
        const h = Math.atan2(dy, dx);
        heading +=
          Math.atan2(Math.sin(h - heading), Math.cos(h - heading)) * 0.12;
      }
      cursorPos = p;
      cursorEl.style.transform = `translate3d(${p.x - 2}px, ${p.y - 2}px, 0)`;
      cursorIcon.style.rotate = `${(heading - BASE_ANGLE) * 0.35}rad`;
    };

    const pressEl = (el: HTMLElement | null, ms = 140) => {
      if (!el) return;
      el.classList.add('is-pressed');
      downUntil = nowT + ms;
      spawnRipple(cursorPos);
      schedule(() => el.classList.remove('is-pressed'), ms);
    };

    const swapTitle = (text: string) => {
      chatTitle.style.opacity = '0';
      chatTitle.style.transform = 'translateY(-4px)';
      schedule(() => {
        chatTitle.textContent = text;
        chatTitle.style.opacity = '1';
        chatTitle.style.transform = 'none';
      }, 140);
    };

    const resetHome = (connectedBefore: boolean) => {
      srvRow.classList.remove('is-hover', 'is-connecting', 'is-pressed');
      rowStatus.textContent = connectedBefore ? 'Just now' : '2h ago';
    };

    const resetAll = () => {
      clearScheduled();
      resetHome(false);
      wsView.hidden = true;
      homeView.hidden = false;
      homeView.getAnimations().forEach((a) => a.cancel());
      wsView.getAnimations().forEach((a) => a.cancel());
      msgsEl.innerHTML = '';
      typedEl.textContent = '';
      phEl.style.display = '';
      phEl.textContent = 'Message Lobby';
      chatTitle.textContent = 'Lobby';
      dockChannel.textContent = 'Lobby';
      composer.classList.remove('is-focus');
      sendBtn.classList.remove('is-ready');
      cmdPopup.classList.remove('is-open');
      cmdItem.classList.remove('is-hover');
      railHome.classList.add('is-active');
      railSrv.classList.remove('is-active');
      railDot.classList.remove('is-on');
      moveIndicator(railHome);
      Object.keys(speaking).forEach((k) => {
        speaking[k] = false;
      });
      cursorPos = restPoint();
      heading = BASE_ANGLE;
      placeCursor(cursorPos, false);
    };

    const TYPE_CMD = '!replay 15';

    const acts: CursorAct[] = [
      { t0: 500, t1: 1450, to: () => pointOf(srvRow, 0.42, 0.54) },
      { t0: 3000, t1: 4100, to: () => pointOf('#dm-ch-music', 0.42, 0.5) },
      { t0: 6200, t1: 7100, to: () => pointOf(composer, 0.34, 0.5) },
      { t0: 8700, t1: 9350, to: () => pointOf(cmdItem, 0.38, 0.5) },
      { t0: 10200, t1: 10750, to: () => pointOf(sendBtn, 0.5, 0.5) },
      { t0: 14800, t1: 15850, to: () => pointOf(railHome, 0.5, 0.5) },
      { t0: 16500, t1: 18000, to: restPoint },
    ];

    const events: TimelineEvent[] = [
      { at: 1500, fn: () => srvRow.classList.add('is-hover') },
      { at: 1800, fn: () => pressEl(srvRow) },
      {
        at: 1920,
        fn: () => {
          srvRow.classList.add('is-connecting');
          rowStatus.textContent = 'Connecting';
        },
      },
      {
        at: 2350,
        fn: () => {
          buildTree();
          seedLobbyMessages();
          railHome.classList.remove('is-active');
          railSrv.classList.add('is-active');
          railDot.classList.add('is-on');
          moveIndicator(railSrv);
          fadeThrough(homeView, wsView);
        },
      },
      { at: 3200, fn: () => setSpeaking('mia', true) },
      {
        at: 4150,
        fn: () => q('#dm-ch-music')?.classList.add('is-hover'),
      },
      { at: 4300, fn: () => pressEl(q('#dm-ch-music'), 75) },
      { at: 4460, fn: () => pressEl(q('#dm-ch-music'), 75) },
      {
        at: 4620,
        fn: () => {
          q('#dm-ch-music')?.classList.remove('is-hover');
          q('#dm-ch-lobby')?.classList.remove('is-cur');
          q('#dm-ch-music')?.classList.add('is-cur');
          const selfEl = win.querySelector<HTMLElement>(
            '.dm-mem[data-member="self"]'
          );
          const targetList = q('#dm-ml-music');
          if (selfEl && targetList) {
            flipMove(selfEl, targetList);
          }
          dockChannel.textContent = 'Music Room';
          phEl.textContent = 'Message Music Room';
          swapTitle('Music Room');
          seedMusicMessages();
        },
      },
      { at: 5800, fn: () => setSpeaking('mia', false) },
      {
        at: 7150,
        fn: () => {
          pressEl(composer, 100);
          composer.classList.add('is-focus');
          phEl.style.display = 'none';
        },
      },
      {
        at: 7600,
        fn: () => {
          typedEl.textContent = '!';
          sendBtn.classList.add('is-ready');
          cmdPopup.classList.add('is-open');
        },
      },
      { at: 9380, fn: () => cmdItem.classList.add('is-hover') },
      {
        at: 9650,
        fn: () => {
          pressEl(cmdItem, 110);
          typedEl.textContent = TYPE_CMD;
          cmdPopup.classList.remove('is-open');
          cmdItem.classList.remove('is-hover');
        },
      },
      {
        at: 10820,
        fn: () => {
          pressEl(sendBtn, 110);
          addMessage({
            who: 'Alex',
            initials: 'AL',
            color: 'var(--dm-primary)',
            time: 'now',
            badge: 'flspeak',
            code: '!replay 15',
            text: '',
          });
          typedEl.textContent = '';
          phEl.style.display = '';
          sendBtn.classList.remove('is-ready');
        },
      },
      {
        at: 11550,
        fn: () => {
          setSpeaking('tsclaw', true);
          addMessage({
            who: 'TSClaw',
            initials: 'TC',
            color: '#b07a2e',
            time: 'now',
            badge: 'bot',
            text: 'Replaying last 15s voice clip in Music Room · 0:15',
          });
        },
      },
      {
        at: 14100,
        fn: () => {
          setSpeaking('tsclaw', false);
          composer.classList.remove('is-focus');
        },
      },
      { at: 15900, fn: () => pressEl(railHome, 110) },
      {
        at: 16120,
        fn: () => {
          railHome.classList.add('is-active');
          railSrv.classList.remove('is-active');
          moveIndicator(railHome);
          Object.keys(speaking).forEach((k) => {
            speaking[k] = false;
          });
          resetHome(true);
          fadeThrough(wsView, homeView);
        },
      },
    ];

    const prefersReducedMotion =
      typeof window !== 'undefined' &&
      window.matchMedia?.('(prefers-reduced-motion: reduce)').matches;

    if (prefersReducedMotion) {
      // Render a crisp static connected workspace state with OpenProtocol popup visible
      buildTree();
      q('#dm-ch-lobby')?.classList.remove('is-cur');
      q('#dm-ch-music')?.classList.add('is-cur');
      const selfEl = win.querySelector<HTMLElement>('.dm-mem[data-member="self"]');
      const targetList = q('#dm-ml-music');
      if (selfEl && targetList) targetList.append(selfEl);
      seedMusicMessages();
      homeView.hidden = true;
      wsView.hidden = false;
      railHome.classList.remove('is-active');
      railSrv.classList.add('is-active');
      railDot.classList.add('is-on');
      dockChannel.textContent = 'Music Room';
      chatTitle.textContent = 'Music Room';
      phEl.style.display = 'none';
      typedEl.textContent = '!';
      cmdPopup.classList.add('is-open');
      setSpeaking('mia', true);
      cursorEl.style.display = 'none';
      moveIndicator(railSrv);
      bars.forEach((bar, i) => {
        const h = 0.25 + 0.55 * Math.abs(Math.sin(i * 0.65 + 0.4));
        bar.style.transform = `scaleY(${h.toFixed(2)})`;
      });
      return () => {
        ro.disconnect();
        clearScheduled();
      };
    }

    resetAll();
    let rafId = 0;
    let startTs = performance.now();
    let lastT = 0;
    let paused = false;
    let pausedAt = 0;
    let isVisible = true;
    let isInView = true;

    const frame = (ts: number) => {
      if (paused) return;
      const t = (ts - startTs) % LOOP_MS;
      if (t < lastT - 1000) {
        resetAll();
      }
      for (const ev of events) {
        if (ev.at > lastT && ev.at <= t) {
          ev.fn();
        }
      }
      lastT = t;
      nowT = t;

      const act = acts.find((a) => t >= a.t0 && t < a.t1) ?? null;
      if (act) {
        if (activeAct !== act) {
          activeAct = act;
          actFrom = { ...cursorPos };
        }
        const to = act.to();
        const k = easeMotion((t - act.t0) / (act.t1 - act.t0));
        const fromPt = actFrom ?? cursorPos;
        placeCursor(
          {
            x: fromPt.x + (to.x - fromPt.x) * k,
            y: fromPt.y + (to.y - fromPt.y) * k,
          },
          true
        );
      } else {
        activeAct = null;
        placeCursor(cursorPos, false);
      }
      cursorEl.classList.toggle('is-down', t < downUntil);

      // Live 16-bar voice activity meter inside the floating voice dock
      const someoneSpeaking = Object.values(speaking).some(Boolean);
      for (let i = 0; i < BAR_COUNT; i++) {
        const target = someoneSpeaking
          ? 0.22 +
            0.78 *
              Math.abs(
                Math.sin(ts / 125 + i * 0.58) * Math.cos(ts / 310 + i * 0.27)
              )
          : 0.14;
        barLevels[i] += (target - barLevels[i]) * 0.24;
        bars[i].style.transform = `scaleY(${barLevels[i].toFixed(3)})`;
      }

      rafId = window.requestAnimationFrame(frame);
    };

    const syncPause = () => {
      const shouldPause = !isVisible || !isInView;
      if (shouldPause === paused) return;
      paused = shouldPause;
      if (paused) {
        pausedAt = performance.now();
        window.cancelAnimationFrame(rafId);
      } else {
        startTs += performance.now() - pausedAt;
        rafId = window.requestAnimationFrame(frame);
      }
    };

    const handleVis = () => {
      isVisible = !document.hidden;
      syncPause();
    };
    document.addEventListener('visibilitychange', handleVis);

    const io = new IntersectionObserver(
      (entries) => {
        isInView = entries[0]?.isIntersecting ?? true;
        syncPause();
      },
      { threshold: 0.05 }
    );
    io.observe(stage);

    rafId = window.requestAnimationFrame(frame);

    return () => {
      window.cancelAnimationFrame(rafId);
      document.removeEventListener('visibilitychange', handleVis);
      io.disconnect();
      ro.disconnect();
      clearScheduled();
    };
  }, []);

  return (
    <div className="workspace-preview-stage">
      <div className="demo-viewport" ref={stageRef}>
        <div
          className="dm-win"
          ref={winRef}
          data-theme={theme}
          data-seed={seed}
          aria-label="FlSpeak desktop client live showcase"
        >
          {/* Left Navigation Rail */}
          <aside className="dm-rail">
            <div className="dm-lights" aria-hidden="true">
              <i />
              <i />
              <i />
            </div>

            <div className="dm-rail-toggle" aria-hidden="true">
              <svg className="dm-ic" viewBox="0 0 24 24">
                <rect x="3" y="4" width="18" height="16" rx="3" />
                <path d="M9 4v16M5.5 8.5h1M5.5 11.5h1M5.5 14.5h1" />
              </svg>
            </div>

            <div className="dm-rail-ind" id="dm-rail-ind" />

            <div className="dm-rail-item is-first is-active" id="dm-rail-home">
              <svg
                className="dm-ic"
                viewBox="0 0 24 24"
                style={{ fill: 'currentColor', stroke: 'none' }}
              >
                <path d="M3 10.6 12 3.2l9 7.4V20a1 1 0 0 1-1 1h-5.2v-5.6H9.2V21H4a1 1 0 0 1-1-1z" />
              </svg>
            </div>

            <div className="dm-rail-item" id="dm-rail-srv">
              <span className="dm-clover">
                <svg className="dm-clover-bg" viewBox="0 0 30 30">
                  <circle cx="10" cy="10" r="9" />
                  <circle cx="20" cy="10" r="9" />
                  <circle cx="10" cy="20" r="9" />
                  <circle cx="20" cy="20" r="9" />
                </svg>
                <svg
                  className="dm-ic dm-clover-fg"
                  viewBox="0 0 24 24"
                  aria-hidden="true"
                >
                  <path d="M12 3 14.6 9.4 21 12l-6.4 2.6L12 21l-2.6-6.4L3 12l6.4-2.6z" />
                </svg>
              </span>
              <span className="dm-rail-dot" id="dm-rail-dot" />
            </div>

            <div className="dm-rail-spacer" />

            <div className="dm-rail-bottom" aria-hidden="true">
              <svg className="dm-ic" viewBox="0 0 24 24">
                <path d="M12 5v14M5 12h14" />
              </svg>
              <svg className="dm-ic" viewBox="0 0 24 24">
                <path d="M12.2 2h-.4a2 2 0 0 0-2 2v.2a2 2 0 0 1-1 1.7l-.4.3a2 2 0 0 1-2 0l-.2-.1a2 2 0 0 0-2.7.7l-.2.4a2 2 0 0 0 .7 2.7l.2.1a2 2 0 0 1 1 1.7v.5a2 2 0 0 1-1 1.7l-.2.1a2 2 0 0 0-.7 2.7l.2.4a2 2 0 0 0 2.7.7l.2-.1a2 2 0 0 1 2 0l.4.3a2 2 0 0 1 1 1.7v.2a2 2 0 0 0 2 2h.4a2 2 0 0 0 2-2v-.2a2 2 0 0 1 1-1.7l.4-.3a2 2 0 0 1 2 0l.2.1a2 2 0 0 0 2.7-.7l.2-.4a2 2 0 0 0-.7-2.7l-.2-.1a2 2 0 0 1-1-1.7v-.5a2 2 0 0 1 1-1.7l.2-.1a2 2 0 0 0 .7-2.7l-.2-.4a2 2 0 0 0-2.7-.7l-.2.1a2 2 0 0 1-2 0l-.4-.3a2 2 0 0 1-1-1.7V4a2 2 0 0 0-2-2z" />
                <circle cx="12" cy="12" r="3" />
              </svg>
            </div>
          </aside>

          <div className="dm-main">
            {/* Home View: 1:1 connect_page.dart with clean waveform-free IdentityCard */}
            <section className="dm-view dm-home" id="dm-home">
              <div className="dm-page-title">Home</div>

              <div className="dm-home-grid">
                <div className="dm-home-left">
                  <div className="dm-greet">
                    <small>Good afternoon, Alex</small>
                    <h2>Where to chat today?</h2>
                  </div>

                  <div className="dm-servers-head">
                    <b>Servers</b>
                    <span className="dm-round-btn" aria-hidden="true">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <circle cx="11" cy="11" r="7" />
                        <path d="m20 20-3.5-3.5" />
                      </svg>
                    </span>
                    <span className="dm-add-pill" aria-hidden="true">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <circle cx="12" cy="12" r="9" />
                        <path d="M12 8v8M8 12h8" />
                      </svg>
                      Add server
                    </span>
                  </div>

                  <div className="dm-srv-row" id="dm-srv-row">
                    <span className="dm-clover is-lg">
                      <svg className="dm-clover-bg" viewBox="0 0 30 30">
                        <circle cx="10" cy="10" r="9" />
                        <circle cx="20" cy="10" r="9" />
                        <circle cx="10" cy="20" r="9" />
                        <circle cx="20" cy="20" r="9" />
                      </svg>
                      <svg
                        className="dm-ic dm-clover-fg"
                        viewBox="0 0 24 24"
                        aria-hidden="true"
                      >
                        <path d="M12 3 14.6 9.4 21 12l-6.4 2.6L12 21l-2.6-6.4L3 12l6.4-2.6z" />
                      </svg>
                    </span>
                    <div className="dm-srv-meta">
                      <div>Northstar Voice</div>
                      <span>ts.example.com:9987</span>
                    </div>
                    <div className="dm-srv-status">
                      <i className="dm-spin" />
                      <span id="dm-row-status">2h ago</span>
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <path d="M5 12h14M13 6l6 6-6 6" />
                      </svg>
                    </div>
                  </div>
                </div>

                {/* Clean compact IdentityCard (no decorative waveform banner) */}
                <div className="dm-idcard">
                  <div className="dm-id-avatar">AL</div>
                  <small>Current identity</small>
                  <b>Alex</b>
                  <div className="dm-id-btn">
                    <svg className="dm-ic" viewBox="0 0 24 24">
                      <rect x="3" y="7" width="18" height="13" rx="2" />
                      <path d="M9 7V4h6v3M7 16h4M7 13h3M15.5 13.5a1.5 1.5 0 1 0 0-.01" />
                    </svg>
                    Manage identity
                  </div>
                </div>
              </div>
            </section>

            {/* Workspace View: 1:1 channel_pane.dart + chat_pane.dart */}
            <section className="dm-view dm-ws" id="dm-ws" hidden>
              <div className="dm-chan-pane">
                <div className="dm-chan-head">
                  <svg className="dm-ic dm-srv-ic" viewBox="0 0 24 24">
                    <rect x="3" y="4" width="18" height="7" rx="2" />
                    <rect x="3" y="13" width="18" height="7" rx="2" />
                    <path d="M7 7.5h.01M7 16.5h.01" />
                  </svg>
                  <b>Northstar Voice</b>
                </div>

                <div className="dm-chan-label">Channels</div>
                <div className="dm-tree" id="dm-tree" />

                {/* Floating Voice Control Dock (bottom of channel pane) */}
                <div className="dm-voice-dock">
                  <div className="dm-dock-top">
                    <svg className="dm-ic dm-dock-sig" viewBox="0 0 24 24">
                      <path d="M5 12.6a10 10 0 0 1 14 0M8.5 16.1a5 5 0 0 1 7 0M12 19.5h.01" />
                    </svg>
                    <div className="dm-dock-info">
                      <div className="dm-dock-state">Voice connected</div>
                      <div className="dm-dock-ch" id="dm-dock-ch">
                        Lobby
                      </div>
                    </div>
                    <span className="dm-dock-btn" aria-hidden="true">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <rect x="3" y="4" width="18" height="12" rx="2" />
                        <path d="M8 20h8M12 16v4M10 10l2-2 2 2M12 8v4" />
                      </svg>
                    </span>
                    <span className="dm-dock-hangup" aria-hidden="true">
                      <svg
                        className="dm-ic"
                        viewBox="0 0 24 24"
                        style={{ fill: 'currentColor', stroke: 'none' }}
                      >
                        <path d="M4.3 15.2c4.4-3.2 11-3.2 15.4 0 .6.4.8 1.2.4 1.8l-1.5 2.2c-.4.6-1.2.8-1.8.4l-2.3-1.4a1.2 1.2 0 0 1-.6-1v-1.5a12.8 12.8 0 0 0-3.8 0v1.5c0 .4-.2.8-.6 1l-2.3 1.4c-.6.4-1.4.2-1.8-.4L3.9 17c-.4-.6-.2-1.4.4-1.8z" />
                      </svg>
                    </span>
                  </div>
                  <div className="dm-dock-div" />
                  <div className="dm-dock-bottom">
                    <div className="dm-meter" id="dm-meter" />
                    <span className="dm-dock-ic" aria-hidden="true">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <rect x="9" y="2" width="6" height="12" rx="3" />
                        <path d="M5 10v2a7 7 0 0 0 14 0v-2M12 19v3" />
                      </svg>
                    </span>
                    <span className="dm-dock-ic" aria-hidden="true">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <path d="M4 14v-2a8 8 0 0 1 16 0v2" />
                        <rect x="3" y="13" width="4" height="7" rx="1.5" />
                        <rect x="17" y="13" width="4" height="7" rx="1.5" />
                      </svg>
                    </span>
                    <span className="dm-dock-ic" aria-hidden="true">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <circle cx="12" cy="12" r="9" />
                        <path d="M12 7v5l3 2" />
                      </svg>
                    </span>
                  </div>
                </div>
              </div>

              {/* Right Content / Chat Pane */}
              <div className="dm-chat-pane">
                <div className="dm-chat-head">
                  <b className="dm-chat-title" id="dm-chat-title">
                    Lobby
                  </b>

                  {/* Floating 4-icon Segmented Tab Bar with Prism LiquidGlassStyle.pill */}
                  <div className="dm-tab-pill prism-glass-pill" aria-hidden="true">
                    <span className="dm-tab-item is-active">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <path d="M21 12a8.5 8.5 0 0 1-8.5 8.5H4l1.9-3.6A8.5 8.5 0 1 1 21 12z" />
                      </svg>
                    </span>
                    <span className="dm-tab-item">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <rect x="3" y="5" width="18" height="14" rx="2.5" />
                        <circle cx="8.5" cy="10" r="1.5" />
                        <path d="m21 15-4.5-4.5L9 18" />
                      </svg>
                    </span>
                    <span className="dm-tab-item">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z" />
                      </svg>
                    </span>
                    <span className="dm-tab-item">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <circle cx="12" cy="12" r="9" />
                        <path d="M12 16v-4M12 8h.01" />
                      </svg>
                    </span>
                  </div>
                </div>

                <div className="dm-msgs" id="dm-msgs" />

                <div className="dm-composer-area">
                  {/* OpenProtocol Bot Command Autocomplete Popup (LiquidGlassStyle.pill) */}
                  <div
                    className="dm-cmd-popup prism-glass-pill"
                    id="dm-cmd-popup"
                  >
                    <div className="dm-cmd-item" id="dm-cmd-item">
                      <span className="dm-cmd-name">!replay</span>
                      <span className="dm-cmd-args">[seconds] [@nick]</span>
                      <span className="dm-cmd-desc">
                        Replay recent voice clip
                      </span>
                      <span className="dm-cmd-bot">TSClaw</span>
                    </div>
                  </div>

                  {/* Floating Pill Composer (LiquidGlassStyle.pill) */}
                  <div className="dm-composer prism-glass-pill" id="dm-composer">
                    <span className="dm-comp-ic" aria-hidden="true">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <path d="M21 12a8.5 8.5 0 0 1-8.5 8.5H4l1.9-3.6A8.5 8.5 0 1 1 21 12z" />
                      </svg>
                    </span>
                    <span className="dm-comp-ic" aria-hidden="true">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <rect x="3" y="5" width="18" height="14" rx="2.5" />
                        <circle cx="8.5" cy="10" r="1.5" />
                        <path d="m21 15-4.5-4.5L9 18" />
                      </svg>
                    </span>
                    <div className="dm-comp-field">
                      <span id="dm-typed" />
                      <span className="dm-caret" />
                      <span className="dm-ph" id="dm-ph">
                        Message Lobby
                      </span>
                    </div>
                    <span className="dm-send" id="dm-send" aria-hidden="true">
                      <svg className="dm-ic" viewBox="0 0 24 24">
                        <path d="M22 2 11 13M22 2l-7 20-4-9-9-4z" />
                      </svg>
                    </span>
                  </div>
                </div>
              </div>
            </section>
          </div>

          {/* Scripted Pointer */}
          <div className="dm-cursor" id="dm-cursor" aria-hidden="true">
            <span className="dm-cursor-icon" id="dm-cursor-icon">
              <svg viewBox="0 0 16 16">
                <path d="M2 2L14 6.7L8.7 8.7L6.7 14Z" />
              </svg>
            </span>
          </div>
        </div>
      </div>

      {/* Minimal 5-dot Prism seed color swatch bar */}
      <div
        className="prism-seed-bar"
        role="radiogroup"
        aria-label="Prism theme accent"
      >
        {PRISM_SEEDS.map((opt) => {
          const active = opt.id === seed;
          return (
            <button
              key={opt.id}
              type="button"
              role="radio"
              aria-checked={active}
              aria-label={opt.label}
              title={opt.label}
              className={`prism-seed-dot${active ? ' is-active' : ''}`}
              style={{ '--swatch': opt.swatch } as React.CSSProperties}
              onClick={() => onSelectSeed(opt.id)}
            />
          );
        })}
      </div>
    </div>
  );
};
