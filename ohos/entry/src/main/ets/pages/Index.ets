import common from '@ohos.app.ability.common';
import { FlutterPage } from '@ohos/flutter_ohos';
import { AVVolumePanel } from '@kit.AudioKit';

let storage = LocalStorage.getShared();
const EVENT_BACK_PRESS = 'EVENT_BACK_PRESS';

@Entry(storage)
@Component
struct Index {
  @LocalStorageLink('viewId') viewId: string = '';
  @StorageLink('volumePanelVisible') volumePanelVisible: boolean = false;
  @StorageLink('systemVolumeLevel') systemVolumeLevel: number = 0;

  build() {
    Stack() {
      // Keep an off-screen AVVolumePanel mounted BELOW the Flutter view while the app's
      // own volume capsule is open. It never intercepts touches, yet owns the system volume
      // HUD so the OS popup does not obscure the liquid-glass capsule.
      if (this.volumePanelVisible) {
        AVVolumePanel({
          volumeLevel: this.systemVolumeLevel,
          volumeParameter: { position: { x: -1, y: -1 } }
        })
      }

      FlutterPage({ viewId: this.viewId })
    }
    .width('100%')
    .height('100%')
  }

  onBackPress(): boolean {
    const hostContext = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    hostContext?.eventHub.emit(EVENT_BACK_PRESS);
    return true;
  }
}
