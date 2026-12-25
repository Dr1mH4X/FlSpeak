import React from 'react';
import type { TranslationKey } from '../i18n/translations';

interface FooterProps {
  repoSlug: string;
  t: (key: TranslationKey, vars?: Record<string, string | number>) => string;
}

export const Footer: React.FC<FooterProps> = ({ repoSlug, t }) => {
  const repoUrl = `https://github.com/${repoSlug}`;

  return (
    <footer className="site-footer">
      <div className="footer-inner">
        <div className="footer-brand-col">
          <div className="footer-brand-row">
            <span className="footer-brand-mark" aria-hidden="true">
              <img
                src={`${import.meta.env.BASE_URL}icon.png`}
                alt=""
                className="footer-brand-icon-img"
                onError={(e) => {
                  (e.currentTarget as HTMLElement).style.display = 'none';
                }}
              />
            </span>
            <span className="footer-brand-name">{t('appTitle')}</span>
          </div>
          <p className="footer-license">
            {t('footerLicensePrefix')}
            <a
              href={`${repoUrl}/blob/main/LICENSE`}
              target="_blank"
              rel="noopener noreferrer"
              className="footer-inline-link"
            >
              AGPL-3.0
            </a>
            {t('footerLicenseMiddle')}
            <a
              href="https://github.com/Dr1mH4X/tsclient-rs"
              target="_blank"
              rel="noopener noreferrer"
              className="footer-inline-link"
            >
              tsclient-rs
            </a>
          </p>
        </div>

        <nav className="footer-links-col" aria-label="Footer links">
          <a href="#/sponsor" className="footer-ext-link">
            {t('footerLinkSponsor')}
          </a>
          <a
            href={repoUrl}
            target="_blank"
            rel="noopener noreferrer"
            className="footer-ext-link"
          >
            {t('footerLinkGithub')}
          </a>
          <a
            href={`${repoUrl}/releases`}
            target="_blank"
            rel="noopener noreferrer"
            className="footer-ext-link"
          >
            {t('footerLinkReleases')}
          </a>
          <a
            href={`${repoUrl}/issues`}
            target="_blank"
            rel="noopener noreferrer"
            className="footer-ext-link"
          >
            {t('footerLinkIssues')}
          </a>
          <a
            href="https://t.me/+6SV537naGlg2NmRl"
            target="_blank"
            rel="noopener noreferrer"
            className="footer-ext-link"
          >
            {t('footerLinkTelegram')}
          </a>
        </nav>
      </div>
    </footer>
  );
};
