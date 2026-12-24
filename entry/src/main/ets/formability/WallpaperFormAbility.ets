/**
 * WallpaperFormAbility.ets — 桌面动态卡片的数据提供方。
 */
import { formBindingData, FormExtensionAbility, formInfo } from '@kit.FormKit';
import { Want } from '@kit.AbilityKit';
import { motionCardData, rememberMotionCard } from '../services/MotionCardService';

export default class WallpaperFormAbility extends FormExtensionAbility {
  onAddForm(want: Want): formBindingData.FormBindingData {
    // 选择器里的预览是临时卡片，不参与之后的更新。
    if (want.parameters?.[formInfo.FormParam.TEMPORARY_KEY] !== true) {
      rememberMotionCard(this.context, String(want.parameters?.[formInfo.FormParam.IDENTITY_KEY] ?? ''), true);
    }
    return motionCardData(this.context);
  }

  onCastToNormalForm(formId: string): void { rememberMotionCard(this.context, formId, true); }

  onRemoveForm(formId: string): void { rememberMotionCard(this.context, formId, false); }
}
