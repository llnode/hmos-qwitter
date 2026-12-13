/**
 * Resource request filter for hidden background ArkWeb sessions (Home / VideoFeed / non-interactive Chat).
 * Blocks video/audio streams (video.twimg.com), images (pbs.twimg.com), fonts, and analytics telemetry
 * inside invisible WebViews so Chromium never downloads or MSE-decodes media concurrently with native libmpv/ArkUI.
 */
export function shouldBlockHiddenWebRequest(rawUrl: string, isMainFrame: boolean): boolean {
  if (!rawUrl || isMainFrame) return false;
  const lower = rawUrl.toLowerCase();
  if (lower.startsWith('https://video.twimg.com/') || lower.startsWith('http://video.twimg.com/')) {
    return true;
  }
  if (lower.startsWith('https://pbs.twimg.com/') || lower.startsWith('http://pbs.twimg.com/')) {
    return true;
  }
  // Block slow 3rd-party sign-in/analytics/payment scripts & X telemetry that stall cold/profile loads on proxy networks.
  if (lower.startsWith('https://accounts.google.com/') ||
      lower.startsWith('https://www.googletagmanager.com/') ||
      lower.startsWith('https://www.google-analytics.com/') ||
      lower.startsWith('https://analytics.x.com/') ||
      lower.startsWith('https://analytics.twitter.com/') ||
      lower.startsWith('https://appleid.cdn-apple.com/') ||
      lower.startsWith('https://js.stripe.com/') ||
      lower.startsWith('https://m.stripe.network/') ||
      lower.startsWith('https://abs.twimg.com/emoji/') ||
      lower.startsWith('https://abs.twimg.com/favicons/')) {
    return true;
  }
  if (lower.includes('/i/api/1.1/jot/') ||
      lower.includes('/i/api/1.1/promoted_content/') ||
      lower.includes('/i/api/1.1/branch/') ||
      lower.includes('/i/api/2/guide_analytics')) {
    return true;
  }
  const pathOnly = lower.split('?')[0];
  if (pathOnly.endsWith('.woff2') || pathOnly.endsWith('.woff') ||
      pathOnly.endsWith('.ttf') || pathOnly.endsWith('.otf') ||
      pathOnly.endsWith('.m3u8') || pathOnly.endsWith('.m4s') ||
      pathOnly.endsWith('.ts') || pathOnly.endsWith('.mp4') ||
      pathOnly.endsWith('.webm') || pathOnly.endsWith('.mp3') ||
      pathOnly.endsWith('.aac') || pathOnly.endsWith('.ico')) {
    return true;
  }
  // Block static image assets inside hidden WebViews (preserve local media uploads & API endpoints).
  if (!lower.includes('/.qwitter-local-media/') && !lower.includes('/i/api/') && !lower.includes('/graphql/')) {
    if (pathOnly.endsWith('.png') || pathOnly.endsWith('.jpg') || pathOnly.endsWith('.jpeg') ||
        pathOnly.endsWith('.webp') || pathOnly.endsWith('.gif') || pathOnly.endsWith('.svg')) {
      return true;
    }
  }
  return false;
}

export function createBlockedWebResponse(): WebResourceResponse {
  const resp = new WebResourceResponse();
  resp.setResponseCode(204);
  resp.setReasonMessage('Blocked');
  resp.setResponseData('');
  resp.setResponseEncoding('utf-8');
  resp.setResponseMimeType('text/plain');
  resp.setResponseIsReady(true);
  return resp;
}

const PASS_THROUGH: WebResourceResponse | null = null;

export function passThroughWebResponse(): WebResourceResponse {
  // HarmonyOS SDK web.d.ts documents returning null to pass through, though Callback<..., WebResourceResponse> omits | null.
  return PASS_THROUGH!;
}

// Minimal valid 1x1 transparent PNG (67 bytes): lets hidden Chat WebView fire img.onload
// with ZERO network traffic so XChat React <Avatar> never unmounts <img src="pbs.twimg.com/...">!
const TRANSPARENT_PNG_1X1: Uint8Array = new Uint8Array([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82
]);

export function createTransparentPixelWebResponse(): WebResourceResponse {
  const resp = new WebResourceResponse();
  resp.setResponseCode(200);
  resp.setReasonMessage('OK');
  resp.setResponseData(TRANSPARENT_PNG_1X1.buffer.slice(0));
  resp.setResponseEncoding('binary');
  resp.setResponseMimeType('image/png');
  resp.setResponseIsReady(true);
  return resp;
}

export function interceptHiddenWebRequest(event?: OnInterceptRequestEvent): WebResourceResponse {
  if (!event || !event.request) return passThroughWebResponse();
  const reqUrl = event.request.getRequestUrl();
  if (shouldBlockHiddenWebRequest(reqUrl, event.request.isMainFrame())) {
    return createBlockedWebResponse();
  }
  return passThroughWebResponse();
}

/**
 * Filter for hidden non-interactive Chat/XChat WebView:
 * - Replies to image requests (`pbs.twimg.com`, default profile avatars) with an in-memory 1x1 PNG (200 OK)
 *   so zero bytes hit the network while XChat keeps `<img src="...">` intact in the DOM for native extraction.
 * - Still blocks video streams, fonts, and telemetry/analytics.
 */
export function interceptHiddenChatWebRequest(event?: OnInterceptRequestEvent): WebResourceResponse {
  if (!event || !event.request) return passThroughWebResponse();
  if (event.request.isMainFrame()) return passThroughWebResponse();
  const reqUrl = event.request.getRequestUrl();
  const lower = (reqUrl || '').toLowerCase();
  if (lower.startsWith('https://pbs.twimg.com/') || lower.startsWith('http://pbs.twimg.com/') ||
      lower.startsWith('https://abs.twimg.com/sticky/default_profile_images/')) {
    return createTransparentPixelWebResponse();
  }
  if (shouldBlockHiddenWebRequest(reqUrl, false)) {
    return createBlockedWebResponse();
  }
  return passThroughWebResponse();
}

/**
 * Lighter request filter for short-lived composer WebViews: blocks slow analytics/telemetry/fonts
 * without blocking attachment image/video previews (`pbs.twimg.com` / `video.twimg.com`).
 */
export function interceptComposerWebRequest(event?: OnInterceptRequestEvent): WebResourceResponse {
  if (!event || !event.request) return passThroughWebResponse();
  if (event.request.isMainFrame()) return passThroughWebResponse();
  const lower = event.request.getRequestUrl().toLowerCase();
  if (lower.startsWith('https://accounts.google.com/') ||
      lower.startsWith('https://www.googletagmanager.com/') ||
      lower.startsWith('https://www.google-analytics.com/') ||
      lower.startsWith('https://analytics.x.com/') ||
      lower.startsWith('https://analytics.twitter.com/') ||
      lower.startsWith('https://appleid.cdn-apple.com/') ||
      lower.startsWith('https://js.stripe.com/') ||
      lower.startsWith('https://m.stripe.network/') ||
      lower.includes('/i/api/1.1/jot/') ||
      lower.includes('/i/api/1.1/promoted_content/') ||
      lower.includes('/i/api/1.1/branch/') ||
      lower.includes('/i/api/2/guide_analytics')) {
    return createBlockedWebResponse();
  }
  const pathOnly = lower.split('?')[0];
  if (pathOnly.endsWith('.woff2') || pathOnly.endsWith('.woff') ||
      pathOnly.endsWith('.ttf') || pathOnly.endsWith('.otf')) {
    return createBlockedWebResponse();
  }
  return passThroughWebResponse();
}
