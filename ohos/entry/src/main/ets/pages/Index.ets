import common from '@ohos.app.ability.common';
import { FlutterPage } from '@ohos/flutter_ohos';
import { AVVolumePanel } from '@kit.AudioKit';

let storage = LocalStorage.getShared()
const EVENT_BACK_PRESS = 'EVENT_BACK_PRESS'

@Entry(storage)
@Component
struct Index {
  private context = getContext(this) as common.UIAbilityContext
  @LocalStorageLink('viewId') viewId: string = "";
  @StorageLink('volumePanelVisible') volumePanelVisible: boolean = false;
  @StorageLink('systemVolumeLevel') systemVolumeLevel: number = 0;

  build() {
    Stack() {
      FlutterPage({ viewId: this.viewId })

      // Same trick as LinMusic `web_ui.ets:478-489`: keep an off-screen
      // AVVolumePanel mounted while the app's own volume capsule is open so the
      // system volume panel does not pop up over it.
      if (this.volumePanelVisible) {
        AVVolumePanel({
          volumeLevel: this.systemVolumeLevel,
          volumeParameter: { position: { x: -1, y: -1 } }
        })
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
  }

  onBackPress(): boolean {
    this.context.eventHub.emit(EVENT_BACK_PRESS)
    return true
  }
}
