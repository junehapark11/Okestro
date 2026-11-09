// 통합 결과서(evidence-images.mjs)는 .mjs 쪽을 사용합니다. 로직 변경 시 .mjs와 맞춰 주세요.
import {
  copyFileSync,
  readdirSync,
  statSync,
} from 'node:fs';
import {
  basename,
  join,
} from 'node:path';

import {
  isRunReportFolderEntry,
  runStampFromReportFolder,
} from '../report-names';

const IMAGE_UPLOAD_TC = /^(INT-CON-004|INT-CON-010)(?=[-_.]|$)/i;
const IMAGE_EXT = /\.(png|jpe?g)$/i;
const TC_IN_NAME = /^(INT[-_][A-Z0-9]+[-_]\d+)(?=[-_.]|$)/i;

function normalizeTcId(tcId: string) {
  return tcId.trim().toUpperCase().replace(/_/g, '-');
}

export function isImageUploadEvidenceFileName(fileName: string) {
  const base = basename(fileName);

  if (!IMAGE_EXT.test(base) || base.startsWith('.')) {
    return false;
  }

  const match = base.replace(IMAGE_EXT, '').match(TC_IN_NAME);

  return match
    ? IMAGE_UPLOAD_TC.test(normalizeTcId(match[1]))
    : false;
}

function dirHasImageUploadEvidence(dir: string) {
  try {
    return readdirSync(dir).some(isImageUploadEvidenceFileName);
  } catch {
    return false;
  }
}

/** 01_preconditions 아래 이미지 업로드(INT-CON-004·010) 캡처가 있는 run 폴더 중 stamp 최신 */
export function latestImageUploadRunDir(
  scenarioDir: string,
): string | null {
  let entries: string[] = [];

  try {
    entries = readdirSync(scenarioDir);
  } catch {
    return null;
  }

  let bestDir: string | null = null;
  let bestStamp = '';

  for (const name of entries) {
    if (!isRunReportFolderEntry(name)) {
      continue;
    }

    const dir = join(scenarioDir, name);

    try {
      if (
        !statSync(dir).isDirectory()
        || !dirHasImageUploadEvidence(dir)
      ) {
        continue;
      }
    } catch {
      continue;
    }

    const stamp = runStampFromReportFolder(name);

    if (stamp > bestStamp) {
      bestStamp = stamp;
      bestDir = dir;
    }
  }

  return bestDir;
}

/** preconditions 병합 run 폴더에 업로드 TC 증적 png를 복사 (통합 결과서·run 폴더 일치) */
export function copyImageUploadEvidenceToRunDir(
  scenarioDir: string,
  runDir: string,
): number {
  if (!runDir) {
    return 0;
  }

  const sourceDir = latestImageUploadRunDir(scenarioDir);

  if (!sourceDir || sourceDir === runDir) {
    return 0;
  }

  let copied = 0;

  for (const file of readdirSync(sourceDir)) {
    if (!isImageUploadEvidenceFileName(file)) {
      continue;
    }

    copyFileSync(
      join(sourceDir, file),
      join(runDir, file),
    );
    copied += 1;
  }

  return copied;
}
