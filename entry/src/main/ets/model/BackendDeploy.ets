/**
 * BackendDeploy.ets — 自建后端的部署提示词、接口信息解析与校验（纯文本，不访问网络，不涉及服务器登录信息）。
 */
export const OPEN_SOURCE_URL: string = 'https://github.com/Mydstiny/waleno';
export const BACKEND_PACKAGE_NAME: string = 'waleno-backend.tar.gz';
/** 模拟器默认地址；等于它说明用户还没有配置过后端。 */
export const DEFAULT_BACKEND_URL: string = 'http://10.0.2.2:8000';
const MAX_REPLY_CHARS: number = 20000;

export interface BackendReply {
  url: string;
  token: string;
}

export function isBackendConfigured(url: string): boolean {
  const value: string = url.trim().replace(/\/+$/, '');
  return value.length > 0 && value !== DEFAULT_BACKEND_URL;
}

export function isPrivateHost(host: string): boolean {
  return /^(localhost|127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|169\.254\.|\[?::1\]?$)/i.test(host);
}

/** 交给用户自己的 AI 助手的完整提示词。应用不收集服务器地址、用户名或密钥，由 AI 直接向用户询问。 */
export function buildDeployPrompt(): string {
  return [
    '请通过 SSH 帮我在自己的境外服务器上部署 Waleno 后端，全程用中文说明进度，每一步完成后告诉我结果。',
    '',
    '【先问我】',
    '开始前向我询问服务器的公网 IP 或域名、SSH 端口和用户名。我没有服务器时，先告诉我需要什么配置（Ubuntu 24.04，1 核 1 GB 内存以上，20 GB 空闲磁盘，香港、日本、新加坡或美国等地区），等我准备好再继续。',
    '',
    '【登录】',
    '检查这台电脑是否已能免密登录。不能的话，在本机生成一把专用的 ed25519 密钥（不要覆盖已有密钥），把一条可以直接粘贴执行的添加公钥命令发给我，等我在服务器上执行并回复后再继续。私钥只留在本机，不要向我索要服务器密码。',
    '',
    '【源码】',
    `优先使用我提供的部署包 ${BACKEND_PACKAGE_NAME}；没有时从 ${OPEN_SOURCE_URL} 的 backend 目录获取。先读其中的 deploy/AGENT.md，按里面的步骤执行。`,
    '',
    '【必须遵守】',
    '1. 动手前先只读查看系统、端口和已有服务，不停止、不修改我原有的服务和网站。',
    '2. 后端只监听 127.0.0.1，对外只通过 HTTPS，并保留访问令牌校验。',
    '3. 不要向我索要 Steam 密码或验证码。Steam 登录只用二维码，由我在自己的终端里运行命令并用手机扫码。',
    '4. 需要我在云服务商控制台放行 80 和 443 端口时，告诉我具体点哪里，等我确认。',
    '5. 不要把访问令牌写进日志、文件或公开位置。',
    '',
    '【完成标准】',
    '从服务器以外的网络访问 https://服务器地址/api/v1/health 返回 200，不带令牌访问 /api/v1/config 返回 401，并且 Steam 扫码登录显示完成。',
    '',
    '最后单独发给我下面两行（把等号后面换成真实内容），我会填进 App：',
    'WALENO_BACKEND_URL=https://服务器地址',
    'WALENO_ACCESS_TOKEN=访问令牌',
  ].join('\n');
}

/** 从 AI 的回复里找出接口地址和令牌；允许整段粘贴，取最后一次出现的值。 */
export function parseBackendReply(text: string): BackendReply {
  const source: string = text.substring(0, MAX_REPLY_CHARS);
  const last = (pattern: RegExp): string => {
    let found: string = '';
    for (const hit of source.matchAll(pattern)) { found = hit[1]; }
    return found;
  };
  return {
    url: last(/WALENO_BACKEND_URL\s*[=:：]\s*[`"']?(https?:\/\/[^\s`"'<>，。、；,;)）]+)/gi).replace(/\/+$/, ''),
    token: last(/WALENO_ACCESS_TOKEN\s*[=:：]\s*[`"']?([A-Za-z0-9._~+/=-]{24,256})/gi),
  };
}

/** 接口地址的问题；有效时为空串。公网必须用 https，否则令牌会明文经过网络。 */
export function backendUrlProblem(url: string): string {
  const match: RegExpMatchArray | null = url.trim().match(/^(https?):\/\/(\[[0-9a-f:]+\]|[A-Za-z0-9.-]+)(?::(\d{1,5}))?(\/[A-Za-z0-9._~/-]*)?$/i);
  if (match === null) { return '接口地址应类似 https://你的服务器'; }
  if (match[3] !== undefined && Number(match[3]) > 65535) { return '接口地址的端口无效'; }
  return match[1].toLowerCase() === 'http' && !isPrivateHost(match[2]) ? '公网接口必须使用 https://，否则令牌会被看到' : '';
}

export function accessTokenProblem(token: string): string {
  return /^[A-Za-z0-9._~+/=-]{24,256}$/.test(token.trim()) ? '' : '访问令牌不完整，请重新复制';
}
