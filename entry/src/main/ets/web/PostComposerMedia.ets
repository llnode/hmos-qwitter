import { util } from '@kit.ArkTS';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { X_ORIGIN } from './XPage';

const MEDIA_PREFIX: string = X_ORIGIN + '/.qwitter-local-media/';
const FORMATS: Map<string, string> = new Map([
  ['jpg', 'image/jpeg'], ['jpeg', 'image/jpeg'], ['png', 'image/png'], ['webp', 'image/webp'], ['gif', 'image/gif'],
  ['mp4', 'video/mp4'], ['mov', 'video/quicktime'], ['m4v', 'video/mp4'], ['webm', 'video/webm']
]);

export interface PostAttachment {
  uri: string;
  name: string;
  type: string;
  size: number;
}

export interface PostUpload {
  url: string;
  name: string;
  type: string;
  size: number;
}

export async function selectPostAttachments(maxCount: number = 4): Promise<PostAttachment[]> {
  const limit = Math.max(1, Math.min(4, Math.floor(maxCount)));
  const options = new photoAccessHelper.PhotoSelectOptions();
  options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_VIDEO_TYPE;
  options.maxSelectNumber = limit;
  const result = await new photoAccessHelper.PhotoViewPicker().select(options);
  const attachments: PostAttachment[] = [];
  for (const uri of result.photoUris.slice(0, limit)) {
    const name = new fileUri.FileUri(uri).name;
    const ext = name.split('.').pop()?.toLowerCase() || '';
    const type = FORMATS.get(ext);
    if (!type) throw new Error('unsupported attachment');
    const file = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
    try {
      const size = (await fileIo.stat(file.fd)).size;
      if (!size) throw new Error('empty attachment');
      attachments.push({ uri, name, type, size });
    } finally {
      await fileIo.close(file);
    }
  }
  return attachments;
}

export class PostMediaBridge {
  private readonly sources: Map<string, PostAttachment> = new Map();

  prepare(attachments: PostAttachment[]): PostUpload[] {
    this.sources.clear();
    const key = util.generateRandomUUID();
    return attachments.map((item: PostAttachment, index: number): PostUpload => {
      const url = MEDIA_PREFIX + key + '/' + index.toString();
      this.sources.set(url, item);
      return { url, name: item.name, type: item.type, size: item.size };
    });
  }

  respond(request: WebResourceRequest): WebResourceResponse | null {
    const url = request.getRequestUrl();
    if (!url.startsWith(MEDIA_PREFIX)) return null;
    const response = new WebResourceResponse();
    const source = this.sources.get(url);
    if (source && !request.isMainFrame() && request.getRequestMethod() === 'GET') {
      let opened: fileIo.File | undefined = undefined;
      try {
        opened = fileIo.openSync(source.uri, fileIo.OpenMode.READ_ONLY);
        response.setResponseMimeType(source.type);
        response.setResponseHeader([{ headerKey: 'Cache-Control', headerValue: 'no-store' },
          { headerKey: 'Content-Length', headerValue: source.size.toString() }]);
        // ArkWeb assumes ownership of the numeric fd passed to setResponseData(fd) and closes it after streaming.
        response.setResponseData(opened.fd);
        opened = undefined;
        response.setResponseCode(200);
        response.setReasonMessage('OK');
        response.setResponseIsReady(true);
        return response;
      } catch (_) {
        if (opened) {
          try { fileIo.closeSync(opened); } catch (_) {}
        }
      }
    }
    response.setResponseMimeType('text/plain');
    response.setResponseData('');
    response.setResponseCode(404);
    response.setReasonMessage('Not Found');
    response.setResponseIsReady(true);
    return response;
  }

  clear(): void {
    this.sources.clear();
  }
}
