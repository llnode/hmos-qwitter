import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { http } from '@kit.NetworkKit';
import { imageAtSize, videoDimensions } from './XPage';
import { isAudioVideoSource, isStandaloneVideoPlaylist, unwrapVideoTargetUrl } from './VideoQuality';
import { BRIDGE_URL_KEY, extractBridgeProxyTarget, isTrustedBridgeMediaProxyUrl, normalizeBridgeUrl } from '../data/BridgePreferences';
import { VideoWebSource } from './VideoWebSource';
import { downloadVideoFile } from './HlsDownload';
import { hilog } from '@kit.PerformanceAnalysisKit';

export class MediaQuality {
  readonly title: string;
  readonly url: string;
  readonly extension: string;
  readonly size: number;

  constructor(title: string, url: string, extension: string, size: number = 0) {
    this.title = title;
    this.url = url;
    this.extension = extension;
    this.size = size;
  }
}

export interface MediaSaveTarget {
  uri: string;
  extension: string;
  file: fileIo.File;
}

const PHOTO_PATH_RE = /^https:\/\/pbs\.twimg\.com\/(?:media|card_img|ext_tw_video_thumb|amplify_video_thumb|tweet_video_thumb)\//;

export function isSaveablePhotoUrl(src: string): boolean {
  if (PHOTO_PATH_RE.test(src)) return true;
  const inner = extractBridgeProxyTarget(src);
  if (!inner || !PHOTO_PATH_RE.test(inner)) return false;
  try {
    const bridgeBase = normalizeBridgeUrl(AppStorage.get<string>(BRIDGE_URL_KEY) || '');
    return !!bridgeBase && isTrustedBridgeMediaProxyUrl(src, bridgeBase, ['pbs.twimg.com']);
  } catch (_) {
    return false;
  }
}

export function resolveSaveVideoSource(sources: string[]): string {
  const master = sources.find((source: string) => /\.m3u8(?:\?|$)/i.test(unwrapVideoTargetUrl(source)) &&
    !isAudioVideoSource(source) && !isStandaloneVideoPlaylist(source));
  return master || videoQualities(sources)[0]?.url || sources.find((source: string) =>
    /\.m3u8(?:\?|$)/i.test(unwrapVideoTargetUrl(source)) && !isAudioVideoSource(source)) || '';
}

export async function deleteFailedSaveTarget(context: common.UIAbilityContext, uri: string): Promise<void> {
  if (!uri) return;
  try {
    await photoAccessHelper.MediaAssetChangeRequest.deleteAssets(context, [uri]);
  } catch (_) {}
}

// Called immediately by a successful system SaveButton, before any network operation.
export async function createMediaSaveTarget(context: common.UIAbilityContext, name: string,
  photo: string): Promise<MediaSaveTarget> {
  const rawPhoto = photo ? unwrapVideoTargetUrl(photo) : '';
  const format = rawPhoto ? /[?&]format=(jpg|jpeg|png|webp|gif|avif)(?:&|$)/i.exec(rawPhoto)?.[1] ||
    /\.(jpg|jpeg|png|webp|gif|avif)(?:[?:]|$)/i.exec(rawPhoto)?.[1] || 'jpg' : 'mp4';
  const extension = format.toLowerCase() === 'jpeg' ? 'jpg' : format.toLowerCase();
  const helper = photoAccessHelper.getPhotoAccessHelper(context);
  const uri = await helper.createAsset(photo ? photoAccessHelper.PhotoType.IMAGE : photoAccessHelper.PhotoType.VIDEO,
    extension, { title: name });
  if (!uri) throw new Error('Save authorization unavailable');
  try {
    const file = await fileIo.open(uri, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    hilog.info(0x0000, 'QwitterDownload', 'destination authorized and opened');
    return { uri, extension, file };
  } catch (error) {
    await deleteFailedSaveTarget(context, uri);
    throw new Error((error as Error).message || 'Cannot open saved asset');
  }
}

// Download photo to sandbox cache first, then create the Gallery asset only after bytes are verified
// (avoids leaking 0-byte phantom assets into the user's Gallery when a download fails or is invalid).
export async function savePhotoDirect(context: common.UIAbilityContext, src: string, name: string): Promise<boolean> {
  if (!isSaveablePhotoUrl(src)) {
    throw new Error('Invalid X photo URL');
  }
  let temp = '';
  let targetUri = '';
  let targetFile: fileIo.File | undefined = undefined;
  try {
    for (const url of new Set([imageAtSize(src), imageAtSize(src, 'large'), src])) {
      // HarmonyOS NetworkKit forbids reusing a single HttpRequest across requests; allocate fresh per fallback URL.
      const client = http.createHttp();
      let response: http.HttpResponse | null = null;
      try {
        response = await client.request(url, {
          method: http.RequestMethod.GET,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          maxLimit: 32 * 1024 * 1024,
          connectTimeout: 8000,
          readTimeout: 15000
        }).catch(() => null);
      } finally {
        try { client.destroy(); } catch (_) {}
      }
      if (response?.responseCode !== 200 || !(response.result instanceof ArrayBuffer) ||
        !response.result.byteLength) continue;
      const headers = response.header as Record<string, string>;
      const contentType = headers['content-type'] || headers['Content-Type'] || '';
      const format = /^image\/(jpeg|png|webp|gif|avif)\b/i.exec(contentType)?.[1]?.toLowerCase();
      if (!format) continue;
      const extension = format === 'jpeg' ? 'jpg' : format;
      temp = context.cacheDir + '/' + name + '-' + Date.now().toString() + '.' + extension;
      const file = await fileIo.open(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        await fileIo.write(file.fd, response.result);
      } finally {
        await fileIo.close(file);
      }
      const helper = photoAccessHelper.getPhotoAccessHelper(context);
      targetUri = await helper.createAsset(photoAccessHelper.PhotoType.IMAGE, extension, { title: name });
      if (!targetUri) throw new Error('Save authorization unavailable');
      targetFile = await fileIo.open(targetUri, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      await fileIo.copyFile(temp, targetFile.fd);
      await fileIo.close(targetFile);
      targetFile = undefined;
      return true;
    }
    throw new Error('X photo download failed');
  } catch (err) {
    if (targetFile) {
      await fileIo.close(targetFile).catch(() => {});
      targetFile = undefined;
    }
    if (targetUri) {
      await deleteFailedSaveTarget(context, targetUri);
    }
    throw (err instanceof Error ? err : new Error(String(err || 'X photo download failed')));
  } finally {
    if (temp) await fileIo.unlink(temp).catch(() => {});
  }
}

export async function savePhoto(context: common.UIAbilityContext, src: string, name: string, target: MediaSaveTarget): Promise<boolean> {
  if (!isSaveablePhotoUrl(src)) {
    throw new Error('Invalid X photo URL');
  }
  let temp = '';
  try {
    for (const url of new Set([imageAtSize(src), imageAtSize(src, 'large'), src])) {
      const client = http.createHttp();
      let response: http.HttpResponse | null = null;
      try {
        response = await client.request(url, {
          method: http.RequestMethod.GET,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          maxLimit: 32 * 1024 * 1024,
          connectTimeout: 8000,
          readTimeout: 15000
        }).catch(() => null);
      } finally {
        try { client.destroy(); } catch (_) {}
      }
      if (response?.responseCode !== 200 || !(response.result instanceof ArrayBuffer) ||
        !response.result.byteLength) continue;
      const headers = response.header as Record<string, string>;
      const contentType = headers['content-type'] || headers['Content-Type'] || '';
      const format = /^image\/(jpeg|png|webp|gif|avif)\b/i.exec(contentType)?.[1]?.toLowerCase();
      if (!format) continue;
      const extension = format === 'jpeg' ? 'jpg' : format;
      temp = context.cacheDir + '/' + name + '-' + Date.now().toString() + '.' + extension;
      const file = await fileIo.open(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try {
        await fileIo.write(file.fd, response.result);
      } finally {
        await fileIo.close(file);
      }
      await fileIo.copyFile(temp, target.file.fd);
      return true;
    }
    throw new Error('X photo download failed');
  } finally {
    if (temp) await fileIo.unlink(temp).catch(() => {});
  }
}

// MP4 files for a video, largest first (X lists them in page order, which is often smallest first).
export function videoQualities(sources: string[]): MediaQuality[] {
  const labels = new Set<string>();
  const qualities: MediaQuality[] = [];
  for (const src of sources) {
    if (!/\.mp4(?:\?|$)/i.test(unwrapVideoTargetUrl(src)) || isAudioVideoSource(src)) continue;
    const dimensions = videoDimensions(src);
    const label = dimensions ? dimensions[1] + ' × ' + dimensions[2] : '网页提供的画质';
    if (labels.has(label)) continue;
    labels.add(label);
    const pixels = dimensions ? Number(dimensions[1]) * Number(dimensions[2]) : 0;
    qualities.push(new MediaQuality(label, src, 'mp4', pixels));
  }
  return qualities.sort((a: MediaQuality, b: MediaQuality) => b.size - a.size);
}

export async function saveVideo(context: common.UIAbilityContext, sources: string[], web: VideoWebSource,
  name: string, active: () => boolean, target: MediaSaveTarget,
  progress: (fraction: number) => void): Promise<boolean> {
  const master = sources.find((source: string) => /\.m3u8(?:\?|$)/i.test(unwrapVideoTargetUrl(source)) &&
    !isAudioVideoSource(source) && !isStandaloneVideoPlaylist(source));
  const source = master || videoQualities(sources)[0]?.url || sources.find((source: string) =>
    /\.m3u8(?:\?|$)/i.test(unwrapVideoTargetUrl(source)) && !isAudioVideoSource(source));
  if (!source) throw new Error('Video source unavailable');
  const temp = await downloadVideoFile(context, source, sources, web, name, active, progress);
  try {
    if (!active()) throw new Error('Video download cancelled');
    hilog.info(0x0000, 'QwitterDownload', 'gallery write begin');
    await fileIo.copyFile(temp, target.file.fd);
    progress(1);
    return true;
  } finally {
    try { await fileIo.unlink(temp); } catch (_) {}
  }
}
