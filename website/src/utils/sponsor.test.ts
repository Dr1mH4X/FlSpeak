import assert from 'node:assert/strict';
import test from 'node:test';
import {
  AFDIAN_CREATOR_URL,
  AFDIAN_PLANS,
  CLOUD_API_BASE,
  hasDirectPlanLinks,
  resolvePlanCheckoutUrl,
} from '../config/cloudHost.ts';
import { parseHashRoute } from '../hooks/useUrlState.ts';
import {
  claimOrderCode,
  epochSecondsToIso,
  formatExpiryDisplay,
  formatQuotaBytes,
  getQuotaSummary,
  mapClaimHttpError,
  normalizeOrderNo,
  validateOrderNo,
} from './sponsor.ts';

test('parseHashRoute resolves sponsor and cloud routes accurately', () => {
  for (const hash of [
    '#/sponsor',
    '#sponsor',
    '#/cloud',
    '#cloud',
    '#/sponsor?plan=quarterly',
    '#/Cloud',
  ]) {
    assert.deepEqual(parseHashRoute(hash), {
      view: 'sponsor',
      targetVersion: null,
      anchor: null,
    });
  }

  assert.deepEqual(parseHashRoute('#/changelog'), {
    view: 'changelog',
    targetVersion: null,
    anchor: null,
  });
});

test('cloudHost config defines API base, three tiers, and clean checkout fallback', () => {
  assert.equal(CLOUD_API_BASE, 'https://api.146514.xyz');
  assert.equal(AFDIAN_CREATOR_URL, 'https://afdian.com/a/dreamhax');
  assert.equal(hasDirectPlanLinks(), true);
  assert.deepEqual(
    AFDIAN_PLANS.map((p) => [p.id, p.priceCny, p.durationDays, p.recommended]),
    [
      ['monthly', '6.9', 31, false],
      ['quarterly', '16.9', 93, true],
      ['annual', '49.9', 372, false],
    ]
  );
  for (const plan of AFDIAN_PLANS) {
    assert.ok(plan.planId.length > 0);
    assert.equal(
      resolvePlanCheckoutUrl(plan),
      `https://afdian.com/order/create?plan_id=${plan.planId}&product_type=0`
    );
  }

  assert.equal(
    resolvePlanCheckoutUrl({
      ...AFDIAN_PLANS[0],
      checkoutUrl: '',
    }),
    AFDIAN_CREATOR_URL
  );
  assert.equal(
    resolvePlanCheckoutUrl({
      ...AFDIAN_PLANS[1],
      checkoutUrl: 'https://afdian.com/item/example-plan',
    }),
    'https://afdian.com/item/example-plan'
  );
});

test('normalizeOrderNo and validateOrderNo trim whitespace and validate format', () => {
  assert.equal(
    normalizeOrderNo('  20261221\u200B123456\n7890  '),
    '202612211234567890'
  );

  assert.deepEqual(validateOrderNo('   '), {
    ok: false,
    error: 'empty_order',
  });
  assert.deepEqual(validateOrderNo('12345'), {
    ok: false,
    error: 'invalid_order',
  });
  assert.deepEqual(validateOrderNo('2026!@#$%^'), {
    ok: false,
    error: 'invalid_order',
  });
  assert.deepEqual(validateOrderNo(' 20261221_1234-ABCD '), {
    ok: true,
    value: '20261221_1234-ABCD',
  });
});

test('byte quota and expiry formatting handle boundary values cleanly', () => {
  assert.equal(formatQuotaBytes(0), '0 MiB');
  assert.equal(formatQuotaBytes(-10), '0 MiB');
  assert.equal(formatQuotaBytes(512), '1 KiB');
  assert.equal(formatQuotaBytes(5 * 1024 * 1024), '5.0 MiB');
  assert.equal(formatQuotaBytes(2 * 1024 * 1024 * 1024), '2.00 GiB');

  const summary = getQuotaSummary(
    2 * 1024 * 1024 * 1024,
    256 * 1024 * 1024
  );
  assert.equal(summary.remainingLabel, '1.75 GiB');
  assert.equal(summary.usedLabel, '256.0 MiB');
  assert.equal(summary.totalLabel, '2.00 GiB');
  assert.equal(summary.usedRatio, 0.125);

  const iso = epochSecondsToIso(1800000000);
  assert.ok(iso?.startsWith('2027-01-15T'));
  assert.equal(epochSecondsToIso(0), null);
  assert.equal(epochSecondsToIso(null), null);
  assert.equal(
    formatExpiryDisplay(1800000000, (value) => (value ? value.slice(0, 10) : '')),
    '2027-01-15'
  );
  assert.equal(
    formatExpiryDisplay(undefined, (value) => value ?? ''),
    '—'
  );
});

test('mapClaimHttpError and claimOrderCode handle success, API errors, and network failures', async () => {
  assert.equal(mapClaimHttpError(404, 'ORDER_NOT_FOUND'), 'not_found');
  assert.equal(mapClaimHttpError(400, 'ORDER_INVALID'), 'invalid_order');
  assert.equal(mapClaimHttpError(400, 'INVALID_ORDER'), 'invalid_order');
  assert.equal(mapClaimHttpError(403, 'CDK_BLOCKED'), 'cdk_blocked');
  assert.equal(mapClaimHttpError(403, null), 'cdk_blocked');
  assert.equal(mapClaimHttpError(429, null), 'rate_limited');
  assert.equal(mapClaimHttpError(502, null), 'server_error');

  let capturedUrl = '';
  let capturedBody = '';
  const okRes = await claimOrderCode(' 2026122100001234 ', {
    fetchImpl: (async (input, init) => {
      capturedUrl = String(input);
      capturedBody = String(init?.body ?? '');
      return new Response(
        JSON.stringify({
          cdk: 'FLS-AAAA-BBBB-CCCC-DDDD',
          status: 'active',
          expires_at: 1800000000,
          period_resets_at: 1798000000,
          monthly_quota_bytes: 2147483648,
          used_bytes: 10485760,
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } }
      );
    }) as typeof fetch,
  });

  assert.equal(capturedUrl, 'https://api.146514.xyz/v1/orders/claim');
  assert.deepEqual(JSON.parse(capturedBody), {
    out_trade_no: '2026122100001234',
  });
  assert.equal(okRes.ok, true);
  if (okRes.ok) {
    assert.equal(okRes.data.cdk, 'FLS-AAAA-BBBB-CCCC-DDDD');
    assert.equal(okRes.data.status, 'active');
  }

  const notFoundRes = await claimOrderCode('2026122100009999', {
    fetchImpl: (async () =>
      new Response(
        JSON.stringify({ code: 'ORDER_NOT_FOUND', message: 'not found' }),
        { status: 404, headers: { 'Content-Type': 'application/json' } }
      )) as typeof fetch,
  });
  assert.deepEqual(notFoundRes, {
    ok: false,
    error: 'not_found',
    message: 'not found',
  });

  const blockedRes = await claimOrderCode('2026122100008888', {
    fetchImpl: (async () =>
      new Response(
        JSON.stringify({ code: 'CDK_BLOCKED', message: 'disabled' }),
        { status: 403, headers: { 'Content-Type': 'application/json' } }
      )) as typeof fetch,
  });
  assert.deepEqual(blockedRes, {
    ok: false,
    error: 'cdk_blocked',
    message: 'disabled',
  });

  const networkRes = await claimOrderCode('2026122100009999', {
    fetchImpl: (async () => {
      throw new TypeError('Failed to fetch');
    }) as typeof fetch,
  });
  assert.deepEqual(networkRes, {
    ok: false,
    error: 'network_error',
  });
});
