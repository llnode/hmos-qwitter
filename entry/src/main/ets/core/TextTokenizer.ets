export type TextTokenKind = 'text' | 'mention' | 'hashtag' | 'url';

export class TextToken {
  readonly kind: TextTokenKind;
  readonly label: string;
  readonly target: string;

  constructor(kind: TextTokenKind, label: string, target: string = '') {
    this.kind = kind;
    this.label = label;
    this.target = target;
  }
}

export class BodyLinkRef {
  readonly label: string;
  readonly target: string;

  constructor(label: string, target: string) {
    this.label = label;
    this.target = target;
  }
}

// Separate ASCII @mentions from Unicode #hashtags so CJK-adjacent mentions like "今天@elonmusk回复了"
// tokenize cleanly, and keep URLs bounded to non-CJK ASCII/URI characters so trailing CJK isn't swallowed!
const POST_TOKENS: RegExp = /((?:https?:\/\/|www\.)[^\s\u3000-\u303F\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF\uFF00-\uFFEF]+|(?<![\w@.])(?:[a-z0-9-]+\.)+[a-z]{2,}(?:\/[\x21-\x7e]*…?|…)|(?<![A-Za-z0-9_.])@[A-Za-z0-9_]{1,15}(?![A-Za-z0-9_])|(?<![\w.])[#＃](?![\p{N}_]+(?![\p{L}]))[\p{L}\p{N}_]+)/iu;
const ADDRESS_START: RegExp = /^(?:https?:\/\/|www\.|(?:[a-z0-9-]+\.)+[a-z]{2,}[\/…])/i;
const VALID_WEB_LINK: RegExp = /^https?:\/\/[^\s/?#@\\]+(?:[/?#][^\s\\]*)?$/i;

export function isValidWebLink(value: string): boolean {
  return value.length > 0 && value.length <= 2000 && VALID_WEB_LINK.test(value);
}

export function compactDisplayUrl(part: string): string {
  if (!ADDRESS_START.test(part)) return part;
  const display = part.replace(/^https?:\/\//i, '');
  if (display.length <= 34) return display;
  const hostEnd = display.search(/[/?#]/);
  if (hostEnd >= 25 && hostEnd < 34) return display.slice(0, hostEnd) + '…';
  return display.slice(0, 33) + '…';
}

function trimUrlCandidate(part: string): string {
  let candidate = part;
  while (candidate.length > 0) {
    const last = candidate[candidate.length - 1];
    if ('.,!;:，。！？；：、"\'’》」”】』〉〕}'.includes(last)) {
      candidate = candidate.slice(0, -1);
      continue;
    }
    if (last === ')') {
      const opens = (candidate.match(/\(/g) || []).length;
      const closes = (candidate.match(/\)/g) || []).length;
      if (closes > opens) {
        candidate = candidate.slice(0, -1);
        continue;
      }
    }
    if (last === ']') {
      const opens = (candidate.match(/\[/g) || []).length;
      const closes = (candidate.match(/\]/g) || []).length;
      if (closes > opens) {
        candidate = candidate.slice(0, -1);
        continue;
      }
    }
    break;
  }
  return candidate;
}

function appendPlainTokens(text: string, out: TextToken[]): void {
  if (!text) return;
  const segments = text.split(POST_TOKENS);
  for (let i = 0; i < segments.length; i++) {
    const part = segments[i];
    if (!part) continue;
    // Even indices are unmatched literal text from split(capturingRegex); never re-classify them (e.g. pure-numeric #123).
    if (i % 2 === 0) {
      out.push(new TextToken('text', part));
      continue;
    }
    if (/^@[A-Za-z0-9_]{1,15}$/.test(part)) {
      out.push(new TextToken('mention', part, part));
      continue;
    }
    if (/^[#＃][\p{L}\p{N}_]+$/u.test(part)) {
      const normalized = '#' + part.slice(1);
      out.push(new TextToken('hashtag', part, normalized));
      continue;
    }
    const candidate = trimUrlCandidate(part);
    const address = ADDRESS_START.test(candidate) && !candidate.includes('…') ?
      (/^https?:/i.test(candidate) ? candidate : 'https://' + candidate) : '';
    if (isValidWebLink(address)) {
      out.push(new TextToken('url', compactDisplayUrl(candidate), address));
      if (candidate.length < part.length) {
        out.push(new TextToken('text', part.slice(candidate.length)));
      }
    } else {
      out.push(new TextToken('text', part));
    }
  }
}

export function tokenizePostBody(body: string, links?: BodyLinkRef[]): TextToken[] {
  if (!body) return [];
  const out: TextToken[] = [];
  const list = links || [];
  let offset = 0;
  for (let i = 0; i < list.length; i++) {
    const link = list[i];
    if (!link.label) continue;
    const index = body.indexOf(link.label, offset);
    if (index < 0) continue;
    appendPlainTokens(body.slice(offset, index), out);
    const kind: TextTokenKind = link.target.startsWith('@') ? 'mention' :
      link.target.startsWith('#') ? 'hashtag' : 'url';
    const label = kind === 'url' ? compactDisplayUrl(link.label) : link.label;
    out.push(new TextToken(kind, label, link.target));
    offset = index + link.label.length;
  }
  appendPlainTokens(body.slice(offset), out);
  return out;
}
