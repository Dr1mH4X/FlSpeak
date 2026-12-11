import React, { useEffect, useRef } from 'react';
import {
  FaAndroid,
  FaApple,
  FaLinux,
  FaWindows,
} from 'react-icons/fa6';
import { LuArrowUpRight, LuCpu, LuRadio, LuShieldCheck } from 'react-icons/lu';
import type { TranslationKey } from '../i18n/translations';

interface FactsGridProps {
  t: (key: TranslationKey, vars?: Record<string, string | number>) => string;
}

export const FactsGrid: React.FC<FactsGridProps> = ({ t }) => {
  const sectionRef = useRef<HTMLElement | null>(null);

  useEffect(() => {
    const root = sectionRef.current;
    if (!root) return;

    const nodes = Array.from(root.querySelectorAll<HTMLElement>('[data-reveal]'));
    const prefersReducedMotion =
      typeof window !== 'undefined' &&
      window.matchMedia?.('(prefers-reduced-motion: reduce)').matches;

    if (prefersReducedMotion || typeof IntersectionObserver === 'undefined') {
      nodes.forEach((n) => n.classList.add('is-visible'));
      return;
    }

    const observer = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (entry.isIntersecting) {
            entry.target.classList.add('is-visible');
            observer.unobserve(entry.target);
          }
        }
      },
      { threshold: 0.16, rootMargin: '0px 0px -40px 0px' }
    );

    nodes.forEach((n) => observer.observe(n));
    return () => observer.disconnect();
  }, []);

  return (
    <section
      id="features"
      ref={sectionRef}
      className="bento-section"
      aria-labelledby="features-heading"
    >
      <div className="bento-header" data-reveal="">
        <span className="bento-eyebrow">{t('featuresEyebrow')}</span>
        <h2 id="features-heading" className="bento-heading">
          {t('featuresHeading')}
        </h2>
      </div>

      <div className="bento-grid" role="list">
        {/* Card 1 (Wide): ~8 MB in Tray / Headless Tray */}
        <article
          role="listitem"
          className="bento-card is-wide"
          data-reveal=""
          style={{ '--reveal-delay': '0ms' } as React.CSSProperties}
        >
          <div className="bento-stage bento-stage-tray" aria-hidden="true">
            <div className="tray-menubar">
              <div className="tray-menubar-left">
                <span className="tray-menu-dot" />
                <span className="tray-menu-pill" />
              </div>
              <div className="tray-menubar-right">
                <span className="tray-icon-active">
                  <span className="tray-glyph" />
                  <span className="tray-live-dot" />
                </span>
                <span className="tray-clock">14:32</span>
              </div>
            </div>

            <div className="tray-popover">
              <div className="tray-pop-head">
                <span className="tray-pop-status">
                  <i className="tray-pulse" />
                  Voice connected
                </span>
                <span className="tray-pop-room">Music Room</span>
              </div>

              <div className="tray-mem-block">
                <div className="tray-mem-row">
                  <span className="tray-mem-label">Headless tray</span>
                  <span className="tray-mem-val">~8 MB</span>
                </div>
                <div className="tray-mem-track">
                  <div className="tray-mem-fill is-tray" />
                </div>
                <div className="tray-mem-meta">
                  <span>UI engine unloaded</span>
                  <span>Rust audio live</span>
                </div>
              </div>
            </div>
          </div>

          <div className="bento-copy">
            <h3 className="bento-title">{t('fact1Title')}</h3>
            <p className="bento-body">{t('fact1Body')}</p>
          </div>
        </article>

        {/* Card 2 (Medium): Powered by tsclient-rs */}
        <article
          role="listitem"
          className="bento-card is-medium"
          data-reveal=""
          style={{ '--reveal-delay': '90ms' } as React.CSSProperties}
        >
          <div className="bento-stage bento-stage-rust" aria-hidden="true">
            <div className="rust-stack">
              <div className="rust-node">
                <LuRadio size={15} strokeWidth={2} />
                <span className="rust-mono">ts.example.com:9987</span>
                <span className="rust-badge">UDP</span>
              </div>
              <div className="rust-connector" />
              <div className="rust-node is-core">
                <LuCpu size={15} strokeWidth={2} />
                <span className="rust-mono">tsclient-rs</span>
                <span className="rust-badge is-live">Opus</span>
              </div>
              <div className="rust-pills">
                <span>Self-hosted only</span>
                <span>Zero-FFI audio</span>
              </div>
            </div>
          </div>

          <div className="bento-copy">
            <h3 className="bento-title">{t('fact2Title')}</h3>
            <p className="bento-body">{t('fact2Body')}</p>
          </div>
        </article>

        {/* Card 3 (Medium): Open Source · AGPL-3.0 */}
        <article
          role="listitem"
          className="bento-card is-medium"
          data-reveal=""
          style={{ '--reveal-delay': '140ms' } as React.CSSProperties}
        >
          <div className="bento-stage bento-stage-oss" aria-hidden="true">
            <div className="oss-card-inner">
              <div className="oss-license-row">
                <LuShieldCheck size={16} strokeWidth={2} />
                <span>AGPL-3.0</span>
                <span className="oss-sha">SHA-256</span>
              </div>
              <div className="oss-platforms">
                <span>
                  <FaWindows size={13} />
                  Windows
                </span>
                <span>
                  <FaApple size={14} />
                  macOS
                </span>
                <span>
                  <FaLinux size={13} />
                  Linux
                </span>
                <span>
                  <FaAndroid size={13} />
                  Android
                </span>
              </div>
            </div>
          </div>

          <div className="bento-copy">
            <h3 className="bento-title">{t('fact3Title')}</h3>
            <p className="bento-body">{t('fact3Body')}</p>
          </div>
        </article>

        {/* Card 4 (Wide): OpenProtocol */}
        <article
          role="listitem"
          className="bento-card is-wide"
          data-reveal=""
          style={{ '--reveal-delay': '200ms' } as React.CSSProperties}
        >
          <div className="bento-stage bento-stage-proto" aria-hidden="true">
            <div className="proto-vignette">
              <div className="proto-peers">
                <div className="proto-peer">
                  <span className="proto-av is-self">AL</span>
                  <span className="proto-name">Alex</span>
                  <svg className="dm-badge-ic is-fls" viewBox="0 0 24 24">
                    <path d="M13 2 4 14h7l-1 8 10-12h-7z" />
                  </svg>
                  <span className="proto-role">FlSpeak</span>
                </div>
                <div className="proto-peer">
                  <span className="proto-av is-bot">TC</span>
                  <span className="proto-name">TSClaw</span>
                  <svg className="dm-badge-ic is-bot" viewBox="0 0 24 24">
                    <rect x="4" y="8" width="16" height="12" rx="4" />
                    <path d="M12 4v4M9 13h.01M15 13h.01M9.5 17h5" />
                  </svg>
                  <span className="proto-role">Bot</span>
                </div>
              </div>

              <div className="proto-cmd-card prism-glass-pill">
                <span className="dm-cmd-name">!replay</span>
                <span className="dm-cmd-args">[seconds] [@nick]</span>
                <span className="dm-cmd-desc">Replay recent voice clip</span>
                <span className="dm-cmd-bot">TSClaw</span>
              </div>

              <div className="proto-composer prism-glass-pill">
                <span className="proto-bang">!</span>
                <span className="proto-caret" />
              </div>
            </div>
          </div>

          <div className="bento-copy">
            <h3 className="bento-title">{t('fact4Title')}</h3>
            <p className="bento-body">{t('fact4Body')}</p>
            <p className="bento-footnote">
              <span>{t('fact4FootnotePrefix')}</span>
              <a
                href="https://github.com/ZHANGTIANYAO1/teamspeak-music-bot"
                target="_blank"
                rel="noopener noreferrer"
                className="bento-footnote-link"
              >
                <span>{t('fact4FootnoteLink')}</span>
                <LuArrowUpRight size={12} strokeWidth={2} aria-hidden="true" />
              </a>
            </p>
          </div>
        </article>
      </div>
    </section>
  );
};
