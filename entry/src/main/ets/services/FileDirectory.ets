/**
 * FileDirectory.ets — 递归创建目录的统一入口。
 *
 * fileIo.mkdirSync(path, true) 在目标已存在时同样抛 13900015，并不是“已存在即成功”。
 * 把它和后续步骤放进同一个 try，第一次之后的调用就会被当成失败或跳过后续步骤。
 */
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';

const FILE_EXISTS_CODE: number = 13900015;

/** 确保目录可用：已存在的目录视为成功；同名文件或其它错误继续抛出。 */
export function ensureDirectory(path: string): void {
  try {
    fileIo.mkdirSync(path, true);
  } catch (error) {
    if ((error as BusinessError).code !== FILE_EXISTS_CODE || !fileIo.statSync(path).isDirectory()) {
      throw error as Error;
    }
  }
}
