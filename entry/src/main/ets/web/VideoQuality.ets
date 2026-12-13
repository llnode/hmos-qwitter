export class VideoQuality {
  readonly resolution: string;
  readonly source: string;
  readonly hls: boolean;

  constructor(resolution: string, source: string, hls: boolean) {
    this.resolution = resolution;
    this.source = source;
    this.hls = hls;
  }

  get label(): string {
    return shortEdge(this.resolution).toString() + 'p';
  }
}

function shortEdge(resolution: string): number {
  const parts = resolution.split('x').map((part: string) => Number(part));
  return Math.min(parts[0], parts[1]) || 0;
}

function parseQualityLimit(preference: string): number {
  const clean = (preference || '').trim().toLowerCase();
  if (!clean || clean === 'auto') return 0;
  const match = /^p(\d{2,5})$/.exec(clean) || /^(\d{2,5})p$/.exec(clean);
  if (!match) return 0;
  const limit = Number(match[1]);
  return Number.isFinite(limit) && limit > 0 ? limit : 0;
}

export function preferredVideoResolution(resolutions: string[], preference: string): string {
  const ordered = resolutions.filter((resolution: string) => shortEdge(resolution) > 0)
    .sort((a: string, b: string) => shortEdge(b) - shortEdge(a));
  const limit = parseQualityLimit(preference);
  if (limit <= 0) return ordered[0] || '';
  return ordered.find((resolution: string) => shortEdge(resolution) <= limit) || ordered[ordered.length - 1] || '';
}

function decodePercentSequence(raw: string): string {
  if (!raw || raw.indexOf('%') < 0) return raw;
  if (typeof decodeURIComponent === 'function') {
    try {
      return decodeURIComponent(raw);
    } catch (_) {}
  }
  return raw.replace(/%([0-9A-Fa-f]{2})/g, (_m: string, hex: string) =>
    String.fromCharCode(parseInt(hex, 16)));
}

export function unwrapVideoTargetUrl(source: string): string {
  const s = (source || '').trim();
  const marker = '/api/v1/media/proxy?';
  const idx = s.indexOf(marker);
  if (idx <= 0 || (!s.startsWith('http://') && !s.startsWith('https://'))) return s;
  const parts = s.slice(idx + marker.length).split('&');
  for (let i = 0; i < parts.length; i++) {
    const eq = parts[i].indexOf('=');
    if (eq > 0 && parts[i].slice(0, eq) === 'url') {
      const decoded = decodePercentSequence(parts[i].slice(eq + 1));
      if (decoded.startsWith('https://')) return decoded;
    }
  }
  return s;
}

export function videoSourceOrder(sources: string[], previous: string, preference: string): string[] {
  const variants = sources.filter((source: string) => isStandaloneVideoPlaylist(source) && !isAudioVideoSource(source))
    .sort((a: string, b: string) => Number(!!matchingHlsAudio(b, sources)) - Number(!!matchingHlsAudio(a, sources)));
  const masters = sources.filter((source: string) => /\.m3u8(?:\?|$)/i.test(unwrapVideoTargetUrl(source)) &&
    !isAudioVideoSource(source) && !isStandaloneVideoPlaylist(source));
  const files = sources.filter((source: string) => /\.mp4(?:\?|$)/i.test(unwrapVideoTargetUrl(source)) &&
    !isAudioVideoSource(source));
  const orderedMasters = masters.includes(previous) ?
    [previous, ...masters.filter((source: string) => source !== previous)] : masters;
  const edge = (source: string): number => shortEdge(/\/(\d{2,5}x\d{2,5})\//.exec(unwrapVideoTargetUrl(source))?.[1] || '');
  const limit = parseQualityLimit(preference);

  if (limit <= 0) {
    // Auto mode: prefer direct muxed MP4 (single HTTP RTT + guaranteed muxed AAC audio!) at <= 720p first
    // for instant startup, falling back to higher/other MP4s and then HLS masters.
    const withinAuto = files.filter((source: string) => edge(source) > 0 && edge(source) <= 720)
      .sort((a: string, b: string) => edge(b) - edge(a));
    const aboveAuto = files.filter((source: string) => edge(source) > 720)
      .sort((a: string, b: string) => edge(a) - edge(b));
    const unknownEdge = files.filter((source: string) => edge(source) <= 0);
    const orderedFiles = Array.from(new Set([...withinAuto, ...aboveAuto, ...unknownEdge]));
    const withPrev = previous && orderedFiles.includes(previous) ?
      [previous, ...orderedFiles.filter((s: string) => s !== previous)] : orderedFiles;
    return Array.from(new Set([...withPrev, ...orderedMasters, ...variants]));
  }

  const withinLimit = files.filter((source: string) => edge(source) > 0 && edge(source) <= limit)
    .sort((a: string, b: string) => edge(b) - edge(a));
  const aboveLimit = files.filter((source: string) => edge(source) > limit)
    .sort((a: string, b: string) => edge(a) - edge(b));
  const orderedFiles = Array.from(new Set([...withinLimit, ...aboveLimit, ...files]));
  // If user explicitly asked for 1080p+ and no MP4 reaches 1080p while HLS master exists, try HLS master first.
  const explicitHighNeedsHls = limit >= 1080 && orderedMasters.length > 0 &&
    !withinLimit.some((source: string) => edge(source) >= 1080);
  if (explicitHighNeedsHls) {
    return Array.from(new Set([...orderedMasters, ...orderedFiles, ...variants]));
  }
  return Array.from(new Set([...orderedFiles, ...orderedMasters, ...variants]));
}

export function isAudioVideoSource(source: string): boolean {
  return /\/(?:aud|audio|mp4a)\//i.test(unwrapVideoTargetUrl(source).split('?')[0]);
}

export function matchingHlsAudio(video: string, sources: string[]): string {
  if (!isStandaloneVideoPlaylist(video)) return '';
  const unwrappedVideo = unwrapVideoTargetUrl(video);
  const asset = /^https:\/\/video\.twimg\.com\/(?:ext_tw_video|amplify_video)\/\d+\/(?:[^?]*?\/)?pl\//i.exec(unwrappedVideo)?.[0];
  if (!asset) return '';
  return sources.find((source: string) => {
    const unwrapped = unwrapVideoTargetUrl(source);
    return unwrapped.startsWith(asset) && isAudioVideoSource(source) && /\.m3u8(?:\?|$)/i.test(unwrapped);
  }) || '';
}

export function isStandaloneVideoPlaylist(source: string): boolean {
  return /\/pl\/(?:(?:avc1|hvc1|hev1|av01|vp09)\/|\d{2,5}x\d{2,5}\/)[^?]+\.m3u8(?:\?|$)/i.test(unwrapVideoTargetUrl(source));
}

export function hlsResolutions(lines: string[]): string[] {
  const audioVariants = lines.filter((line: string) => hlsVariantHasAudio(line));
  const resolutions: string[] = [];
  for (const line of audioVariants.length ? audioVariants : lines) {
    const resolution = hlsResolution(line);
    if (resolution && !resolutions.includes(resolution)) resolutions.push(resolution);
  }
  return resolutions;
}

function hlsResolution(line: string): string {
  if (!line.startsWith('#EXT-X-STREAM-INF:')) return '';
  return /(?:^|,)RESOLUTION=(\d{2,5}x\d{2,5})(?:,|$)/.exec(line.slice(18))?.[1] || '';
}

function hlsVariantHasAudio(line: string): boolean {
  return line.startsWith('#EXT-X-STREAM-INF:') &&
    (/[:,]AUDIO="[^"]+"/.test(line) || /[:,]CODECS="[^"]*(?:mp4a|ac-3|ec-3|opus)[^"]*"/i.test(line));
}

function hlsAttr(line: string, key: string): string {
  const colon = line.indexOf(':');
  if (colon < 0) return '';
  const m = new RegExp('(?:^|,)\\s*' + key + '=(?:"([^"]*)"|([^,]*))').exec(line.slice(colon + 1));
  if (!m) return '';
  return m[1] !== undefined ? m[1] : (m[2] || '');
}

function ensureDefaultAudioMediaLine(line: string): string {
  let out = line;
  if (/(?:^|,)DEFAULT=(?:NO|YES)/i.test(out)) {
    out = out.replace(/(^|,)DEFAULT=NO/i, '$1DEFAULT=YES');
  } else {
    out += ',DEFAULT=YES';
  }
  if (/(?:^|,)AUTOSELECT=(?:NO|YES)/i.test(out)) {
    out = out.replace(/(^|,)AUTOSELECT=NO/i, '$1AUTOSELECT=YES');
  } else {
    out += ',AUTOSELECT=YES';
  }
  return out;
}

/**
 * Narrows an HLS master playlist to a SINGLE optimal audio-bearing video variant and ONLY its
 * matching `#EXT-X-MEDIA:TYPE=AUDIO` line (with `DEFAULT=YES,AUTOSELECT=YES` enforced).
 * Cuts FFmpeg HLS probe requests from 6-8 down to 2 and eliminates silent-audio track drops!
 */
export function selectBestHlsMaster(lines: string[], preference: string): string[] {
  const available = hlsResolutions(lines);
  const limit = parseQualityLimit(preference);
  const targetRes = available.length > 0 ?
    preferredVideoResolution(available, limit > 0 ? preference : 'p720') : '';

  interface CandidateVariant {
    infIndex: number;
    uriIndex: number;
    hasAudio: boolean;
    resolution: string;
    bandwidth: number;
    audioGroup: string;
  }

  const candidates: CandidateVariant[] = [];
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
    let uriIndex = -1;
    for (let j = i + 1; j < lines.length; j++) {
      if (lines[j] && !lines[j].startsWith('#')) {
        uriIndex = j;
        break;
      }
      if (lines[j].startsWith('#EXT-X-STREAM-INF:')) break;
    }
    if (uriIndex < 0) continue;
    candidates.push({
      infIndex: i,
      uriIndex,
      hasAudio: hlsVariantHasAudio(line),
      resolution: hlsResolution(line),
      bandwidth: Number(hlsAttr(line, 'BANDWIDTH')) || 0,
      audioGroup: hlsAttr(line, 'AUDIO')
    });
  }
  if (!candidates.length) return lines;

  const audioCandidates = candidates.filter((c: CandidateVariant) => c.hasAudio);
  const pool = audioCandidates.length ? audioCandidates : candidates;
  const resMatched = targetRes ? pool.filter((c: CandidateVariant) => c.resolution === targetRes) : pool;
  const ranked = (resMatched.length ? resMatched : pool).slice()
    .sort((a: CandidateVariant, b: CandidateVariant) => b.bandwidth - a.bandwidth);
  const chosen = ranked[0];
  const wantedAudioGroup = chosen.audioGroup;

  const output: string[] = [];
  let keptAudioMedia = false;
  let skippingStreamUri = false;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (line.startsWith('#EXT-X-STREAM-INF:')) {
      if (i === chosen.infIndex) {
        skippingStreamUri = false;
        output.push(line);
      } else {
        skippingStreamUri = true;
      }
      continue;
    }
    if (skippingStreamUri) {
      if (line && !line.startsWith('#')) {
        skippingStreamUri = false;
      }
      continue;
    }
    if (line.startsWith('#EXT-X-MEDIA:') && hlsAttr(line, 'TYPE') === 'AUDIO') {
      const groupId = hlsAttr(line, 'GROUP-ID');
      if (wantedAudioGroup) {
        if (groupId !== wantedAudioGroup) continue;
        if (!keptAudioMedia) {
          keptAudioMedia = true;
          output.push(ensureDefaultAudioMediaLine(line));
        } else {
          output.push(line);
        }
        continue;
      }
      output.push(ensureDefaultAudioMediaLine(line));
      continue;
    }
    output.push(line);
  }
  return output;
}

export function selectHlsResolution(lines: string[], resolution: string): string[] {
  const useAudio = lines.some((line: string) => hlsVariantHasAudio(line) &&
    (!resolution || hlsResolution(line) === resolution));
  if (!resolution && !useAudio) return lines;
  const output: string[] = [];
  let omitVariantUri = false;
  for (const line of lines) {
    if (line.startsWith('#EXT-X-STREAM-INF:')) {
      omitVariantUri = (!!resolution && hlsResolution(line) !== resolution) || (useAudio && !hlsVariantHasAudio(line));
      if (!omitVariantUri) output.push(line);
    } else if (line && !line.startsWith('#') && omitVariantUri) {
      omitVariantUri = false;
    } else {
      output.push(line);
    }
  }
  return output;
}
