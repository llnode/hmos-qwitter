import crypto from 'node:crypto';

const BROWSER_UA =
  'Mozilla/5.0 (X11; Linux x86_64; rv:136.0) Gecko/20100101 Firefox/136.0';

const CHROME_LANG_MAP = {
  'zh-hans': 'zh-CN',
  'zh-cn': 'zh-CN',
  'zh': 'zh-CN',
  'zh-hant': 'zh-TW',
  'zh-tw': 'zh-TW',
  'zh-hk': 'zh-TW',
  'en': 'en',
  'ja': 'ja',
  'ko': 'ko',
  'fr': 'fr',
  'de': 'de',
  'es': 'es',
  'pt': 'pt',
  'ru': 'ru',
  'ar': 'ar',
};

const BING_LANG_MAP = {
  'zh-hans': 'zh-Hans',
  'zh-cn': 'zh-Hans',
  'zh': 'zh-Hans',
  'zh-hant': 'zh-Hant',
  'zh-tw': 'zh-Hant',
  'zh-hk': 'zh-Hant',
  'en': 'en',
  'ja': 'ja',
  'ko': 'ko',
  'fr': 'fr',
  'de': 'de',
  'es': 'es',
  'pt': 'pt',
  'ru': 'ru',
  'ar': 'ar',
};

export function normalizeTargetLanguage(raw) {
  const clean = String(raw || '').trim();
  if (!clean) return '';
  const lower = clean.toLowerCase();
  if (lower === 'zh' || lower === 'zh-cn' || lower === 'zh-hans') return 'zh-Hans';
  if (lower === 'zh-tw' || lower === 'zh-hk' || lower === 'zh-hant') return 'zh-Hant';
  if (/^[a-z]{2,3}(?:-[a-z0-9]{2,8})?$/i.test(clean)) return clean;
  return '';
}

export function hashTranslationText(text) {
  return crypto
    .createHash('sha256')
    .update(String(text || '').trim())
    .digest('hex')
    .slice(0, 32);
}

/**
 * Strips URLs, @handles, #hashtags, digits, emojis, and punctuation to measure real language letters.
 */
function stripNonLinguisticTokens(text) {
  return String(text || '')
    .replace(/https?:\/\/\S+/gi, ' ')
    .replace(/(^|\s)[@#][A-Za-z0-9_]+/g, ' ')
    .replace(/[0-9\s\p{P}\p{S}]+/gu, '');
}

/**
 * Fast script-based heuristic to avoid redundant translation calls when text is already in target script.
 * Returns true ONLY when confident (e.g. Chinese text when target is zh-Hans/zh-Hant, Japanese Kana for ja, Hangul for ko).
 */
export function isAlreadyTargetLanguage(text, targetLang) {
  const clean = stripNonLinguisticTokens(text);
  if (clean.length < 2) return true;
  const lower = String(targetLang || '').toLowerCase();

  let cjk = 0;
  let kana = 0;
  let hangul = 0;
  let total = 0;
  for (const ch of clean) {
    const cp = ch.codePointAt(0) || 0;
    total++;
    if (
      (cp >= 0x4e00 && cp <= 0x9fff) ||
      (cp >= 0x3400 && cp <= 0x4dbf) ||
      (cp >= 0xf900 && cp <= 0xfaff)
    ) {
      cjk++;
    } else if (
      (cp >= 0x3040 && cp <= 0x309f) ||
      (cp >= 0x30a0 && cp <= 0x30ff)
    ) {
      kana++;
    } else if (
      (cp >= 0xac00 && cp <= 0xd7af) ||
      (cp >= 0x1100 && cp <= 0x11ff)
    ) {
      hangul++;
    }
  }
  if (total === 0) return true;
  if (lower.startsWith('zh')) {
    return cjk / total >= 0.45 && kana / total < 0.08 && hangul / total < 0.08;
  }
  if (lower.startsWith('ja')) {
    return kana / total >= 0.15;
  }
  if (lower.startsWith('ko')) {
    return hangul / total >= 0.35;
  }
  return false;
}

export function isSameLanguagePair(sourceLang, targetLang) {
  const src = String(sourceLang || '').toLowerCase().trim();
  const dst = String(targetLang || '').toLowerCase().trim();
  if (!src || !dst) return false;
  if (src === dst) return true;
  const srcBase = src.split('-')[0];
  const dstBase = dst.split('-')[0];
  if (srcBase === 'zh' && dstBase === 'zh') {
    // zh-CN vs zh-TW: treat zh-Hans == zh-CN, zh-Hant == zh-TW
    const srcTrad = /tw|hk|hant/i.test(src);
    const dstTrad = /tw|hk|hant/i.test(dst);
    return srcTrad === dstTrad;
  }
  return srcBase === dstBase;
}

function toChromeLang(targetLang) {
  const lower = String(targetLang || '').toLowerCase();
  if (CHROME_LANG_MAP[lower]) return CHROME_LANG_MAP[lower];
  if (lower.startsWith('zh-hant') || lower.startsWith('zh-tw') || lower.startsWith('zh-hk')) return 'zh-TW';
  if (lower.startsWith('zh')) return 'zh-CN';
  if (lower.startsWith('fil')) return 'tl';
  return lower.split('-')[0] || targetLang;
}

function toBingLang(targetLang) {
  const lower = String(targetLang || '').toLowerCase();
  if (BING_LANG_MAP[lower]) return BING_LANG_MAP[lower];
  if (lower.startsWith('zh-hant') || lower.startsWith('zh-tw') || lower.startsWith('zh-hk')) return 'zh-Hant';
  if (lower.startsWith('zh')) return 'zh-Hans';
  if (lower === 'pt-pt') return 'pt-pt';
  if (lower.startsWith('pt')) return 'pt';
  if (lower.startsWith('fil')) return 'fil';
  return lower.split('-')[0] || targetLang;
}

/**
 * Cloud Browser Translation Engine for Qwitter Bridge.
 * Uses browser-native translation endpoints (Chrome dict-chrome-ex batch + Bing Browser Translator fallback),
 * zero CAPTCHA, never DeepSeek, with persistent SQLite caching.
 */
export class CloudBrowserTranslator {
  constructor(store) {
    this.store = store;
    this.bingAuth = null;
    this.bingAuthAt = 0;
    this.inFlight = new Map();
  }

  /**
   * Batch translate via Chrome Browser Translator endpoint (multi-q native batching, ~150ms for 10 tweets).
   */
  async translateBatchChrome(texts, targetLang) {
    if (!texts.length) return [];
    const tl = toChromeLang(targetLang);
    const params = new URLSearchParams();
    params.set('client', 'dict-chrome-ex');
    params.set('sl', 'auto');
    params.set('tl', tl);
    for (const t of texts) {
      params.append('q', t);
    }
    const url = `https://clients5.google.com/translate_a/t?${params.toString()}`;
    const resp = await fetch(url, {
      method: 'GET',
      headers: {
        'User-Agent': BROWSER_UA,
        'Accept': 'application/json, text/plain, */*',
      },
      signal: AbortSignal.timeout(10000),
    });
    if (!resp.ok) {
      throw new Error(`chrome_translate_http_${resp.status}`);
    }
    const raw = await resp.text();
    let parsed;
    try {
      parsed = JSON.parse(raw);
    } catch {
      throw new Error('chrome_translate_non_json');
    }
    if (!Array.isArray(parsed)) {
      throw new Error('chrome_translate_bad_shape');
    }
    // Single-item shape can be [["translated", "en"]] or ["translated", "en"]; multi-item is [["t1","en"], ["t2","ja"]]
    const results = [];
    if (texts.length === 1 && typeof parsed[0] === 'string') {
      results.push({
        text: String(parsed[0] || '').trim(),
        sourceLang: typeof parsed[1] === 'string' ? parsed[1] : '',
      });
    } else {
      for (let i = 0; i < texts.length; i++) {
        const entry = parsed[i];
        if (Array.isArray(entry)) {
          results.push({
            text: String(entry[0] || '').trim(),
            sourceLang: typeof entry[1] === 'string' ? entry[1] : '',
          });
        } else if (typeof entry === 'string') {
          results.push({ text: entry.trim(), sourceLang: '' });
        } else {
          results.push({ text: '', sourceLang: '' });
        }
      }
    }
    return results;
  }

  async ensureBingAuth(force = false) {
    if (!force && this.bingAuth && Date.now() - this.bingAuthAt < 8 * 60 * 1000) {
      return this.bingAuth;
    }
    const r = await fetch('https://www.bing.com/translator', {
      headers: { 'User-Agent': BROWSER_UA, 'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8' },
      signal: AbortSignal.timeout(10000),
    });
    if (!r.ok) throw new Error(`bing_page_http_${r.status}`);
    const html = await r.text();
    const ig = html.match(/IG:"([^"]+)"/)?.[1] || '';
    const iid = html.match(/data-iid="([^"]+)"/)?.[1] || 'translator.5023';
    const params = html.match(/params_AbusePreventionHelper\s*=\s*\[(\d+),"([^"]+)"/);
    if (!ig || !params) throw new Error('bing_auth_parse_failed');
    const cookies = typeof r.headers.getSetCookie === 'function'
      ? r.headers.getSetCookie().map((c) => c.split(';')[0]).join('; ')
      : '';
    this.bingAuth = { ig, iid, key: params[1], token: params[2], cookies };
    this.bingAuthAt = Date.now();
    return this.bingAuth;
  }

  async translateSingleBing(text, targetLang, retried = false) {
    const auth = await this.ensureBingAuth(retried);
    const to = toBingLang(targetLang);
    const body = new URLSearchParams({
      fromLang: 'auto-detect',
      to,
      text: text.slice(0, 1000),
      token: auth.token,
      key: auth.key,
    });
    const url = `https://www.bing.com/ttranslatev3?isVertical=1&&IG=${encodeURIComponent(auth.ig)}&IID=${encodeURIComponent(auth.iid)}`;
    const resp = await fetch(url, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded',
        'User-Agent': BROWSER_UA,
        'Referer': 'https://www.bing.com/translator',
        ...(auth.cookies ? { Cookie: auth.cookies } : {}),
      },
      body,
      signal: AbortSignal.timeout(10000),
    });
    const raw = await resp.text();
    let parsed;
    try {
      parsed = JSON.parse(raw);
    } catch {
      if (!retried) return this.translateSingleBing(text, targetLang, true);
      throw new Error(`bing_non_json_${resp.status}`);
    }
    if (!Array.isArray(parsed) || !parsed[0]?.translations?.[0]) {
      if (!retried) return this.translateSingleBing(text, targetLang, true);
      throw new Error('bing_bad_response');
    }
    return {
      text: String(parsed[0].translations[0].text || '').trim(),
      sourceLang: String(parsed[0].detectedLanguage?.language || ''),
    };
  }

  async translateBatchBing(texts, targetLang) {
    const out = new Array(texts.length);
    const concurrency = 4;
    let cursor = 0;
    const workers = [];
    for (let w = 0; w < Math.min(concurrency, texts.length); w++) {
      workers.push((async () => {
        while (cursor < texts.length) {
          const idx = cursor++;
          try {
            out[idx] = await this.translateSingleBing(texts[idx], targetLang);
          } catch {
            out[idx] = { text: '', sourceLang: '' };
          }
        }
      })());
    }
    await Promise.all(workers);
    return out;
  }

  /**
   * Translates an array of `{ id, text }` items into `targetLang`.
   * Checks SQLite cache first, skips same-language texts, chunks into safe URL sizes,
   * uses Chrome Browser Translator batching with automatic Bing Browser Translator fallback.
   */
  async translateItems(rawItems, rawTargetLang) {
    const targetLang = normalizeTargetLanguage(rawTargetLang);
    if (!targetLang) {
      throw new Error('invalid_target_lang');
    }
    const items = Array.isArray(rawItems) ? rawItems.slice(0, 40) : [];
    const results = [];
    const pending = [];
    const seenHash = new Map();
    let engineUsed = 'cache';

    for (const raw of items) {
      if (!raw || typeof raw !== 'object') continue;
      const id = String(raw.id || '').trim();
      const text = String(raw.text || '').trim().slice(0, 2000);
      if (!id && !text) continue;
      if (!text) {
        results.push({ id, translation: '', translationLanguage: targetLang, sourceLanguage: '', sameLanguage: true, fromCache: true });
        continue;
      }
      const textHash = hashTranslationText(text);
      const cached = this.store ? this.store.getTranslation(textHash, targetLang) : null;
      if (cached) {
        results.push({
          id,
          translation: cached.sameLanguage ? '' : cached.translatedText,
          translationLanguage: targetLang,
          sourceLanguage: cached.sourceLang,
          sameLanguage: cached.sameLanguage,
          fromCache: true,
        });
        continue;
      }
      if (isAlreadyTargetLanguage(text, targetLang)) {
        if (this.store) {
          this.store.saveTranslation(textHash, targetLang, id, targetLang, '', true);
        }
        results.push({
          id,
          translation: '',
          translationLanguage: targetLang,
          sourceLanguage: targetLang,
          sameLanguage: true,
          fromCache: false,
        });
        continue;
      }

      const slot = { id, text, textHash };
      if (seenHash.has(textHash)) {
        seenHash.get(textHash).push(slot);
      } else {
        seenHash.set(textHash, [slot]);
        pending.push(slot);
      }
    }

    if (pending.length > 0) {
      // Split into URL-safe chunks (<= 10 items and <= 3000 chars total per GET request)
      const chunks = [];
      let cur = [];
      let curChars = 0;
      for (const item of pending) {
        if (cur.length >= 10 || (cur.length > 0 && curChars + item.text.length > 2800)) {
          chunks.push(cur);
          cur = [];
          curChars = 0;
        }
        cur.push(item);
        curChars += item.text.length;
      }
      if (cur.length > 0) chunks.push(cur);

      for (const chunk of chunks) {
        const texts = chunk.map((c) => c.text);
        let translatedList = null;
        try {
          translatedList = await this.translateBatchChrome(texts, targetLang);
          engineUsed = 'chrome-browser';
        } catch {
          try {
            translatedList = await this.translateBatchBing(texts, targetLang);
            engineUsed = 'bing-browser';
          } catch {
            translatedList = texts.map(() => ({ text: '', sourceLang: '' }));
          }
        }

        for (let i = 0; i < chunk.length; i++) {
          const item = chunk[i];
          const tr = translatedList[i] || { text: '', sourceLang: '' };
          const sourceLang = String(tr.sourceLang || '');
          let translatedText = String(tr.text || '').trim();
          const sameLang =
            isSameLanguagePair(sourceLang, targetLang) ||
            !translatedText ||
            translatedText.toLowerCase() === item.text.toLowerCase();
          if (sameLang) translatedText = '';
          if (this.store && (translatedText || sameLang)) {
            this.store.saveTranslation(item.textHash, targetLang, item.id, sourceLang, translatedText, sameLang);
          }
          const dupes = seenHash.get(item.textHash) || [item];
          for (const d of dupes) {
            results.push({
              id: d.id,
              translation: translatedText,
              translationLanguage: targetLang,
              sourceLanguage: sourceLang,
              sameLanguage: sameLang,
              fromCache: false,
            });
          }
        }
      }
    }

    return {
      ok: true,
      targetLang,
      engine: engineUsed,
      translations: results,
    };
  }

  /**
   * Synchronously injects already-cached translations from SQLite into an array of PostData objects.
   * Returns any uncached posts (for optional background warm-up).
   */
  applyCachedTranslationsToPosts(posts, rawTargetLang) {
    const targetLang = normalizeTargetLanguage(rawTargetLang);
    if (!targetLang || !this.store || !Array.isArray(posts) || posts.length === 0) {
      return [];
    }
    const missing = [];
    for (const post of posts) {
      if (!post || !post.id || !post.body) continue;
      if (post.translation && post.translationLanguage &&
          post.translationLanguage.toLowerCase() === targetLang.toLowerCase()) {
        continue;
      }
      const textHash = hashTranslationText(post.body);
      const cached = this.store.getTranslation(textHash, targetLang);
      if (cached) {
        if (!cached.sameLanguage && cached.translatedText) {
          post.translation = cached.translatedText;
          post.translationLanguage = targetLang;
          post.sourceLanguage = cached.sourceLang || post.sourceLanguage || '';
        }
      } else if (!isAlreadyTargetLanguage(post.body, targetLang)) {
        missing.push({ id: post.id, text: post.body });
      }
    }
    return missing;
  }

  /**
   * Non-blocking background pre-translation for uncached posts (deduped by hash+lang).
   */
  warmTranslationsAsync(items, rawTargetLang) {
    const targetLang = normalizeTargetLanguage(rawTargetLang);
    if (!targetLang || !Array.isArray(items) || items.length === 0) return;
    const toRun = [];
    for (const it of items.slice(0, 20)) {
      if (!it || !it.text) continue;
      const key = `${targetLang}:${hashTranslationText(it.text)}`;
      if (this.inFlight.has(key)) continue;
      this.inFlight.set(key, Date.now());
      toRun.push({ id: it.id || '', text: it.text, key });
    }
    if (!toRun.length) return;
    this.translateItems(toRun, targetLang)
      .catch(() => {})
      .finally(() => {
        for (const it of toRun) {
          this.inFlight.delete(it.key);
        }
      });
  }
}
