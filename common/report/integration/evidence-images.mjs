// 선택한 run xlsx → 같은 run 폴더의 증적 이미지 수집 · TC ID 별 묶음 · 정렬
import {
  readdirSync,
  statSync,
} from 'node:fs';
import {
  basename,
  dirname,
  join,
} from 'node:path';

import {
  latestImageUploadRunDir,
} from '../contrabass-image-upload-evidence.mjs';
import {
  runReportFolderName,
  runStampFromReportFolder,
} from '../report-names.mjs';
import {
  networksMatch,
  normalizeTcId,
} from './run-sources.mjs';

const IMAGE_EXT = /\.(png|jpe?g)$/i;
const TC_IN_NAME = /^(INT[-_][A-Z0-9]+[-_]\d+)(?=[-_.]|$)/i;
// 마지막 결과 캡처 (…-success.png, …-delete-success.png, …-failure.png)
const FINAL_SHOT = /[-_](success|failure|fail)$/i;

export function tcIdFromImageName(fileName) {
  const match = basename(fileName).match(TC_IN_NAME);

  return match ? normalizeTcId(match[1]) : '';
}

export function isFinalShot(fileName) {
  return FINAL_SHOT.test(basename(fileName).replace(IMAGE_EXT, ''));
}

/**
 * 한 TC 이미지 순서: run(수행 시각) 순 → 같은 run 안에서는 파일 수정 시각(촬영 순서) 순,
 * 최종 결과 캡처(-success / -failure)는 맨 뒤. 같으면 파일명 순.
 */
export function compareEvidenceImages(a, b) {
  if (a.stamp !== b.stamp) {
    return a.stamp < b.stamp ? -1 : 1;
  }

  const fa = isFinalShot(a.name) ? 1 : 0;
  const fb = isFinalShot(b.name) ? 1 : 0;

  if (fa !== fb) {
    return fa - fb;
  }

  if (a.mtimeMs !== b.mtimeMs) {
    return a.mtimeMs - b.mtimeMs;
  }

  return a.name.localeCompare(b.name);
}

/**
 * 병합 run xlsx(<시나리오>-<망>-<stamp>.xlsx) 옆의 run 폴더.
 * stamp만 맞추면 같은 시각의 다른 망(외부망·운영망) 폴더까지 합쳐져 이미지가 중복 집계되므로
 * xlsx에 기록된 망과 일치하는 폴더만 고릅니다.
 */
function runDirMatchesMergedXlsx(dirName, meta) {
  if (runStampFromReportFolder(dirName) !== meta.stamp) {
    return false;
  }

  const network = String(meta.network ?? '').trim();

  if (!network) {
    return true;
  }

  const expected = runReportFolderName(meta.stamp, network);

  if (dirName === expected) {
    return true;
  }

  // 예전 flat 폴더(<stamp>만) — 망 접미사 없을 때
  return dirName === meta.stamp;
}

function isContrabassPreconditionsCreateMeta(meta) {
  return meta.product === 'contrabass'
    && meta.flow === 'create'
    && meta.scenario === '01_preconditions';
}

function runDirsForImageEvidence(meta) {
  const dirs = runDirsForMergedXlsx(meta);

  if (!isContrabassPreconditionsCreateMeta(meta)) {
    return dirs;
  }

  const uploadDir = latestImageUploadRunDir(dirname(meta.absPath));

  if (uploadDir && !dirs.includes(uploadDir)) {
    dirs.push(uploadDir);
  }

  return dirs;
}

/** @param {{ absPath: string, stamp: string, network?: string }} meta */
export function runDirsForMergedXlsx(meta) {
  const scenarioDir = dirname(meta.absPath);
  let entries = [];

  try {
    entries = readdirSync(scenarioDir);
  } catch {
    return [];
  }

  return entries
    .filter(name => runDirMatchesMergedXlsx(name, meta))
    .map(name => join(scenarioDir, name))
    .filter(path => {
      try {
        return statSync(path).isDirectory();
      } catch {
        return false;
      }
    })
    .sort();
}

function listImagesInDir(dir, stamp) {
  let names = [];

  try {
    names = readdirSync(dir);
  } catch {
    return [];
  }

  const out = [];

  for (const name of names) {
    if (!IMAGE_EXT.test(name) || name.startsWith('.')) {
      continue;
    }

    const path = join(dir, name);

    try {
      const st = statSync(path);

      if (!st.isFile()) {
        continue;
      }

      out.push({
        path,
        name,
        stamp,
        mtimeMs: st.mtimeMs,
        size: st.size,
        tcId: tcIdFromImageName(name),
      });
    } catch {
      // ignore
    }
  }

  return out;
}

/** 순수 함수: 이미지 목록 → { byTc: Map<tc, image[]>, unmatched: image[] } */
export function groupImagesByTc(images) {
  const byTc = new Map();
  const unmatched = [];
  const seen = new Set();

  for (const image of images) {
    if (seen.has(image.path)) {
      continue;
    }

    seen.add(image.path);

    if (!image.tcId) {
      unmatched.push(image);
      continue;
    }

    if (!byTc.has(image.tcId)) {
      byTc.set(image.tcId, []);
    }

    byTc.get(image.tcId).push(image);
  }

  for (const list of byTc.values()) {
    list.sort(compareEvidenceImages);
  }

  return {
    byTc,
    unmatched,
  };
}

/**
 * 제품·망별 증적 이미지.
 * @returns {Map<product, { envs: { env, byTc, unmatched, runDirs }[] }>}
 */
export function collectEvidenceImages({
  selectedMeta,
  networkOrder,
}) {
  const result = new Map();

  for (const meta of selectedMeta) {
    const env = networkOrder.find(n => networksMatch(n, meta.network));

    if (!env) {
      continue;
    }

    if (!result.has(meta.product)) {
      result.set(meta.product, new Map(
        networkOrder.map(n => [n, { images: [], runDirs: [] }]),
      ));
    }

    const bucket = result.get(meta.product).get(env);

    for (const dir of runDirsForImageEvidence(meta)) {
      bucket.runDirs.push(dir);
      bucket.images.push(...listImagesInDir(
        dir,
        runStampFromReportFolder(basename(dir)),
      ));
    }
  }

  const out = new Map();

  for (const [product, envMap] of result) {
    out.set(product, {
      envs: networkOrder.map(env => {
        const bucket = envMap.get(env);
        const grouped = groupImagesByTc(bucket.images);

        return {
          env,
          runDirs: bucket.runDirs,
          ...grouped,
        };
      }),
    });
  }

  return out;
}

export function countEvidenceImages(collected) {
  let matched = 0;
  let unmatched = 0;

  for (const { envs } of collected.values()) {
    for (const e of envs) {
      for (const list of e.byTc.values()) {
        matched += list.length;
      }

      unmatched += e.unmatched.length;
    }
  }

  return {
    matched,
    unmatched,
  };
}
