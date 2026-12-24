/**
 * ContentDigestPlatform.ets — cryptoFramework 摘要适配（平台层，薄封装）
 *
 * 只负责把 ContentDigest 接口接到 cryptoFramework.Md（updateSync/digestSync，API 12+）。
 * 分块、范围与校验逻辑都在 ContentDigest.ets 中，可在 Node 中测试；本文件不含业务判断。
 *
 * ArkTS strict mode: 禁止 any
 */
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { ContentDigest, ContentDigestFactory } from './ContentDigest';

/** cryptoFramework SHA-256 实例；每个实例只能 digest 一次。 */
export class CryptoFrameworkSha256 implements ContentDigest {
  private readonly md: cryptoFramework.Md = cryptoFramework.createMd('SHA256');

  update(bytes: Uint8Array): void {
    if (bytes.length === 0) {
      return;
    }
    this.md.updateSync({ data: bytes });
  }

  digest(): Uint8Array {
    const blob: cryptoFramework.DataBlob = this.md.digestSync();
    return blob.data;
  }
}

/** cryptoFramework SHA-256 工厂，供 MpkgFileIo / 媒体物化选择平台实现。 */
export class CryptoFrameworkSha256Factory implements ContentDigestFactory {
  create(): ContentDigest {
    return new CryptoFrameworkSha256();
  }
}
