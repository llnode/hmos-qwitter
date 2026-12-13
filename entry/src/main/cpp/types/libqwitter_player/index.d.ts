export interface MpvSample {
  position: number;
  duration: number;
  started: boolean;
  paused: boolean;
  buffering: boolean;
  completed: boolean;
  droppedFrames: number;
  decoderDroppedFrames: number;
  height: number;
  hdrOutput: boolean;
  aspect: number;
  error: number;
}

export const create: (
  url: string,
  surfaceId: string,
  autoplay: boolean,
  startSeconds: number,
  width: number,
  height: number,
  hardwareDecode: boolean,
  muted: boolean,
  loop: boolean,
  shaderCacheDir: string
) => number;

export const load: (
  id: number,
  url: string,
  autoplay: boolean,
  startSeconds: number,
  loop: boolean
) => boolean;

export const poll: (id: number) => MpvSample;
export const setPlaying: (id: number, playing: boolean) => boolean;
export const setVolume: (id: number, volume: number) => boolean;
export const setSpeed: (id: number, speed: number) => boolean;
export const resize: (id: number, width: number, height: number) => boolean;
export const setVideoOutput: (id: number, enabled: boolean) => boolean;
export const seek: (id: number, seconds: number) => boolean;
export const release: (id: number) => boolean;
