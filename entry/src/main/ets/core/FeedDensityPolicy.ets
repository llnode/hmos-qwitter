export type FeedDensity = 'compact' | 'default' | 'relaxed';

export const FEED_DENSITIES: FeedDensity[] = ['compact', 'default', 'relaxed'];
export const DEFAULT_FEED_DENSITY: FeedDensity = 'default';

export function normalizeFeedDensity(raw: string): FeedDensity {
  if (raw === 'compact' || raw === 'default' || raw === 'relaxed') {
    return raw;
  }
  return DEFAULT_FEED_DENSITY;
}

export interface FeedDensityMetrics {
  readonly id: FeedDensity;
  readonly avatar: number;
  readonly colGap: number;
  readonly padH: number;
  readonly padTop: number;
  readonly padTopContext: number;
  readonly padTopConnected: number;
  readonly padBottom: number;
  readonly padBottomConnected: number;
  readonly contextTop: number;
  readonly contextBottom: number;
  readonly contentSpace: number;
  readonly nameSize: number;
  readonly handleSize: number;
  readonly timeSize: number;
  readonly moreHeight: number;
  readonly bodySize: number;
  readonly bodyLineHeight: number;
  readonly translationSize: number;
  readonly translationLineHeight: number;
  readonly translationPadV: number;
  readonly mediaTop: number;
  readonly singlePhotoMaxH: number;
  readonly singlePhotoCompactMaxH: number;
  readonly twoPhotoH: number;
  readonly twoPhotoCompactH: number;
  readonly threePhotoTallH: number;
  readonly threePhotoHalfH: number;
  readonly threePhotoCompactTallH: number;
  readonly threePhotoCompactHalfH: number;
  readonly fourPhotoH: number;
  readonly fourPhotoCompactH: number;
  readonly videoMaxH: number;
  readonly videoCompactMaxH: number;
  readonly quotePad: number;
  readonly quoteTop: number;
  readonly quoteSpace: number;
  readonly quoteBodySize: number;
  readonly quoteBodyLineHeight: number;
  readonly quoteMediaMaxH: number;
  readonly actionHeight: number;
  readonly actionIcon: number;
  readonly actionSmallIcon: number;
  readonly actionFont: number;
  readonly actionTop: number;
  readonly replyAvatar: number;
  readonly replyChildAvatar: number;
  readonly replyIndentStep: number;
  readonly replyChildIndent: number;
  readonly replyThreadSpace: number;
  readonly replyChildSpace: number;
  readonly replyLineBottom: number;
  readonly replyLeafBottom: number;
  readonly replyActionHeight: number;
  readonly replyPhotoThumb: number;
  readonly replyPhotoQuadThumb: number;
  readonly replyVideoW: number;
  readonly replyVideoH: number;
  readonly replyExpandPadV: number;
  readonly focalAvatar: number;
  readonly focalNameSize: number;
  readonly focalBodySize: number;
  readonly focalBodyLineHeight: number;
  readonly focalTranslationSize: number;
  readonly focalTranslationLineHeight: number;
}

const COMPACT_METRICS: FeedDensityMetrics = {
  id: 'compact',
  avatar: 34,
  colGap: 8,
  padH: 10,
  padTop: 5,
  padTopContext: 1,
  padTopConnected: 3,
  padBottom: 2,
  padBottomConnected: 2,
  contextTop: 4,
  contextBottom: 0,
  contentSpace: 1,
  nameSize: 14,
  handleSize: 12,
  timeSize: 11,
  moreHeight: 22,
  bodySize: 14,
  bodyLineHeight: 18.5,
  translationSize: 13,
  translationLineHeight: 18,
  translationPadV: 6,
  mediaTop: 3,
  singlePhotoMaxH: 320,
  singlePhotoCompactMaxH: 240,
  twoPhotoH: 140,
  twoPhotoCompactH: 160,
  threePhotoTallH: 164,
  threePhotoHalfH: 80,
  threePhotoCompactTallH: 188,
  threePhotoCompactHalfH: 92,
  fourPhotoH: 90,
  fourPhotoCompactH: 104,
  videoMaxH: 300,
  videoCompactMaxH: 220,
  quotePad: 7,
  quoteTop: 4,
  quoteSpace: 3,
  quoteBodySize: 13,
  quoteBodyLineHeight: 17.5,
  quoteMediaMaxH: 180,
  actionHeight: 28,
  actionIcon: 15,
  actionSmallIcon: 14,
  actionFont: 11,
  actionTop: 0,
  replyAvatar: 30,
  replyChildAvatar: 24,
  replyIndentStep: 10,
  replyChildIndent: 8,
  replyThreadSpace: 0,
  replyChildSpace: 1,
  replyLineBottom: 4,
  replyLeafBottom: 0,
  replyActionHeight: 26,
  replyPhotoThumb: 68,
  replyPhotoQuadThumb: 54,
  replyVideoW: 104,
  replyVideoH: 64,
  replyExpandPadV: 3,
  focalAvatar: 36,
  focalNameSize: 14,
  focalBodySize: 14,
  focalBodyLineHeight: 19,
  focalTranslationSize: 13,
  focalTranslationLineHeight: 18
};

// Default is intentionally tightened relative to the legacy spacious layout (~20vp leaner per card).
const DEFAULT_METRICS: FeedDensityMetrics = {
  id: 'default',
  avatar: 38,
  colGap: 9,
  padH: 12,
  padTop: 7,
  padTopContext: 1,
  padTopConnected: 4,
  padBottom: 4,
  padBottomConnected: 3,
  contextTop: 6,
  contextBottom: 1,
  contentSpace: 2,
  nameSize: 15,
  handleSize: 13,
  timeSize: 12,
  moreHeight: 24,
  bodySize: 15,
  bodyLineHeight: 20,
  translationSize: 14,
  translationLineHeight: 19,
  translationPadV: 7,
  mediaTop: 4,
  singlePhotoMaxH: 420,
  singlePhotoCompactMaxH: 300,
  twoPhotoH: 165,
  twoPhotoCompactH: 185,
  threePhotoTallH: 196,
  threePhotoHalfH: 96,
  threePhotoCompactTallH: 224,
  threePhotoCompactHalfH: 110,
  fourPhotoH: 106,
  fourPhotoCompactH: 122,
  videoMaxH: 400,
  videoCompactMaxH: 280,
  quotePad: 8,
  quoteTop: 5,
  quoteSpace: 4,
  quoteBodySize: 13.5,
  quoteBodyLineHeight: 19,
  quoteMediaMaxH: 230,
  actionHeight: 34,
  actionIcon: 16,
  actionSmallIcon: 15,
  actionFont: 12,
  actionTop: 1,
  replyAvatar: 34,
  replyChildAvatar: 26,
  replyIndentStep: 11,
  replyChildIndent: 9,
  replyThreadSpace: 1,
  replyChildSpace: 2,
  replyLineBottom: 6,
  replyLeafBottom: 1,
  replyActionHeight: 30,
  replyPhotoThumb: 76,
  replyPhotoQuadThumb: 60,
  replyVideoW: 114,
  replyVideoH: 72,
  replyExpandPadV: 4,
  focalAvatar: 40,
  focalNameSize: 15,
  focalBodySize: 15,
  focalBodyLineHeight: 21,
  focalTranslationSize: 14,
  focalTranslationLineHeight: 19.5
};

const RELAXED_METRICS: FeedDensityMetrics = {
  id: 'relaxed',
  avatar: 40,
  colGap: 10,
  padH: 14,
  padTop: 10,
  padTopContext: 2,
  padTopConnected: 6,
  padBottom: 8,
  padBottomConnected: 6,
  contextTop: 8,
  contextBottom: 2,
  contentSpace: 3,
  nameSize: 15,
  handleSize: 13,
  timeSize: 12,
  moreHeight: 28,
  bodySize: 15,
  bodyLineHeight: 22,
  translationSize: 14,
  translationLineHeight: 20,
  translationPadV: 8,
  mediaTop: 6,
  singlePhotoMaxH: 520,
  singlePhotoCompactMaxH: 340,
  twoPhotoH: 190,
  twoPhotoCompactH: 210,
  threePhotoTallH: 224,
  threePhotoHalfH: 110,
  threePhotoCompactTallH: 252,
  threePhotoCompactHalfH: 124,
  fourPhotoH: 120,
  fourPhotoCompactH: 140,
  videoMaxH: 500,
  videoCompactMaxH: 320,
  quotePad: 10,
  quoteTop: 7,
  quoteSpace: 6,
  quoteBodySize: 14,
  quoteBodyLineHeight: 20,
  quoteMediaMaxH: 280,
  actionHeight: 40,
  actionIcon: 17,
  actionSmallIcon: 16,
  actionFont: 12,
  actionTop: 2,
  replyAvatar: 36,
  replyChildAvatar: 28,
  replyIndentStep: 12,
  replyChildIndent: 10,
  replyThreadSpace: 2,
  replyChildSpace: 4,
  replyLineBottom: 8,
  replyLeafBottom: 2,
  replyActionHeight: 36,
  replyPhotoThumb: 84,
  replyPhotoQuadThumb: 64,
  replyVideoW: 124,
  replyVideoH: 78,
  replyExpandPadV: 6,
  focalAvatar: 44,
  focalNameSize: 16,
  focalBodySize: 16,
  focalBodyLineHeight: 24,
  focalTranslationSize: 15,
  focalTranslationLineHeight: 22
};

export function feedDensityMetrics(density: string): FeedDensityMetrics {
  const normalized = normalizeFeedDensity(density);
  if (normalized === 'compact') return COMPACT_METRICS;
  if (normalized === 'relaxed') return RELAXED_METRICS;
  return DEFAULT_METRICS;
}
