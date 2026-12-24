/**
 * AppContext.ets — 所有本地壁纸链路共用的 UIAbility 应用 Context。
 *
 * 页面、bindSheet 和三级预览页可能提供不同的组件 Context；文件目录与
 * RDB 必须固定到同一应用 Context，否则保存、查询和系统壁纸校验会出现
 * 跨页面/跨进程的路径或数据库分叉。
 */

let cachedApplicationContext: Context | null = null;

/** EntryAbility 创建时初始化；只保存应用 Context，不保存页面或用户数据。 */
export function initializeAppContext(context: Context): void {
  try {
    cachedApplicationContext = context.getApplicationContext();
  } catch (_error) {
    cachedApplicationContext = context;
  }
}

/** 服务被单独调用时提供安全回退；正常入口会在页面创建前完成初始化。 */
export function getAppContext(): Context {
  if (cachedApplicationContext === null) {
    const currentContext: Context = getContext();
    try {
      cachedApplicationContext = currentContext.getApplicationContext();
    } catch (_error) {
      cachedApplicationContext = currentContext;
    }
  }
  return cachedApplicationContext;
}
