/** ProxyAppContext.ets — application-scoped context for app-local proxy state. */

let cachedProxyContext: Context | null = null;

/** EntryAbility 初始化后，所有代理存储和缓存路径共用同一个应用 Context。 */
export function initializeProxyContext(context: Context): void {
  try {
    cachedProxyContext = context.getApplicationContext();
  } catch (_error) {
    cachedProxyContext = context;
  }
}

/** 页面服务单独被调用时仍提供安全回退；正常入口由 EntryAbility 先初始化。 */
export function getProxyContext(): Context {
  if (cachedProxyContext === null) {
    cachedProxyContext = getContext();
  }
  return cachedProxyContext;
}
