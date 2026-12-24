/**
 * 紧密 RGBA_8888 → NV12（BT.601 limited range），与原生 frame_sequence_exporter 的 RgbaToNv12 系数一致。
 * NV12 每像素 1.5 字节，让 60 帧满屏序列落在 256 MiB 临时上限内。
 */
export function rgbaToNv12(rgba: Uint8Array, width: number, height: number): Uint8Array {
  if (!Number.isInteger(width) || !Number.isInteger(height) || width < 2 || height < 2 ||
      width % 2 !== 0 || height % 2 !== 0 || rgba.length !== width * height * 4) {
    throw new Error('RGBA 帧尺寸无效');
  }
  const ySize: number = width * height;
  const out: Uint8Array = new Uint8Array(ySize + ySize / 2);
  for (let i: number = 0, p: number = 0; i < ySize; i++, p += 4) {
    const y: number = ((66 * rgba[p] + 129 * rgba[p + 1] + 25 * rgba[p + 2] + 128) >> 8) + 16;
    out[i] = y < 0 ? 0 : (y > 255 ? 255 : y);
  }
  let uv: number = ySize;
  const stride: number = width * 4;
  for (let row: number = 0; row < height; row += 2) {
    for (let col: number = 0; col < width; col += 2) {
      let sumU: number = 0;
      let sumV: number = 0;
      for (let dy: number = 0; dy < 2; dy++) {
        for (let dx: number = 0; dx < 2; dx++) {
          const p: number = (row + dy) * stride + (col + dx) * 4;
          const r: number = rgba[p];
          const g: number = rgba[p + 1];
          const b: number = rgba[p + 2];
          sumU += ((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128;
          sumV += ((112 * r - 94 * g - 18 * b + 128) >> 8) + 128;
        }
      }
      const u: number = sumU >> 2;
      const v: number = sumV >> 2;
      out[uv++] = u < 0 ? 0 : (u > 255 ? 255 : u);
      out[uv++] = v < 0 ? 0 : (v > 255 ? 255 : v);
    }
  }
  return out;
}
