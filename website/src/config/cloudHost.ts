export const CLOUD_API_BASE = 'https://api.146514.xyz';

export const AFDIAN_CREATOR_URL = 'https://afdian.com/a/dreamhax';

export type SponsorPlanId = 'monthly' | 'quarterly' | 'annual';

export interface SponsorPlanConfig {
  id: SponsorPlanId;
  planId: string;
  checkoutUrl: string;
  priceCny: string;
  monthlyEquivalentCny: string;
  durationDays: number;
  recommended: boolean;
}

export const AFDIAN_PLANS: readonly SponsorPlanConfig[] = [
  {
    id: 'monthly',
    planId: '7ac430882b4e11f1965152540025c377',
    checkoutUrl:
      'https://afdian.com/order/create?plan_id=7ac430882b4e11f1965152540025c377&product_type=0',
    priceCny: '6.9',
    monthlyEquivalentCny: '6.9',
    durationDays: 31,
    recommended: false,
  },
  {
    id: 'quarterly',
    planId: '7ba1d6722b4e11f189ce52540025c377',
    checkoutUrl:
      'https://afdian.com/order/create?plan_id=7ba1d6722b4e11f189ce52540025c377&product_type=0',
    priceCny: '16.9',
    monthlyEquivalentCny: '5.6',
    durationDays: 93,
    recommended: true,
  },
  {
    id: 'annual',
    planId: 'f5d625bafd3a11f1b20b525400c8052f',
    checkoutUrl:
      'https://afdian.com/order/create?plan_id=f5d625bafd3a11f1b20b525400c8052f&product_type=0',
    priceCny: '49.9',
    monthlyEquivalentCny: '4.2',
    durationDays: 372,
    recommended: false,
  },
] as const;

export function resolvePlanCheckoutUrl(plan: SponsorPlanConfig): string {
  const url = plan.checkoutUrl.trim();
  return url.length > 0 ? url : AFDIAN_CREATOR_URL;
}

export function hasDirectPlanLinks(
  plans: readonly SponsorPlanConfig[] = AFDIAN_PLANS
): boolean {
  return plans.every((plan) => plan.checkoutUrl.trim().length > 0);
}
