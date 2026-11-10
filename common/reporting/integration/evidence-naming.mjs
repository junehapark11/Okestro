import {
  basename,
} from 'node:path';

/** 증적 파일명·스크린샷 저장 시 TC ID 접두 규칙 */
export const TC_IN_NAME = /^(INT[-_][A-Z0-9]+[-_]\d+)(?=[-_.]|$)/i;

export const IMAGE_EXT = /\.(png|jpe?g)$/i;

export function normalizeTcId(tcId) {
  return String(tcId ?? '').trim().toUpperCase().replace(/_/g, '-');
}

export function tcIdFromFileName(fileName) {
  const match = basename(fileName).match(TC_IN_NAME);

  return match ? normalizeTcId(match[1]) : '';
}
