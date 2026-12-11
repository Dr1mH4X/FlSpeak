export type PrismSeedId = 'rose' | 'blue' | 'green' | 'orange' | 'mono';

export interface PrismSeedOption {
  id: PrismSeedId;
  label: string;
  swatch: string;
}

export const PRISM_SEEDS: readonly PrismSeedOption[] = [
  { id: 'rose', label: 'Rose', swatch: '#c44d78' },
  { id: 'blue', label: 'Blue', swatch: '#007aff' },
  { id: 'green', label: 'Green', swatch: '#34c759' },
  { id: 'orange', label: 'Orange', swatch: '#ff8d28' },
  { id: 'mono', label: 'Mono', swatch: '#8e8e93' },
] as const;
