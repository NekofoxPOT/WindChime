import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { common, wantAgent, Want, WantAgent } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

const SESSION_TAG: string = 'windchime_audio';
const BUNDLE_NAME: string = 'com.nekofox.windchime';
const ABILITY_NAME: string = 'EntryAbility';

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
  reason: string = 'state';
}

/**
 * HarmonyOS AVSession + continuous-task bridge.
 *
 * - Publishes playback metadata/state so the system Media Control Center and the
 *   lock screen show the playing track with play/pause/next/prev/seek controls.
 * - Keeps the process alive in background through an `audioPlayback` continuous
 *   task, which the platform requires alongside an active AVSession.
 */
export class MediaSessionBridge {
  private context: common.UIAbilityContext;
  private emitCommand: (command: string, positionMs: number, reason: string) => void;
  private session: avSession.AVSession | null = null;
  private sessionPending: Promise<avSession.AVSession | null> | null = null;
  private backgroundRunning: boolean = false;
  private backgroundBusy: boolean = false;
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
      bundleName: BUNDLE_NAME,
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

  private resolveCoverUri(coverPath: string): string {
    if (coverPath.length === 0) {
      return '';
    }
    if (coverPath.startsWith('file://') || coverPath.startsWith('http')) {
      return coverPath;
    }
    return `file://${coverPath}`;
  }

  private async startBackgroundTask(): Promise<void> {
    if (this.backgroundRunning || this.backgroundBusy || this.released) {
      return;
    }
    this.backgroundBusy = true;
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
    } finally {
      this.backgroundBusy = false;
    }
  }

  private async stopBackgroundTask(): Promise<void> {
    if (!this.backgroundRunning || this.backgroundBusy) {
      return;
    }
    this.backgroundBusy = true;
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
    } catch (error) {
      const err = error as BusinessError;
      console.error(`[WindChime] stopBackgroundRunning failed: ${err.code} ${err.message}`);
    } finally {
      this.backgroundRunning = false;
      this.backgroundBusy = false;
    }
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
      const metadata: avSession.AVMetadata = {
        assetId: `${payload.trackId}`,
        title: payload.title,
        artist: payload.artist,
        album: payload.album,
        duration: payload.durationMs > 0 ? payload.durationMs : 1
      };
      const coverUri = this.resolveCoverUri(payload.coverPath);
      if (coverUri.length > 0) {
        metadata.mediaImage = coverUri;
      }
      try {
        await session.setAVMetadata(metadata);
      } catch (metadataError) {
        const err = metadataError as BusinessError;
        console.error(`[WindChime] setAVMetadata failed: ${err.code} ${err.message}`);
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
      if (payload.durationMs > 0) {
        playbackState.duration = payload.durationMs;
        playbackState.bufferedTime = payload.durationMs;
      }
      if (payload.isPlaying) {
        playbackState.speed = 1.0;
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
        await this.startBackgroundTask();
      } else {
        await this.stopBackgroundTask();
      }
    } catch (error) {
      const err = error as BusinessError;
      console.error(`[WindChime] sync session failed: ${err.code} ${err.message}`);
    }
  }

  async release(): Promise<void> {
    this.released = true;
    await this.stopBackgroundTask();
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
  }
}
