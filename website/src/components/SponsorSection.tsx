import React, { useEffect, useRef, useState } from 'react';
import {
  LuCircleAlert,
  LuArrowLeft,
  LuArrowUpRight,
  LuCheck,
  LuCopy,
  LuLoaderCircle,
} from 'react-icons/lu';
import {
  AFDIAN_CREATOR_URL,
  AFDIAN_PLANS,
  hasDirectPlanLinks,
  resolvePlanCheckoutUrl,
  type SponsorPlanId,
} from '../config/cloudHost';
import type { TranslationKey } from '../i18n/translations';
import {
  claimOrderCode,
  formatExpiryDisplay,
  getQuotaSummary,
  type ClaimErrorCode,
  type ClaimStatus,
  type ClaimSuccess,
} from '../utils/sponsor';

interface SponsorSectionProps {
  formatDate: (iso: string | null | undefined) => string;
  t: (key: TranslationKey, vars?: Record<string, string | number>) => string;
}

const PLAN_COPY_KEYS: Record<
  SponsorPlanId,
  { name: TranslationKey; duration: TranslationKey }
> = {
  monthly: {
    name: 'sponsorPlanMonthlyName',
    duration: 'sponsorPlanMonthlyDuration',
  },
  quarterly: {
    name: 'sponsorPlanQuarterlyName',
    duration: 'sponsorPlanQuarterlyDuration',
  },
  annual: {
    name: 'sponsorPlanAnnualName',
    duration: 'sponsorPlanAnnualDuration',
  },
};

const ERROR_COPY_KEYS: Record<ClaimErrorCode, TranslationKey> = {
  empty_order: 'sponsorErrorEmpty',
  invalid_order: 'sponsorErrorInvalid',
  cdk_blocked: 'sponsorErrorBlocked',
  not_found: 'sponsorErrorNotFound',
  rate_limited: 'sponsorErrorRateLimited',
  server_error: 'sponsorErrorServer',
  network_error: 'sponsorErrorNetwork',
};

const STATUS_COPY_KEYS: Record<ClaimStatus, TranslationKey> = {
  active: 'sponsorStatusActive',
  expired: 'sponsorStatusExpired',
  blocked: 'sponsorStatusBlocked',
};

export const SponsorSection: React.FC<SponsorSectionProps> = ({
  formatDate,
  t,
}) => {
  const [orderInput, setOrderInput] = useState('');
  const [submitting, setSubmitting] = useState(false);
  const [errorCode, setErrorCode] = useState<ClaimErrorCode | null>(null);
  const [result, setResult] = useState<ClaimSuccess | null>(null);
  const [copyState, setCopyState] = useState<'idle' | 'copied' | 'failed'>(
    'idle'
  );

  const abortRef = useRef<AbortController | null>(null);
  const copyTimerRef = useRef<number | null>(null);
  const codeRef = useRef<HTMLElement | null>(null);

  useEffect(() => {
    return () => {
      abortRef.current?.abort();
      if (copyTimerRef.current !== null) {
        window.clearTimeout(copyTimerRef.current);
      }
    };
  }, []);

  const resetCopyTimer = () => {
    if (copyTimerRef.current !== null) {
      window.clearTimeout(copyTimerRef.current);
      copyTimerRef.current = null;
    }
  };

  const handleSubmit = async (e: React.FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    abortRef.current?.abort();
    const controller = new AbortController();
    abortRef.current = controller;

    resetCopyTimer();
    setCopyState('idle');
    setErrorCode(null);
    setSubmitting(true);

    const outcome = await claimOrderCode(orderInput, {
      signal: controller.signal,
    });

    if (controller.signal.aborted) return;

    setSubmitting(false);
    if (!outcome.ok) {
      setResult(null);
      setErrorCode(outcome.error);
      return;
    }
    setResult(outcome.data);
  };

  const handleCopyCode = async () => {
    if (!result) return;
    resetCopyTimer();
    try {
      if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
        await navigator.clipboard.writeText(result.cdk);
      } else {
        throw new Error('Clipboard API unavailable');
      }
      setCopyState('copied');
      copyTimerRef.current = window.setTimeout(() => {
        setCopyState('idle');
      }, 2200);
    } catch {
      setCopyState('failed');
      if (codeRef.current && typeof window !== 'undefined') {
        const selection = window.getSelection();
        if (selection) {
          const range = document.createRange();
          range.selectNodeContents(codeRef.current);
          selection.removeAllRanges();
          selection.addRange(range);
        }
      }
    }
  };

  const specs = [
    {
      label: t('sponsorSpecQuotaLabel'),
      value: t('sponsorSpecQuotaValue'),
    },
    {
      label: t('sponsorSpecSingleLabel'),
      value: t('sponsorSpecSingleValue'),
    },
    {
      label: t('sponsorSpecRetentionLabel'),
      value: t('sponsorSpecRetentionValue'),
    },
    {
      label: t('sponsorSpecPrivacyLabel'),
      value: t('sponsorSpecPrivacyValue'),
    },
    {
      label: t('sponsorSpecAuthLabel'),
      value: t('sponsorSpecAuthValue'),
    },
  ];

  const planBullets = [
    t('sponsorPlanBulletQuota'),
    t('sponsorPlanBulletSize'),
    t('sponsorPlanBulletRetention'),
    t('sponsorPlanBulletPrivacy'),
  ];

  const directLinksReady = hasDirectPlanLinks();
  const quota = result
    ? getQuotaSummary(result.monthly_quota_bytes, result.used_bytes)
    : null;

  return (
    <div className="sponsor-page">
      <div className="sp-top-nav">
        <a href="#/" className="sp-back-link">
          <LuArrowLeft size={15} strokeWidth={2} aria-hidden="true" />
          <span>{t('sponsorBackToHome')}</span>
        </a>
      </div>

      <header className="sp-header">
        <h1 className="sp-title">{t('sponsorTitle')}</h1>
        <p className="sp-lead">{t('sponsorLead')}</p>
      </header>

      <ul className="sp-spec-ledger" aria-label={t('sponsorTitle')}>
        {specs.map((spec) => (
          <li key={spec.label} className="sp-spec-cell">
            <span className="sp-spec-label">{spec.label}</span>
            <span className="sp-spec-value">{spec.value}</span>
          </li>
        ))}
      </ul>

      <section
        className="sp-plans-section"
        aria-labelledby="sponsor-plans-heading"
      >
        <div className="sp-section-head">
          <div>
            <h2 id="sponsor-plans-heading" className="sp-section-title">
              {t('sponsorPlansHeading')}
            </h2>
          </div>
          <p className="sp-section-sub">{t('sponsorPlansSub')}</p>
        </div>

        <div className="sp-plans-grid">
          {AFDIAN_PLANS.map((plan) => {
            const copy = PLAN_COPY_KEYS[plan.id];
            const href = resolvePlanCheckoutUrl(plan);
            return (
              <article
                key={plan.id}
                className={`sp-plan-card ${plan.recommended ? 'is-recommended' : ''}`}
              >
                <div className="sp-plan-top">
                  <div className="sp-plan-name-wrap">
                    <h3 className="sp-plan-name">{t(copy.name)}</h3>
                    <span className="sp-plan-duration">{t(copy.duration)}</span>
                  </div>
                  {plan.recommended && (
                    <span className="sp-plan-badge">
                      {t('sponsorRecommendedBadge')}
                    </span>
                  )}
                </div>

                <div className="sp-plan-price-block">
                  <div className="sp-plan-price">
                    <span className="sp-plan-currency">¥</span>
                    <span className="sp-plan-amount">{plan.priceCny}</span>
                  </div>
                  <p className="sp-plan-equiv">
                    {plan.id === 'monthly'
                      ? t('sponsorPriceBase')
                      : t('sponsorPriceEquiv', {
                          price: plan.monthlyEquivalentCny,
                        })}
                  </p>
                </div>

                <ul className="sp-plan-features">
                  {planBullets.map((bullet) => (
                    <li key={bullet} className="sp-plan-feature">
                      <span className="sp-plan-feature-icon" aria-hidden="true">
                        <LuCheck size={15} strokeWidth={2.4} />
                      </span>
                      <span>{bullet}</span>
                    </li>
                  ))}
                </ul>

                <a
                  href={href}
                  target="_blank"
                  rel="noopener noreferrer"
                  className={`sp-plan-cta ${plan.recommended ? 'is-primary' : ''}`}
                >
                  <span>{t('sponsorPlanCta')}</span>
                  <LuArrowUpRight size={16} strokeWidth={2} aria-hidden="true" />
                </a>
              </article>
            );
          })}
        </div>

        {directLinksReady ? (
          <p className="sp-pending-note">
            <span>{t('sponsorCreatorLinkPrefix')}</span>
            <a
              href={AFDIAN_CREATOR_URL}
              target="_blank"
              rel="noopener noreferrer"
              className="sp-creator-link"
            >
              {AFDIAN_CREATOR_URL}
            </a>
          </p>
        ) : (
          <p className="sp-pending-note">{t('sponsorPlanPendingNote')}</p>
        )}
      </section>

      <div className="hatch-band" aria-hidden="true" />

      <section
        className="sp-claim-section"
        aria-labelledby="sponsor-claim-heading"
      >
        <div className="sp-claim-layout">
          <div className="sp-claim-guide">
            <div className="sp-guide-intro">
              <h2 id="sponsor-claim-heading" className="sp-section-title">
                {t('sponsorClaimHeading')}
              </h2>
              <p className="sp-guide-body">{t('sponsorClaimLead')}</p>
            </div>

            <div className="sp-steps-block">
              <h3 className="sp-steps-heading">{t('sponsorStepsHeading')}</h3>
              <ol className="sp-steps-list">
                <li className="sp-step-item">
                  <span className="sp-step-num" aria-hidden="true">
                    1
                  </span>
                  <div className="sp-step-copy">
                    <span className="sp-step-title">
                      {t('sponsorStep1Title')}
                    </span>
                    <span className="sp-step-desc">
                      {t('sponsorStep1Body')}
                    </span>
                  </div>
                </li>
                <li className="sp-step-item">
                  <span className="sp-step-num" aria-hidden="true">
                    2
                  </span>
                  <div className="sp-step-copy">
                    <span className="sp-step-title">
                      {t('sponsorStep2Title')}
                    </span>
                    <span className="sp-step-desc">
                      {t('sponsorStep2Body')}
                    </span>
                  </div>
                </li>
              </ol>
            </div>

            <p className="sp-privacy-note">{t('sponsorPrivacyNote')}</p>
          </div>

          <div className="sp-claim-card" aria-busy={submitting}>
            <form className="sp-claim-form" onSubmit={handleSubmit} noValidate>
              <label htmlFor="sponsor-order-no" className="sp-order-label">
                {t('sponsorOrderLabel')}
              </label>
              <div className="sp-input-row">
                <input
                  id="sponsor-order-no"
                  name="out_trade_no"
                  type="text"
                  value={orderInput}
                  onChange={(e) => {
                    setOrderInput(e.target.value);
                    if (errorCode) setErrorCode(null);
                  }}
                  placeholder={t('sponsorOrderPlaceholder')}
                  autoComplete="off"
                  spellCheck={false}
                  inputMode="text"
                  aria-invalid={errorCode !== null}
                  aria-describedby={
                    errorCode
                      ? 'sponsor-order-error sponsor-order-hint'
                      : 'sponsor-order-hint'
                  }
                  className="sp-order-input"
                />
                <button
                  type="submit"
                  className="sp-claim-submit"
                  disabled={submitting}
                >
                  {submitting && (
                    <LuLoaderCircle
                      size={16}
                      className="sp-spin"
                      aria-hidden="true"
                    />
                  )}
                  <span>
                    {submitting
                      ? t('sponsorClaimLoading')
                      : t('sponsorClaimSubmit')}
                  </span>
                </button>
              </div>
              <p id="sponsor-order-hint" className="sp-order-hint">
                {t('sponsorOrderHint')}
              </p>
            </form>

            {errorCode && (
              <div
                id="sponsor-order-error"
                className="sp-error-banner"
                role="alert"
                aria-live="assertive"
              >
                <span className="sp-error-icon" aria-hidden="true">
                  <LuCircleAlert size={17} strokeWidth={2} />
                </span>
                <span>{t(ERROR_COPY_KEYS[errorCode])}</span>
              </div>
            )}

            {result && quota && (
              <div
                className="sp-voucher"
                aria-label={t('sponsorVoucherAria')}
                aria-live="polite"
              >
                <div className="sp-voucher-head">
                  <h3 className="sp-voucher-title">
                    {t('sponsorResultHeading')}
                  </h3>
                  <span className={`sp-status-pill is-${result.status}`}>
                    {t(STATUS_COPY_KEYS[result.status])}
                  </span>
                </div>

                <div className="sp-code-block">
                  <span className="sp-code-label">{t('sponsorCodeLabel')}</span>
                  <div className="sp-code-tray">
                    <code ref={codeRef} className="sp-code-value">
                      {result.cdk}
                    </code>
                    <button
                      type="button"
                      className={`sp-copy-btn ${copyState === 'copied' ? 'is-copied' : ''}`}
                      onClick={handleCopyCode}
                      aria-live="polite"
                    >
                      {copyState === 'copied' ? (
                        <LuCheck size={15} strokeWidth={2.4} aria-hidden="true" />
                      ) : (
                        <LuCopy size={15} strokeWidth={2} aria-hidden="true" />
                      )}
                      <span>
                        {copyState === 'copied'
                          ? t('sponsorCopiedBtn')
                          : t('sponsorCopyBtn')}
                      </span>
                    </button>
                  </div>
                  {copyState === 'failed' && (
                    <p className="sp-copy-fallback" role="alert">
                      {t('sponsorCopyFailed')}
                    </p>
                  )}
                </div>

                <div className="sp-quota-panel">
                  <div className="sp-quota-row">
                    <span className="sp-quota-label">
                      {t('sponsorQuotaLabel')}
                    </span>
                    <span className="sp-quota-remaining">
                      {quota.remainingLabel}
                    </span>
                  </div>
                  <div className="sp-quota-track" aria-hidden="true">
                    <div
                      className="sp-quota-fill"
                      style={{ width: `${Math.round(quota.usedRatio * 100)}%` }}
                    />
                  </div>
                  <p className="sp-quota-detail">
                    {t('sponsorQuotaDetail', {
                      used: quota.usedLabel,
                      total: quota.totalLabel,
                    })}
                  </p>
                </div>

                <dl className="sp-meta-grid">
                  <div className="sp-meta-item">
                    <dt>{t('sponsorExpiresLabel')}</dt>
                    <dd>
                      {formatExpiryDisplay(result.expires_at, formatDate)}
                    </dd>
                  </div>
                  <div className="sp-meta-item">
                    <dt>{t('sponsorResetsLabel')}</dt>
                    <dd>
                      {formatExpiryDisplay(result.period_resets_at, formatDate)}
                    </dd>
                  </div>
                </dl>
              </div>
            )}
          </div>
        </div>
      </section>
    </div>
  );
};
