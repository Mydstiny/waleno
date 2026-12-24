export const startClashRs: (optionsJson: string) => { ok: boolean, code: string, message: string };
export const stopClashRs: () => { ok: boolean, code: string, message: string };
export const getClashRsStatus: () => { ok: boolean, code: string, message: string };
export const testClashRsConfig: (configPath: string) => { ok: boolean, code: string, message: string };
export const test: () => number;
