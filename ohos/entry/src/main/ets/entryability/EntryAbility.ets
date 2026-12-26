import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import MethodChannel, {
  MethodResult
} from '@ohos/flutter_ohos/src/main/ets/plugin/common/MethodChannel';
import MethodCall from '@ohos/flutter_ohos/src/main/ets/plugin/common/MethodCall';
import { picker, fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { audio } from '@kit.AudioKit';
import { vibrator } from '@kit.SensorServiceKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { MediaSessionBridge, MediaStatePayload } from './MediaSessionBridge';

const PLATFORM_CHANNEL = 'com.nekofox.windchime/platform';
const VOLUME_SELF_ECHO_SUPPRESS_MS = 350;
const DOCUMENT_AUDIO_FILTER: string[] = [
  'Audio|.mp3,.flac,.wav,.m4a,.aac,.ogg,.alac,.aiff,.ape,.dsf,.dff,.m3u,.m3u8'
];

interface VolumeSnapshot {
  min: number;
  current: number;
  max: number;
  stepUnit: number;
}

interface DestinationTarget {
  destPath: string;
  skipCopy: boolean;
}

/**
 * HarmonyOS host for the Flutter shell.
 *
 * - sandbox directories for the Rust engine (`getFilesDir` / `getCacheDir`)
 * - audio import via `DocumentViewPicker` (or `AudioViewPicker`) copied into app sandbox
 * - avatar picking via `photoAccessHelper.PhotoViewPicker` staged into `cacheDir`
 * - system media volume driven exclusively by off-screen `AVVolumePanel` + `streamVolumeChange`
 * - native haptics via API 18+ `VibratorPatternBuilder` with intensity control
 * - AVSession + `audioPlayback` continuous task bridge
 * - `moveAbilityToBackground` and clean lifecycle teardown
 */
export default class EntryAbility extends FlutterAbility {
  private platformChannel: MethodChannel | null = null;
  private mediaSession: MediaSessionBridge | null = null;
  private streamVolumeListener: ((event: audio.StreamVolumeEvent) => void) | null = null;
  private lastAppVolumeSetMs: number = 0;
  private startupDownloadPrompted: boolean = false;
  private cleanedUp: boolean = false;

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

  private parseBool(call: MethodCall, key: string, fallback: boolean): boolean {
    const raw = `${call.argument(key)}`;
    if (raw === 'null' || raw === 'undefined' || raw.length === 0) {
      return fallback;
    }
    return raw === 'true';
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
    payload.isPlaying = this.parseBool(call, 'isPlaying', false);
    payload.isFavorite = this.parseBool(call, 'isFavorite', false);
    payload.playMode = this.parseText(call, 'playMode', 'listLoop');
    payload.lyric = this.parseText(call, 'lyric', '');
    payload.reason = this.parseText(call, 'reason', 'state');
    this.ensureMediaSession().sync(payload)
      .then(() => result.success(null))
      .catch(() => result.success(null));
  }

  private cleanupHostResources(): void {
    if (this.cleanedUp) {
      return;
    }
    this.cleanedUp = true;
    this.unregisterVolumeListener();
    if (this.mediaSession !== null) {
      this.mediaSession.release().catch(() => {});
      this.mediaSession = null;
    }
  }

  onDestroy(): void {
    this.cleanupHostResources();
    this.platformChannel?.setMethodCallHandler(null);
    this.platformChannel = null;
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
            // Flutter renders WindChime's native liquid-glass toast overlay.
            result.success(null);
            break;
          case 'importSongs':
            this.importSongs(call, result);
            break;
          case 'openExternalUrl':
            this.openExternalUrl(call, result);
            break;
          case 'ensureDownloadDir':
            this.ensureDownloadDir(call, result);
            break;
          case 'moveToBackground':
            this.moveToBackground(result);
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

  private tryEnsureDir(dir: string): string {
    try {
      if (fs.accessSync(dir)) {
        return '';
      }
    } catch (_accessError) {
      // Directory does not exist yet.
    }
    try {
      fs.mkdirSync(dir, true);
      return '';
    } catch (error) {
      return `${error}`;
    }
  }

  private isReadableDir(dir: string): boolean {
    try {
      if (!fs.statSync(dir).isDirectory()) {
        return false;
      }
      fs.listFileSync(dir);
      return true;
    } catch (_error) {
      return false;
    }
  }

  private async copyUriToDest(uri: string, destPath: string): Promise<void> {
    let srcFile: fs.File | null = null;
    let dstFile: fs.File | null = null;
    try {
      srcFile = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      dstFile = fs.openSync(
        destPath,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC
      );
      await fs.copyFile(srcFile.fd, dstFile.fd);
    } finally {
      if (srcFile !== null) {
        try {
          fs.closeSync(srcFile);
        } catch (_e) {
          // Safe ignore
        }
      }
      if (dstFile !== null) {
        try {
          fs.closeSync(dstFile);
        } catch (_e) {
          // Safe ignore
        }
      }
    }
  }

  private extractSafeFileName(uri: string, fallbackIndex: number): string {
    let rawName = '';
    try {
      const fUri = new fileUri.FileUri(uri);
      rawName = fUri.name;
    } catch (_error) {
      const decoded = decodeURIComponent(uri);
      const slashIdx = decoded.lastIndexOf('/');
      rawName = slashIdx >= 0 ? decoded.substring(slashIdx + 1) : decoded;
    }
    const cleaned = rawName.replace(/[\\/:*?"<>|]/g, '_').trim();
    return cleaned.length > 0 ? cleaned : `imported_${Date.now()}_${fallbackIndex}`;
  }

  private resolveDestinationPath(baseDir: string, fileName: string, srcSize: number): DestinationTarget {
    const dotIdx = fileName.lastIndexOf('.');
    const stem = dotIdx > 0 ? fileName.substring(0, dotIdx) : fileName;
    const ext = dotIdx > 0 ? fileName.substring(dotIdx) : '';

    let candidate = `${baseDir}/${fileName}`;
    let suffix = 2;
    while (true) {
      try {
        const existing = fs.statSync(candidate);
        if (existing.isFile() && srcSize > 0 && existing.size === srcSize) {
          return { destPath: candidate, skipCopy: true };
        }
        candidate = `${baseDir}/${stem}_(${suffix})${ext}`;
        suffix++;
      } catch (_notExists) {
        return { destPath: candidate, skipCopy: false };
      }
    }
  }

  private getUriFileSize(uri: string): number {
    let srcFile: fs.File | null = null;
    try {
      srcFile = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      return fs.statSync(srcFile.fd).size;
    } catch (_error) {
      return 0;
    } finally {
      if (srcFile !== null) {
        try {
          fs.closeSync(srcFile);
        } catch (_e) {
          // Safe ignore
        }
      }
    }
  }

  private async importSongs(call: MethodCall, result: MethodResult): Promise<void> {
    try {
      const mode = this.parseText(call, 'mode', 'audio');
      let uris: string[] = [];
      if (mode === 'document') {
        const options = new picker.DocumentSelectOptions();
        options.maxSelectNumber = 100;
        options.fileSuffixFilters = DOCUMENT_AUDIO_FILTER;
        const docPicker = new picker.DocumentViewPicker(this.context);
        uris = await docPicker.select(options);
      } else {
        const options = new picker.AudioSelectOptions();
        options.maxSelectNumber = 500;
        const audioPicker = new picker.AudioViewPicker(this.context);
        uris = await audioPicker.select(options);
      }

      if (uris.length === 0) {
        result.success([]);
        return;
      }

      const externalDir = `${this.context.filesDir}/external_songs`;
      const dirErr = this.tryEnsureDir(externalDir);
      if (dirErr.length > 0) {
        result.error('IMPORT_FAILED', dirErr, null);
        return;
      }

      const copiedPaths: string[] = [];
      let lastCopyError = '';
      for (let i = 0; i < uris.length; i++) {
        const uri = uris[i];
        try {
          const safeName = this.extractSafeFileName(uri, i);
          const srcSize = this.getUriFileSize(uri);
          const target = this.resolveDestinationPath(externalDir, safeName, srcSize);
          if (!target.skipCopy) {
            await this.copyUriToDest(uri, target.destPath);
          }
          copiedPaths.push(target.destPath);
        } catch (error) {
          lastCopyError = `${error}`;
          console.error(`[WindChime] copy imported song failed (${uri}): ${error}`);
        }
      }
      if (copiedPaths.length === 0 && lastCopyError.length > 0) {
        result.error('IMPORT_FAILED', lastCopyError, null);
        return;
      }
      result.success(copiedPaths);
    } catch (error) {
      result.error('IMPORT_FAILED', `${error}`, null);
    }
  }

  private async openExternalUrl(call: MethodCall, result: MethodResult): Promise<void> {
    const url = this.parseText(call, 'url', '');
    const fallback = this.parseText(call, 'fallbackUrl', '');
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

  private async ensureDownloadDir(call: MethodCall, result: MethodResult): Promise<void> {
    const allowPicker = this.parseBool(call, 'allowPicker', true);
    const bundleName = this.context.abilityInfo.bundleName;
    const primaryUri = `file://docs/storage/Users/currentUser/Download/${bundleName}`;
    let primaryPath = '';
    try {
      primaryPath = new fileUri.FileUri(primaryUri).path;
    } catch (_error) {
      primaryPath = '';
    }

    const resolvePrimary = (): string => {
      if (primaryPath.length === 0) {
        return '';
      }
      if (this.isReadableDir(primaryPath)) {
        return primaryPath;
      }
      try {
        fs.mkdirSync(primaryPath, true);
        if (this.isReadableDir(primaryPath)) {
          return primaryPath;
        }
      } catch (_mkdirError) {
        // Needs user DOWNLOAD grant below.
      }
      return '';
    };

    const existing = resolvePrimary();
    if (existing.length > 0) {
      result.success(existing);
      return;
    }

    const isExplicitRetry = call.argument('allowPicker') !== undefined && allowPicker;
    const shouldPrompt = allowPicker && (isExplicitRetry || !this.startupDownloadPrompted);
    if (shouldPrompt) {
      this.startupDownloadPrompted = true;
      try {
        const saveOptions = new picker.DocumentSaveOptions();
        saveOptions.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
        const docPicker = new picker.DocumentViewPicker(this.context);
        const grantedUris = await docPicker.save(saveOptions);
        if (grantedUris.length > 0) {
          try {
            let grantedPath = new fileUri.FileUri(grantedUris[0]).path;
            try {
              if (!fs.statSync(grantedPath).isDirectory()) {
                const slashIdx = grantedPath.lastIndexOf('/');
                if (slashIdx > 0) {
                  grantedPath = grantedPath.substring(0, slashIdx);
                }
              }
            } catch (_statErr) {
              // Ignore and check primaryPath next.
            }
            if (this.isReadableDir(grantedPath)) {
              result.success(grantedPath);
              return;
            }
          } catch (uriErr) {
            console.error(`[WindChime] resolve granted download uri failed: ${uriErr}`);
          }
        }
      } catch (pickerError) {
        console.error(`[WindChime] download picker failed: ${pickerError}`);
      }
      const granted = resolvePrimary();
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

  private moveToBackground(result: MethodResult): void {
    this.context.moveAbilityToBackground()
      .then(() => result.success(null))
      .catch((error: BusinessError) => {
        console.error(`[WindChime] moveAbilityToBackground failed: ${error.code} ${error.message}`);
        result.success(null);
      });
  }

  private exitApp(result: MethodResult): void {
    try {
      this.cleanupHostResources();
      result.success(null);
      this.context.terminateSelf().catch(() => {});
    } catch (error) {
      result.error('EXIT_FAILED', `${error}`, null);
    }
  }

  private readMediaVolume(): VolumeSnapshot {
    const vm = audio.getAudioManager().getVolumeManager();
    const min = vm.getMinVolumeByStream(audio.StreamUsage.STREAM_USAGE_MUSIC);
    const max = Math.max(min + 1, vm.getMaxVolumeByStream(audio.StreamUsage.STREAM_USAGE_MUSIC));
    const current = Math.min(
      Math.max(vm.getVolumeByStream(audio.StreamUsage.STREAM_USAGE_MUSIC), min),
      max
    );
    return { min: min, current: current, max: max, stepUnit: 1 };
  }

  private unregisterVolumeListener(): void {
    if (this.streamVolumeListener !== null) {
      try {
        const vm = audio.getAudioManager().getVolumeManager();
        vm.off('streamVolumeChange', this.streamVolumeListener);
      } catch (_error) {
        // Safe ignore
      }
      this.streamVolumeListener = null;
    }
  }

  private getSystemVolume(result: MethodResult): void {
    try {
      result.success(this.readMediaVolume());
    } catch (error) {
      result.error('VOLUME_FAILED', `${error}`, null);
    }
  }

  private setSystemVolume(call: MethodCall, result: MethodResult): void {
    try {
      const snap = this.readMediaVolume();
      const rawLevel = this.parseNumber(call, 'level', snap.current);
      const target = Math.min(Math.max(Math.round(rawLevel), snap.min), snap.max);
      // Record timestamp before updating AVVolumePanel so OS echoes do not fight dragging.
      this.lastAppVolumeSetMs = Date.now();
      AppStorage.setOrCreate('systemVolumeLevel', target);
      AppStorage.setOrCreate('volumePanelVisible', true);
      // Return target immediately — never read back the stale OS volume and overwrite AppStorage.
      result.success({ min: snap.min, current: target, max: snap.max, stepUnit: 1 });
    } catch (error) {
      result.error('VOLUME_FAILED', `${error}`, null);
    }
  }

  private setHardwareVolumeObservation(call: MethodCall, result: MethodResult): void {
    try {
      const enabled = this.parseBool(call, 'enabled', false);
      const vm = audio.getAudioManager().getVolumeManager();
      if (enabled) {
        if (this.streamVolumeListener === null) {
          this.streamVolumeListener = (event: audio.StreamVolumeEvent) => {
            if (event.streamUsage !== audio.StreamUsage.STREAM_USAGE_MUSIC) {
              return;
            }
            if (Date.now() - this.lastAppVolumeSetMs < VOLUME_SELF_ECHO_SUPPRESS_MS) {
              return;
            }
            try {
              const snap = this.readMediaVolume();
              AppStorage.setOrCreate('systemVolumeLevel', snap.current);
              this.platformChannel?.invokeMethod('onHardwareVolumeChanged', snap);
            } catch (_readError) {
              // Safe ignore
            }
          };
          vm.on('streamVolumeChange', audio.StreamUsage.STREAM_USAGE_MUSIC, this.streamVolumeListener);
        }
      } else {
        this.unregisterVolumeListener();
      }
      result.success(this.readMediaVolume());
    } catch (error) {
      result.error('VOLUME_FAILED', `${error}`, null);
    }
  }

  private async pickAvatar(result: MethodResult): Promise<void> {
    try {
      const options = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = 1;
      const photoPicker = new photoAccessHelper.PhotoViewPicker();
      const selectResult = await photoPicker.select(options);
      const uris = selectResult.photoUris;
      if (uris.length === 0) {
        result.success('');
        return;
      }
      // Stage into cacheDir so cancelling the crop modal never overwrites the existing avatar.
      this.tryEnsureDir(this.context.cacheDir);
      const stagedPath = `${this.context.cacheDir}/avatar_crop_src_${Date.now()}.img`;
      await this.copyUriToDest(uris[0], stagedPath);
      result.success(stagedPath);
    } catch (error) {
      result.error('AVATAR_FAILED', `${error}`, null);
    }
  }

  private setVolumePanelVisible(call: MethodCall, result: MethodResult): void {
    const visible = this.parseBool(call, 'visible', false);
    if (visible) {
      try {
        const snap = this.readMediaVolume();
        // Seed real OS volume BEFORE mounting AVVolumePanel to avoid zero-mute flash.
        AppStorage.setOrCreate('systemVolumeLevel', snap.current);
      } catch (_error) {
        // Safe ignore
      }
    }
    AppStorage.setOrCreate('volumePanelVisible', visible);
    result.success(null);
  }

  private vibrate(call: MethodCall, result: MethodResult): void {
    try {
      const durationMs = Math.round(
        Math.min(Math.max(this.parseNumber(call, 'durationMs', 16), 5), 60)
      );
      const intensity = Math.round(
        Math.min(Math.max(this.parseNumber(call, 'intensity', 75), 1), 100)
      );
      try {
        const builder = new vibrator.VibratorPatternBuilder();
        builder.addContinuousEvent(0, durationMs, { intensity: intensity, frequency: 55 });
        vibrator.startVibration(
          { type: 'pattern', pattern: builder.build() },
          { usage: 'touch' }
        ).then(() => result.success(null)).catch((_patternErr: BusinessError) => {
          vibrator.startVibration(
            { type: 'time', duration: durationMs },
            { usage: 'touch' }
          ).then(() => result.success(null)).catch((error: BusinessError) => {
            console.error(`[WindChime] vibrate failed: ${error.code} ${error.message}`);
            result.success(null);
          });
        });
      } catch (_builderError) {
        vibrator.startVibration(
          { type: 'time', duration: durationMs },
          { usage: 'touch' }
        ).then(() => result.success(null)).catch((error: BusinessError) => {
          console.error(`[WindChime] vibrate failed: ${error.code} ${error.message}`);
          result.success(null);
        });
      }
    } catch (error) {
      console.error(`[WindChime] vibrate exception: ${error}`);
      result.success(null);
    }
  }
}
