import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import MethodChannel, {
  MethodResult
} from '@ohos/flutter_ohos/src/main/ets/plugin/common/MethodChannel';
import MethodCall from '@ohos/flutter_ohos/src/main/ets/plugin/common/MethodCall';
import picker from '@ohos.file.picker';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import promptAction from '@ohos.promptAction';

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
    const rawTarget = `${call.argument('target')}`;
    const target = rawTarget === 'external' ? 'external' : 'download';
    const destDir = target === 'external'
      ? `${this.context.filesDir}/external`
      : `${this.context.filesDir}/download`;
    try {
      const mkdirError = this.tryEnsureDir(destDir);
      if (mkdirError.length > 0) {
        result.error('IMPORT_FAILED', mkdirError, null);
        return;
      }
      const options = new picker.AudioSelectOptions();
      options.maxSelectNumber = 100;
      const audioPicker = new picker.AudioViewPicker(this.context);
      const uris = await audioPicker.select(options);
      let success = 0;
      for (const uri of uris) {
        try {
          const srcPath = new fileUri.FileUri(uri).path;
          const slash = srcPath.lastIndexOf('/');
          const name = slash >= 0 ? srcPath.substring(slash + 1) : srcPath;
          if (name.length === 0) {
            continue;
          }
          await fs.copyFile(srcPath, `${destDir}/${name}`);
          success++;
        } catch (error) {
          console.error(`[WindChime] import failed: ${error}`);
        }
      }
      result.success(success);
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

  private async ensureDownloadDir(result: MethodResult): Promise<void> {
    // Public Download is read-only for apps on this HarmonyOS build, so fall back to
    // the app sandbox `download` folder when it cannot be created.
    const candidates: string[] = [
      new fileUri.FileUri('file://docs/storage/Users/currentUser/Download/com.nekofox.windchime').path,
      '/storage/media/100/local/files/Docs/Download/com.nekofox.windchime'
    ];
    for (const path of candidates) {
      try {
        await fs.mkdir(path);
      } catch (mkdirError) {
        // Ignore: fall through to stat check (folder may already exist).
      }
      try {
        if (fs.statSync(path).isDirectory()) {
          result.success(path);
          return;
        }
      } catch (statError) {
        // Continue to next candidate.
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

  private getSystemVolume(result: MethodResult): void {
    result.success({ min: 0, current: 12, max: 15, stepUnit: 1 });
  }

  private setSystemVolume(call: MethodCall, result: MethodResult): void {
    result.success({ min: 0, current: 12, max: 15, stepUnit: 1 });
  }

  private setHardwareVolumeObservation(call: MethodCall, result: MethodResult): void {
    result.success({ min: 0, current: 12, max: 15, stepUnit: 1 });
  }
}