import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { common, wantAgent, Want, WantAgent } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';

const SESSION_TAG: string = 'windchime_audio';
const ABILITY_NAME: string = 'EntryAbility';
const PAUSE_GRACE_MS: number = 15000;

/**
 * Media payload mirrored from the Flutter side (`syncMediaState`).
 */
export class MediaStatePayload {
  trackId: number = -1;
  title: string = '';
  artist: string = '';
  album: string = '';
  coverPath: string = '';
  durationMs: number = 0;
  positionMs: number = 0;
  isPlaying: boolean = false;
  isFavorite: boolean = false;
  playMode: string = 'listLoop';
  lyric: string = '';
  reason: string = 'state';
}

/**
 * HarmonyOS AVSession + continuous-task bridge.
 *
 * - Decodes cover art into an `image.PixelMap` (max 512px) with default `CD.png` fallback
 *   so the system Media Control Center and lock screen always render crisp artwork.
 * - Deduplicates `setAVMetadata` calls using a metadata fingerprint.
 * - Reconciles `audioPlayback` continuous-task state through a converging desired-state
 *   loop with a 15 s pause grace period so brief pauses or track switches never get frozen.
 */
export class MediaSessionBridge {
  private context: common.UIAbilityContext;
  private emitCommand: (command: string, positionMs: number, reason: string) => void;
  private session: avSession.AVSession | null = null;
  private sessionPending: Promise<avSession.AVSession | null> | null = null;

  private lastMetadataKey: string = '';
  private cachedCoverPath: string = '';
  private cachedCoverPixelMap: image.PixelMap | null = null;
  private defaultCoverPixelMap: image.PixelMap | null = null;

  private backgroundRunning: boolean = false;
  private desiredBackground: boolean = false;
  private bgReconciling: boolean = false;
  private pauseStopTimerId: number | null = null;
  private released: boolean = false;

  constructor(
    context: common.UIAbilityContext,
    emitCommand: (command: string, positionMs: number, reason: string) => void
  ) {
    this.context = context;
    this.emitCommand = emitCommand;
  }

  private mapLoopMode(mode: avSession.LoopMode): string {
    switch (mode) {
      case avSession.LoopMode.LOOP_MODE_SINGLE:
        return 'singleLoop';
      case avSession.LoopMode.LOOP_MODE_SHUFFLE:
        return 'shuffle';
      case avSession.LoopMode.LOOP_MODE_SEQUENCE:
        return 'sequential';
      default:
        return 'listLoop';
    }
  }

  private toLoopMode(playMode: string): avSession.LoopMode {
    if (playMode === 'singleLoop') {
      return avSession.LoopMode.LOOP_MODE_SINGLE;
    }
    if (playMode === 'shuffle') {
      return avSession.LoopMode.LOOP_MODE_SHUFFLE;
    }
    if (playMode === 'sequential') {
      return avSession.LoopMode.LOOP_MODE_SEQUENCE;
    }
    return avSession.LoopMode.LOOP_MODE_LIST;
  }

  private buildWantAgent(): Promise<WantAgent> {
    const want: Want = {
      bundleName: this.context.abilityInfo.bundleName,
      abilityName: ABILITY_NAME
    };
    const info: wantAgent.WantAgentInfo = {
      wants: [want],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 100,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    return wantAgent.getWantAgent(info);
  }

  private async createSession(): Promise<avSession.AVSession | null> {
    try {
      const session: avSession.AVSession = await avSession.createAVSession(
        this.context,
        SESSION_TAG,
        'audio'
      );
      session.on('play', () => this.emitCommand('play', -1, ''));
      session.on('pause', () => this.emitCommand('pause', -1, ''));
      session.on('stop', () => this.emitCommand('stop', -1, ''));
      session.on('playNext', () => this.emitCommand('next', -1, ''));
      session.on('playPrevious', () => this.emitCommand('prev', -1, ''));
      session.on('seek', (time: number) => {
        this.emitCommand('seek', Math.max(0, Math.round(time)), '');
      });
      session.on('fastForward', () => this.emitCommand('fast_forward', -1, ''));
      session.on('rewind', () => this.emitCommand('rewind', -1, ''));
      session.on('toggleFavorite', () => this.emitCommand('toggle_favorite', -1, ''));
      session.on('setLoopMode', (mode: avSession.LoopMode) => {
        this.emitCommand('set_play_mode', -1, this.mapLoopMode(mode));
      });
      try {
        const launch: WantAgent = await this.buildWantAgent();
        await session.setLaunchAbility(launch);
      } catch (launchError) {
        console.error(`[WindChime] setLaunchAbility failed: ${launchError}`);
      }
      await session.activate();
      this.session = session;
      return session;
    } catch (error) {
      const err = error as BusinessError;
      console.error(`[WindChime] createAVSession failed: ${err.code} ${err.message}`);
      return null;
    }
  }

  private ensureSession(): Promise<avSession.AVSession | null> {
    if (this.session !== null) {
      return Promise.resolve(this.session);
    }
    if (this.sessionPending === null) {
      this.sessionPending = this.createSession();
      this.sessionPending.then((session: avSession.AVSession | null) => {
        if (session === null) {
          this.sessionPending = null;
        }
      }).catch(() => {
        this.sessionPending = null;
      });
    }
    return this.sessionPending;
  }

  private stripFilePrefix(path: string): string {
    if (path.startsWith('file://')) {
      return path.substring('file://'.length);
    }
    return path;
  }

  private async getDefaultCoverPixelMap(): Promise<image.PixelMap | null> {
    if (this.defaultCoverPixelMap !== null) {
      return this.defaultCoverPixelMap;
    }
    let imageSource: image.ImageSource | null = null;
    try {
      const rawData: Uint8Array = await this.context.resourceManager.getRawFileContent(
        'flutter_assets/assets/images/CD.png'
      );
      const copyBuf = rawData.buffer.slice(
        rawData.byteOffset,
        rawData.byteOffset + rawData.byteLength
      );
      imageSource = image.createImageSource(copyBuf);
      const pixelMap = await imageSource.createPixelMap({
        desiredSize: { width: 512, height: 512 }
      });
      this.defaultCoverPixelMap = pixelMap;
      return pixelMap;
    } catch (error) {
      console.error(`[WindChime] default cover decode failed: ${error}`);
      return null;
    } finally {
      if (imageSource !== null) {
        await imageSource.release().catch(() => {});
      }
    }
  }

  private async decodeCoverPixelMap(coverPath: string): Promise<image.PixelMap | null> {
    const cleanPath = this.stripFilePrefix(coverPath.trim());
    if (cleanPath.length === 0) {
      return this.getDefaultCoverPixelMap();
    }
    if (cleanPath === this.cachedCoverPath && this.cachedCoverPixelMap !== null) {
      return this.cachedCoverPixelMap;
    }

    let file: fs.File | null = null;
    let imageSource: image.ImageSource | null = null;
    try {
      file = fs.openSync(cleanPath, fs.OpenMode.READ_ONLY);
      imageSource = image.createImageSource(file.fd);
      const info = await imageSource.getImageInfo();
      const maxEdge = Math.max(info.size.width, info.size.height);
      const decodeOptions: image.DecodingOptions = {};
      if (maxEdge > 512) {
        const scale = 512 / maxEdge;
        decodeOptions.desiredSize = {
          width: Math.max(1, Math.round(info.size.width * scale)),
          height: Math.max(1, Math.round(info.size.height * scale))
        };
      }
      const nextPixelMap = await imageSource.createPixelMap(decodeOptions);
      if (this.cachedCoverPixelMap !== null) {
        await this.cachedCoverPixelMap.release().catch(() => {});
      }
      this.cachedCoverPath = cleanPath;
      this.cachedCoverPixelMap = nextPixelMap;
      return nextPixelMap;
    } catch (error) {
      console.error(`[WindChime] cover decode failed (${cleanPath}): ${error}`);
      return this.getDefaultCoverPixelMap();
    } finally {
      if (imageSource !== null) {
        await imageSource.release().catch(() => {});
      }
      if (file !== null) {
        try {
          fs.closeSync(file);
        } catch (_closeErr) {
          // Safe ignore
        }
      }
    }
  }

  private clearPauseStopTimer(): void {
    if (this.pauseStopTimerId !== null) {
      clearTimeout(this.pauseStopTimerId);
      this.pauseStopTimerId = null;
    }
  }

  private requestBackgroundState(wantRunning: boolean, immediateStop: boolean): void {
    if (this.released) {
      return;
    }
    if (wantRunning) {
      this.clearPauseStopTimer();
      this.desiredBackground = true;
      this.reconcileBackgroundTask().catch(() => {});
      return;
    }
    if (immediateStop) {
      this.clearPauseStopTimer();
      this.desiredBackground = false;
      this.reconcileBackgroundTask().catch(() => {});
      return;
    }
    if (this.pauseStopTimerId === null && (this.backgroundRunning || this.desiredBackground)) {
      this.pauseStopTimerId = setTimeout(() => {
        this.pauseStopTimerId = null;
        this.desiredBackground = false;
        this.reconcileBackgroundTask().catch(() => {});
      }, PAUSE_GRACE_MS);
    }
  }

  private async reconcileBackgroundTask(): Promise<void> {
    if (this.bgReconciling) {
      return;
    }
    this.bgReconciling = true;
    try {
      while (this.desiredBackground !== this.backgroundRunning) {
        const target = this.desiredBackground;
        if (target) {
          if (this.released) {
            this.desiredBackground = false;
            break;
          }
          try {
            const agent: WantAgent = await this.buildWantAgent();
            await backgroundTaskManager.startBackgroundRunning(
              this.context,
              backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK,
              agent
            );
            this.backgroundRunning = true;
          } catch (error) {
            const err = error as BusinessError;
            console.error(`[WindChime] startBackgroundRunning failed: ${err.code} ${err.message}`);
            break;
          }
        } else {
          try {
            await backgroundTaskManager.stopBackgroundRunning(this.context);
          } catch (error) {
            const err = error as BusinessError;
            console.error(`[WindChime] stopBackgroundRunning failed: ${err.code} ${err.message}`);
          } finally {
            this.backgroundRunning = false;
          }
        }
      }
    } finally {
      this.bgReconciling = false;
    }
  }

  private hashText(value: string): number {
    let hash = 0x811c9dc5;
    for (let i = 0; i < value.length; i++) {
      hash ^= value.charCodeAt(i);
      hash = Math.imul(hash, 0x01000193) >>> 0;
    }
    return hash >>> 0;
  }

  async sync(payload: MediaStatePayload): Promise<void> {
    if (this.released) {
      return;
    }
    const session = await this.ensureSession();
    if (session === null) {
      return;
    }
    try {
      const metadataKey =
        `${payload.trackId}|${payload.title}|${payload.artist}|${payload.album}|${payload.durationMs}|${payload.coverPath}|${payload.lyric.length}:${this.hashText(payload.lyric)}`;
      if (metadataKey !== this.lastMetadataKey) {
        const metadata: avSession.AVMetadata = {
          assetId: `${payload.trackId}`,
          title: payload.title,
          artist: payload.artist,
          album: payload.album,
          duration: payload.durationMs > 0 ? payload.durationMs : 1,
          lyric: payload.lyric
        };
        const coverPixelMap = await this.decodeCoverPixelMap(payload.coverPath);
        if (coverPixelMap !== null) {
          metadata.mediaImage = coverPixelMap;
        }
        try {
          await session.setAVMetadata(metadata);
          this.lastMetadataKey = metadataKey;
        } catch (metadataError) {
          const err = metadataError as BusinessError;
          console.error(`[WindChime] setAVMetadata failed: ${err.code} ${err.message}`);
          if (metadata.lyric !== undefined) {
            const fallbackMetadata: avSession.AVMetadata = {
              assetId: metadata.assetId,
              title: metadata.title,
              artist: metadata.artist,
              album: metadata.album,
              duration: metadata.duration
            };
            if (coverPixelMap !== null) {
              fallbackMetadata.mediaImage = coverPixelMap;
            }
            try {
              await session.setAVMetadata(fallbackMetadata);
              this.lastMetadataKey = metadataKey;
            } catch (fallbackError) {
              const fallbackErr = fallbackError as BusinessError;
              console.error(
                `[WindChime] fallback setAVMetadata failed: ${fallbackErr.code} ${fallbackErr.message}`
              );
            }
          }
        }
      }

      let state: avSession.PlaybackState = avSession.PlaybackState.PLAYBACK_STATE_PAUSE;
      if (payload.reason === 'stop') {
        state = avSession.PlaybackState.PLAYBACK_STATE_STOP;
      } else if (payload.isPlaying) {
        state = avSession.PlaybackState.PLAYBACK_STATE_PLAY;
      }
      const position: avSession.PlaybackPosition = {
        elapsedTime: Math.max(0, Math.round(payload.positionMs)),
        updateTime: Date.now()
      };
      const playbackState: avSession.AVPlaybackState = {
        state: state,
        position: position,
        loopMode: this.toLoopMode(payload.playMode),
        isFavorite: payload.isFavorite
      };
      // HarmonyOS AVSession rejects speed <= 0 with 401 ("native invalid parameters").
      if (payload.isPlaying) {
        playbackState.speed = 1.0;
      }
      if (payload.durationMs > 0) {
        playbackState.duration = payload.durationMs;
        playbackState.bufferedTime = payload.durationMs;
      }
      try {
        await session.setAVPlaybackState(playbackState);
      } catch (stateError) {
        const err = stateError as BusinessError;
        console.error(`[WindChime] setAVPlaybackState failed: ${err.code} ${err.message}`);
        const minimalState: avSession.AVPlaybackState = {
          state: state,
          position: position
        };
        try {
          await session.setAVPlaybackState(minimalState);
        } catch (minimalError) {
          const minimalErr = minimalError as BusinessError;
          console.error(
            `[WindChime] minimal setAVPlaybackState failed: ${minimalErr.code} ${minimalErr.message}`
          );
        }
      }

      if (payload.isPlaying && payload.reason !== 'stop') {
        this.requestBackgroundState(true, false);
      } else if (payload.reason === 'stop') {
        this.requestBackgroundState(false, true);
      } else {
        this.requestBackgroundState(false, false);
      }
    } catch (error) {
      const err = error as BusinessError;
      console.error(`[WindChime] sync session failed: ${err.code} ${err.message}`);
    }
  }

  async release(): Promise<void> {
    this.released = true;
    this.clearPauseStopTimer();
    this.desiredBackground = false;
    await this.reconcileBackgroundTask();
    if (this.session !== null) {
      try {
        const session: avSession.AVSession = this.session;
        this.session = null;
        this.sessionPending = null;
        await session.destroy();
      } catch (error) {
        const err = error as BusinessError;
        console.error(`[WindChime] destroy session failed: ${err.code} ${err.message}`);
      }
    }
    if (this.cachedCoverPixelMap !== null) {
      await this.cachedCoverPixelMap.release().catch(() => {});
      this.cachedCoverPixelMap = null;
    }
    if (this.defaultCoverPixelMap !== null) {
      await this.defaultCoverPixelMap.release().catch(() => {});
      this.defaultCoverPixelMap = null;
    }
    this.cachedCoverPath = '';
    this.lastMetadataKey = '';
  }
}
