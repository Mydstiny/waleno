/**
 * ActionSheet.ets — 通用底部操作面板
 *
 * 对齐 RemoteDesktop bindSheet 模式:
 *   - 绑定到触发控件 (非页面根)
 *   - `${$this.showXxx}` 双向绑定
 *   - SheetType.BOTTOM + FIT_CONTENT
 *
 * 用法:
 *   Button(this.tr('删除'))
 *     .bindSheet($$this.showDelete, this.deleteSheet(), {
 *       height: SheetSize.FIT_CONTENT,
 *       preferType: SheetType.BOTTOM,
 *       dragBar: false,
 *       backgroundColor: Color.Transparent,
 *       blurStyle: BlurStyle.NONE,
 *       showClose: false,
 *       maskColor: 'rgba(0,0,0,0.4)',
 *       onDisappear: () => { this.showDelete = false; },
 *     })
 */
import { WpButtonKind } from '../common/DesignTokens';
import { AppTheme, Palette, paletteFor } from '../common/Theme';
import { translateAppText } from '../common/AppI18n';
import { WpButton } from './WpButton';

@Component
export struct ActionSheet {
  @StorageLink('appLanguage') appLanguage: string = 'zh';
  @StorageProp('currentTheme') currentTheme: string = 'light';
  @StorageProp('accentColor') accentColor: string = '#007DFF';
  private tr(text: string): string {
    return translateAppText(text, this.appLanguage);
  }
  private pal(): Palette {
    return paletteFor(this.currentTheme, this.accentColor);
  }

  @Prop title: string = '';
  @Prop message: string = '';
  @Prop confirmLabel: string = '确认';
  @Prop cancelLabel: string = '取消';
  @Prop confirmDanger: boolean = false; // 确认按钮是否红色
  onConfirm?: () => void;
  onCancel?: () => void;

  build() {
    Column() {
      // 拖拽指示条
      Row()
        .width(36)
        .height(4)
        .borderRadius(2)
        .backgroundColor(this.pal().divider)
        .margin({ top: AppTheme.spacing.sm, bottom: AppTheme.spacing.md })

      // 标题
      if (this.title.length > 0) {
        Text(this.tr(this.title))
          .fontSize(AppTheme.fontSize.bodyLarge)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.pal().text)
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ bottom: AppTheme.spacing.xs })
      }

      // 描述
      if (this.message.length > 0) {
        Text(this.tr(this.message))
          .fontSize(AppTheme.fontSize.body)
          .fontColor(this.pal().text2)
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ bottom: AppTheme.spacing.lg })
      }

      // 确认与取消
      Column({ space: AppTheme.spacing.sm }) {
        WpButton({
          label: this.confirmLabel,
          kind: this.confirmDanger ? WpButtonKind.Danger : WpButtonKind.Primary,
          buttonHeight: AppTheme.btnLg,
          onPress: (): void => {
            if (this.onConfirm) {
              this.onConfirm();
            }
          },
        })
        WpButton({
          label: this.cancelLabel,
          kind: WpButtonKind.Secondary,
          buttonHeight: AppTheme.btnLg,
          onPress: (): void => {
            if (this.onCancel) {
              this.onCancel();
            }
          },
        })
      }
      .width('100%')
    }
    .width('100%')
    .padding({
      left: AppTheme.spacing.lg,
      right: AppTheme.spacing.lg,
      bottom: AppTheme.spacing.xl,
    })
    .backgroundColor(this.pal().floatBg)
    .borderRadius({ topLeft: AppTheme.radius.xxl, topRight: AppTheme.radius.xxl })
  }
}
