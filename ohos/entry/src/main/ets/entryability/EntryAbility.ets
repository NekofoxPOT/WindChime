import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import MethodChannel, {
  MethodResult
} from '@ohos/flutter_ohos/src/main/ets/plugin/common/MethodChannel';
import MethodCall from '@ohos/flutter_ohos/src/main/ets/plugin/common/MethodCall';
import picker from '@ohos.file.picker';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import promptAction from '@ohos.promptAction';
import { audio } from '@kit.AudioKit';
import { vibrator } from '@kit.SensorServiceKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { MediaSessionBridge, MediaStatePayload } from './MediaSessionBridge';

const PLATFORM_CHANNEL = 'com.nekofox.windchime/platform';

/**
 * HarmonyOS host for the Flutter shell.
 *
 * - sandbox directories for the Rust engine (`getFilesDir` / `getCacheDir`)
 * - audio import through the system `AudioViewPicker` (copy into sandbox)
 * - native toasts via `promptAction`
 * - external links via `UIAbilityContext.openLink`
 */
export default class EntryAbility extends FlutterAbility {
  private platformChannel: MethodChannel | null = null;
  private mediaSession: MediaSessionBridge | null = null;

  private emitMediaCommand(command: string, positionMs: number, reason: string): void {
    this.platformChannel?.invokeMethod('onMediaCommand', {
      command: command,
      positionMs: positionMs,
      reason: reason
    });
  }

  private ensureMediaSession(): MediaSessionBridge {
    if (this.mediaSession === null) {
      this.mediaSession = new MediaSessionBridge(
        this.context,
        (command: string, positionMs: number, reason: string) => {
          this.emitMediaCommand(command, positionMs, reason);
        }
      );
    }
    return this.mediaSession;
  }

  private parseNumber(call: MethodCall, key: string, fallback: number): number {
    const raw = `${call.argument(key)}`;
    if (raw === 'null' || raw === 'undefined' || raw.length === 0) {
      return fallback;
    }
    const parsed = Number(raw);
    return Number.isNaN(parsed) ? fallback : parsed;
  }

  private parseText(call: MethodCall, key: string, fallback: string): string {
    const raw = `${call.argument(key)}`;
    if (raw === 'null' || raw === 'undefined') {
      return fallback;
    }
    return raw;
  }

  private syncMediaState(call: MethodCall, result: MethodResult): void {
    const payload = new MediaStatePayload();
    payload.trackId = this.parseNumber(call, 'trackId', -1);
    payload.title = this.parseText(call, 'title', '');
    payload.artist = this.parseText(call, 'artist', '');
    payload.album = this.parseText(call, 'album', '');
    payload.coverPath = this.parseText(call, 'coverPath', '');
    payload.durationMs = this.parseNumber(call, 'durationMs', 0);
    payload.positionMs = this.parseNumber(call, 'positionMs', 0);
    payload.isPlaying = this.parseText(call, 'isPlaying', 'false') === 'true';
    payload.isFavorite = this.parseText(call, 'isFavorite', 'false') === 'true';
    payload.playMode = this.parseText(call, 'playMode', 'listLoop');
    payload.reason = this.parseText(call, 'reason', 'state');
    this.ensureMediaSession().sync(payload)
      .then(() => result.success(null))
      .catch(() => result.success(null));
  }

  onDestroy(): void {
    if (this.mediaSession !== null) {
      this.mediaSession.release().catch(() => {});
    }
    super.onDestroy();
  }

  configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine);
    GeneratedPluginRegistrant.registerWith(flutterEngine);

    this.platformChannel = new MethodChannel(flutterEngine.getDartExecutor(), PLATFORM_CHANNEL);
    this.platformChannel.setMethodCallHandler({
      onMethodCall: (call: MethodCall, result: MethodResult): void => {
        switch (call.method) {
          case 'getFilesDir':
            result.success(this.context.filesDir);
            break;
          case 'getCacheDir':
            result.success(this.context.cacheDir);
            break;
          case 'showToast':
            this.showToast(call, result);
            break;
          case 'importSongs':
            this.importSongs(call, result);
            break;
          case 'openExternalUrl':
            this.openExternalUrl(call, result);
            break;
          case 'ensureDownloadDir':
            this.ensureDownloadDir(result);
            break;
          case 'exitApp':
            this.exitApp(result);
            break;
          case 'getSystemVolume':
            this.getSystemVolume(result);
            break;
          case 'setSystemVolume':
            this.setSystemVolume(call, result);
            break;
          case 'setHardwareVolumeObservation':
            this.setHardwareVolumeObservation(call, result);
            break;
          case 'pickAvatar':
            this.pickAvatar(result);
            break;
          case 'setVolumePanelVisible':
            this.setVolumePanelVisible(call, result);
            break;
          case 'vibrate':
            this.vibrate(call, result);
            break;
          case 'syncMediaState':
            this.syncMediaState(call, result);
            break;
          default:
            result.notImplemented();
            break;
        }
      }
    });
  }

  private showToast(call: MethodCall, result: MethodResult): void {
    const rawMessage = `${call.argument('message')}`;
    const message = rawMessage === 'null' || rawMessage === 'undefined' ? '' : rawMessage;
    if (message.length === 0) {
      result.success(null);
      return;
    }
    try {
      promptAction.showToast({ message: message, duration: 3000 });
      result.success(null);
    } catch (error) {
      result.error('TOAST_FAILED', `${error}`, null);
    }
  }

  private tryEnsureDir(dir: string): string {
    try {
      fs.accessSync(dir);
      return '';
    } catch (accessError) {
      // Directory does not exist yet.
    }
    try {
      fs.mkdirSync(dir);
      return '';
    } catch (error) {
      return `${error}`;
    }
  }
  private async importSongs(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      const options = new picker.AudioSelectOptions();
      options.maxSelectNumber = 100;
      const audioPicker = new picker.AudioViewPicker(this.context);
      const uris = await audioPicker.select(options);
      const paths: string[] = [];
      for (const uri of uris) {
        try {
          paths.push(new fileUri.FileUri(uri).path);
        } catch (error) {
          console.error(`[WindChime] resolve uri failed: ${error}`);
        }
      }
      result.success(paths);
    } catch (error) {
      result.error('IMPORT_FAILED', `${error}`, null);
    }
  }
  private async openExternalUrl(call: MethodCall, result: MethodResult): Promise<void> {
    const rawUrl = `${call.argument('url')}`;
    const rawFallback = `${call.argument('fallbackUrl')}`;
    const url = rawUrl === 'null' || rawUrl === 'undefined' ? '' : rawUrl;
    const fallback = rawFallback === 'null' || rawFallback === 'undefined' ? '' : rawFallback;
    if (url.length === 0 && fallback.length === 0) {
      result.success(false);
      return;
    }
    if (url.length > 0) {
      try {
        await this.context.openLink(url);
        result.success(true);
        return;
      } catch (error) {
        console.error(`[WindChime] openLink failed: ${error}`);
      }
    }
    if (fallback.length > 0) {
      try {
        await this.context.openLink(fallback);
        result.success(true);
        return;
      } catch (error) {
        console.error(`[WindChime] open fallback failed: ${error}`);
      }
    }
    result.success(false);
  }

  private downloadPickerTried = false;

  private async ensureDownloadDir(result: MethodResult): Promise<void> {
    const candidates: string[] = [
      '/storage/media/100/local/files/Docs/Download/com.nekofox.windchime',
      new fileUri.FileUri('file://docs/storage/Users/currentUser/Download/com.nekofox.windchime').path
    ];

    const tryResolve = (): string => {
      for (const path of candidates) {
        try {
          if (fs.statSync(path).isDirectory()) {
            return path;
          }
        } catch (statError) {
          // Try to create below.
        }
        try {
          fs.mkdirSync(path);
          if (fs.statSync(path).isDirectory()) {
            return path;
          }
        } catch (mkdirError) {
          // Continue to next candidate.
        }
      }
      return '';
    };

    const existing = tryResolve();
    if (existing.length > 0) {
      result.success(existing);
      return;
    }

    // LinMusic mechanism: `DocumentViewPicker.save({ pickerMode: DOWNLOAD })` lets the
    // system create/grant access to the public Download folder once per install.
    if (!this.downloadPickerTried) {
      this.downloadPickerTried = true;
      try {
        const saveOptions = new picker.DocumentSaveOptions();
        saveOptions.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
        const docPicker = new picker.DocumentViewPicker(this.context);
        await docPicker.save(saveOptions);
      } catch (pickerError) {
        console.error(`[WindChime] download picker failed: ${pickerError}`);
      }
      const granted = tryResolve();
      if (granted.length > 0) {
        result.success(granted);
        return;
      }
    }

    const sandbox = `${this.context.filesDir}/download`;
    const sandboxError = this.tryEnsureDir(sandbox);
    if (sandboxError.length === 0) {
      result.success(sandbox);
      return;
    }
    result.error('DOWNLOAD_DIR_FAILED', sandboxError, null);
  }
  private exitApp(result: MethodResult): void {
    try {
      result.success(null);
      this.context.terminateSelf();
    } catch (error) {
      result.error('EXIT_FAILED', `${error}`, null);
    }
  }

  private async readVolume(type: audio.AudioVolumeType): Promise<number[]> {
    const manager = audio.getAudioManager().getVolumeManager();
    const group = await manager.getVolumeGroupManager(audio.DEFAULT_VOLUME_GROUP_ID);
    const current = await group.getVolume(type);
    const max = await group.getMaxVolume(type);
    const min = await group.getMinVolume(type);
    return [min, current, max];
  }

  private async getSystemVolume(result: MethodResult): Promise<void> {
    try {
      const values = await this.readVolume(audio.AudioVolumeType.MEDIA);
      result.success({ min: values[0], current: values[1], max: values[2], stepUnit: 1 });
    } catch (error) {
      result.error('VOLUME_FAILED', `${error}`, null);
    }
  }

  private async setSystemVolume(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      const rawLevel = `${call.argument('level')}`;
      const level = Number(rawLevel);
      const manager = audio.getAudioManager().getVolumeManager();
      const group = await manager.getVolumeGroupManager(audio.DEFAULT_VOLUME_GROUP_ID);
      if (!Number.isNaN(level)) {
        AppStorage.setOrCreate('systemVolumeLevel', Math.round(level));
        try {
          await audio.getAudioManager().setVolume(
            audio.AudioVolumeType.MEDIA,
            Math.round(level)
          );
        } catch (volumeError) {
          console.error(`[WindChime] setVolume failed: ${volumeError}`);
        }
      }
      const values = await this.readVolume(audio.AudioVolumeType.MEDIA);
      AppStorage.setOrCreate('systemVolumeLevel', values[1]);
      result.success({ min: values[0], current: values[1], max: values[2], stepUnit: 1 });
    } catch (error) {
      result.error('VOLUME_FAILED', `${error}`, null);
    }
  }

  private volumeListener: ((event: audio.VolumeEvent) => void) | null = null;

  private async setHardwareVolumeObservation(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      const rawEnabled = `${call.argument('enabled')}`;
      const enabled = rawEnabled === 'true';
      const manager = audio.getAudioManager().getVolumeManager();
      if (enabled) {
        if (this.volumeListener === null) {
          this.volumeListener = (event: audio.VolumeEvent) => {
            if (event.volumeType !== audio.AudioVolumeType.MEDIA) {
              return;
            }
            this.readVolume(audio.AudioVolumeType.MEDIA).then((values) => {
              AppStorage.setOrCreate('systemVolumeLevel', values[1]);
              this.platformChannel?.invokeMethod('onHardwareVolumeChanged', {
                min: values[0],
                current: values[1],
                max: values[2],
                stepUnit: 1
              });
            }).catch(() => {});
          };
          manager.on('volumeChange', this.volumeListener);
        }
      } else if (this.volumeListener !== null) {
        manager.off('volumeChange', this.volumeListener);
        this.volumeListener = null;
      }
      const values = await this.readVolume(audio.AudioVolumeType.MEDIA);
      result.success({ min: values[0], current: values[1], max: values[2], stepUnit: 1 });
    } catch (error) {
      result.error('VOLUME_FAILED', `${error}`, null);
    }
  }

  private async pickAvatar(result: MethodResult): Promise<void> {
    try {
      const options = new picker.PhotoSelectOptions();
      options.MIMEType = picker.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = 1;
      const photoPicker = new picker.PhotoViewPicker(this.context);
      const selectResult = await photoPicker.select(options);
      const uris = selectResult.photoUris;
      if (uris.length === 0) {
        result.success('');
        return;
      }
      const srcPath = new fileUri.FileUri(uris[0]).path;
      const dest = `${this.context.filesDir}/avatar.img`;
      await fs.copyFile(srcPath, dest);
      result.success(dest);
    } catch (error) {
      result.error('AVATAR_FAILED', `${error}`, null);
    }
  }

  private setVolumePanelVisible(call: MethodCall, result: MethodResult): void {
    const rawVisible = `${call.argument('visible')}`;
    AppStorage.setOrCreate('volumePanelVisible', rawVisible === 'true');
    this.readVolume(audio.AudioVolumeType.MEDIA)
      .then((values) => AppStorage.setOrCreate('systemVolumeLevel', values[1]))
      .catch(() => {});
    result.success(null);
  }

  private vibrate(call: MethodCall, result: MethodResult): void {
    try {
      const raw = `${call.argument('durationMs')}`;
      const parsed = Number(raw);
      const durationMs = Number.isNaN(parsed)
        ? 16
        : Math.round(Math.min(Math.max(parsed, 5), 60));
      vibrator.startVibration(
        { type: 'time', duration: durationMs },
        { usage: 'touch' }
      ).then(() => result.success(null)).catch((error: BusinessError) => {
        console.error(`[WindChime] vibrate failed: ${error.code} ${error.message}`);
        result.success(null);
      });
    } catch (error) {
      console.error(`[WindChime] vibrate exception: ${error}`);
      result.success(null);
    }
  }
}