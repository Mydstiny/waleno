/** 多个正式Ability共用前后台状态，避免收件窗口退后台覆盖已回前台的主窗口。 */
const foregroundAbilities: Set<Object> = new Set<Object>();

export function setAbilityForeground(owner: Object, foreground: boolean): void {
  if (foreground) { foregroundAbilities.add(owner); } else { foregroundAbilities.delete(owner); }
  AppStorage.setOrCreate<boolean>('appInBackground', foregroundAbilities.size === 0);
}
