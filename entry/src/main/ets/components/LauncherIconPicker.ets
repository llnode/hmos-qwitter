import { accentForeground, DEFAULT_ACCENT } from '../data/AppearancePreferences';
import { bundleManager, common } from '@kit.AbilityKit';
import {
  LAUNCHER_ICON_GROUPS,
  LAUNCHER_ICON_STORAGE_KEY,
  LauncherIconChoice,
  LauncherIconGroup,
  readLauncherIcon,
  saveLauncherIconPreference
} from '../data/LauncherIconChoices';
import { ui } from '../i18n/LanguageSettings';
import { INK, MUTED } from './PostCard';

@Component
export struct LauncherIconPicker {
  @StorageProp('qyxAccent') private accent: string = DEFAULT_ACCENT;
  @StorageProp(LAUNCHER_ICON_STORAGE_KEY) @Watch('onSyncedLauncherIcon') private syncedIcon: string = '';
  @Prop locale: string = 'zh-Hans';
  @State private selected: string = '';
  @State private ready: boolean = false;
  @State private busy: boolean = false;
  @State private failed: boolean = false;

  aboutToAppear(): void {
    this.readSelection();
  }

  private onSyncedLauncherIcon(): void {
    if (this.ready && !this.busy && this.selected !== this.syncedIcon) {
      this.selected = this.syncedIcon;
    }
  }

  private async readSelection(): Promise<void> {
    this.failed = false;
    try {
      this.selected = await readLauncherIcon();
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveLauncherIconPreference(context, this.selected, false);
      this.ready = true;
    } catch (_) {
      this.ready = false;
      this.failed = true;
    }
  }

  private async select(id: string): Promise<void> {
    if (!this.ready || this.busy || this.selected === id) return;
    this.busy = true;
    this.failed = false;
    try {
      await bundleManager.setAlternateIcon(id);
      this.selected = id;
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveLauncherIconPreference(context, id);
    } catch (_) {
      this.failed = true;
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 14 }) {
      Text(ui('应用图标', this.locale)).fontSize(16).fontColor(INK)
      ForEach(LAUNCHER_ICON_GROUPS, (group: LauncherIconGroup) => {
        Column({ space: 8 }) {
          Text(ui(group.title, this.locale))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(MUTED)
          GridRow({ columns: { xs: 3, sm: 4, md: 5, lg: 6 }, gutter: 8 }) {
            ForEach(group.icons, (choice: LauncherIconChoice) => {
              GridCol() {
                Button({ type: ButtonType.Normal }) {
                  Column({ space: 6 }) {
                    Stack({ alignContent: Alignment.BottomEnd }) {
                      Image(choice.image)
                        .width(54)
                        .height(54)
                        .borderRadius(12)
                        .clip(true)
                        .draggable(false)
                        .accessibilityLevel('no')
                      if (this.ready && this.selected === choice.id) {
                        Stack({ alignContent: Alignment.Center }) {
                          SymbolGlyph($r('sys.symbol.checkmark')).fontSize(12).fontColor([accentForeground(this.accent)])
                        }
                        .width(19).height(19).backgroundColor(this.accent).borderRadius(10)
                        .accessibilityLevel('no')
                      }
                    }.width(54).height(54)
                    Text(ui(choice.title, this.locale)).fontSize(12).fontColor(INK).maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }.width('100%')
                }.width('100%').constraintSize({ minHeight: 88 }).padding(5)
                  .borderRadius(12)
                  .backgroundColor(Color.Transparent).enabled(this.ready && !this.busy)
                  .accessibilityText(ui(choice.title, this.locale))
                  .accessibilitySelected(this.ready && this.selected === choice.id)
                  .onClick(() => this.select(choice.id))
              }
            }, (choice: LauncherIconChoice) => choice.id)
          }.width('100%')
        }.width('100%').alignItems(HorizontalAlign.Start)
      }, (group: LauncherIconGroup) => group.id)
      if (this.failed) {
        Text(ui('暂时无法更换应用图标', this.locale)).fontSize(13).fontColor(MUTED)
        if (!this.ready) {
          Button(ui('重试', this.locale)).buttonStyle(ButtonStyleMode.TEXTUAL)
            .onClick(() => this.readSelection())
        }
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
