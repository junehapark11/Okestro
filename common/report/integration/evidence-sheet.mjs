// 통합 결과서 증적 시트(3-x. <제품>_증적)에 TC 별 증적 이미지 삽입
import {
  readFile,
} from 'node:fs/promises';

import {
  isProductSheet,
} from './excel-workbook.mjs';
import {
  normalizeTcId,
} from './run-sources.mjs';
import {
  shrinkEvidenceImage,
} from './png-resize.mjs';

const EV_COL_TC = 2;
const EV_COL_IMAGE = 4;
const EV_HEADER_TOP = 3;
const EV_HEADER_BOTTOM = 4;
const EV_START_ROW = 5;

const EMU_PER_PX = 9525;
const PT_PER_PX = 0.75;
const DEFAULT_COL_WIDTH = 63.27;
const CAPTION_PX = 18;
const PAD_PX = 4;
const MAX_IMAGE_HEIGHT_PX = 320;

export const EVIDENCE_LAYOUT = {
  maxStoredWidth: 960,
  captionPx: CAPTION_PX,
  padPx: PAD_PX,
  maxImageHeightPx: MAX_IMAGE_HEIGHT_PX,
};

function cellStr(value) {
  if (value == null) {
    return '';
  }

  if (typeof value === 'object' && value.richText) {
    return value.richText.map(p => p.text).join('');
  }

  return String(value).trim();
}

export function isEvidenceSheet(sheetName, product) {
  return sheetName.includes('증적') && isProductSheet(sheetName, product);
}

export function findEvidenceSheet(workbook, product) {
  return workbook.worksheets.find(s => isEvidenceSheet(s.name, product)) ?? null;
}

/** Excel 열 너비(문자 수) → 픽셀 (기본 글꼴 기준 근사) */
export function colWidthToPx(width) {
  return Math.floor(width * 7 + 5);
}

/** 셀 상자 안에 비율 유지로 맞춘 표시 크기 */
export function fitImageBox(imgWidth, imgHeight, boxWidthPx) {
  const maxW = Math.max(40, boxWidthPx - PAD_PX * 2);
  let w = Math.min(maxW, imgWidth || maxW);
  let h = imgWidth ? Math.round(imgHeight * (w / imgWidth)) : Math.round(w * 9 / 16);

  if (h > MAX_IMAGE_HEIGHT_PX) {
    w = Math.round(w * (MAX_IMAGE_HEIGHT_PX / h));
    h = MAX_IMAGE_HEIGHT_PX;
  }

  return {
    width: w,
    height: h,
  };
}

function buildEvidenceRowIndex(sheet) {
  const index = new Map();

  sheet.eachRow((row, rowNumber) => {
    if (rowNumber < EV_START_ROW) {
      return;
    }

    const tc = cellStr(row.getCell(EV_COL_TC).value);

    if (!/^INT[-_]/i.test(tc)) {
      return;
    }

    const key = normalizeTcId(tc);

    if (!index.has(key)) {
      index.set(key, rowNumber);
    }
  });

  return index;
}

// --- sheet copy (망별 시트) ---

const SHEET_NAME_UNSAFE = /[\\/?*[\]:]/g;

function uniqueSheetName(workbook, wanted) {
  const base = wanted.replace(SHEET_NAME_UNSAFE, '_').slice(0, 31);
  let name = base;
  let n = 2;

  while (workbook.worksheets.some(s => s.name === name)) {
    const suffix = `_${n}`;
    name = `${base.slice(0, 31 - suffix.length)}${suffix}`;
    n += 1;
  }

  return name;
}

export function evidenceSheetNameForEnv(baseName, env) {
  return `${baseName}(${env})`;
}

function copySheet(workbook, src, name) {
  const dst = workbook.addWorksheet(name, {
    properties: { ...src.properties },
    pageSetup: { ...src.pageSetup },
    views: (src.views ?? []).map(v => ({ ...v })),
  });

  src.columns?.forEach((col, i) => {
    const target = dst.getColumn(i + 1);

    if (col.width) {
      target.width = col.width;
    }

    if (col.hidden) {
      target.hidden = true;
    }
  });

  src.eachRow({ includeEmpty: true }, (row, rowNumber) => {
    const target = dst.getRow(rowNumber);

    if (row.height) {
      target.height = row.height;
    }

    row.eachCell({ includeEmpty: true }, (cell, colNumber) => {
      const t = target.getCell(colNumber);
      t.value = cell.value;

      if (cell.style) {
        t.style = JSON.parse(JSON.stringify(cell.style));
      }
    });
  });

  for (const range of src.model.merges ?? []) {
    dst.mergeCells(range);
  }

  return dst;
}

function placeSheetsAfter(workbook, anchor, sheets) {
  const order = workbook.worksheets.filter(s => !sheets.includes(s));
  const idx = order.indexOf(anchor);
  order.splice(idx + 1, 0, ...sheets);
  order.forEach((s, i) => {
    s.orderNo = i;
  });
}

/** 망이 여러 개면 증적 시트를 망마다 하나씩 (원본은 첫 망 시트로 이름 변경) */
export function prepareEvidenceSheets(workbook, product, envNames) {
  const base = findEvidenceSheet(workbook, product);

  if (!base) {
    return [];
  }

  if (envNames.length <= 1) {
    return [{ env: envNames[0], sheet: base }];
  }

  const baseName = base.name;
  const copies = envNames.slice(1).map(env => copySheet(
    workbook,
    base,
    uniqueSheetName(workbook, evidenceSheetNameForEnv(baseName, env)),
  ));

  base.name = uniqueSheetName(workbook, evidenceSheetNameForEnv(baseName, envNames[0]));
  placeSheetsAfter(workbook, base, copies);

  const sheets = [base, ...copies];

  return envNames.map((env, i) => {
    const sheet = sheets[i];
    const title = sheet.getCell(1, 1);
    title.value = `증적 (${env})`;
    title.font = { bold: true, size: 11 };

    return { env, sheet };
  });
}

// --- layout ---

function widenEvidenceColumns(sheet, imageColumns) {
  const baseCol = sheet.getColumn(EV_COL_IMAGE);
  const width = baseCol.width || DEFAULT_COL_WIDTH;

  if (imageColumns <= 1) {
    return width;
  }

  const lastCol = EV_COL_IMAGE + imageColumns - 1;
  const lastRow = sheet.rowCount;

  for (let c = EV_COL_IMAGE + 1; c <= lastCol; c += 1) {
    sheet.getColumn(c).width = width;
  }

  for (let r = EV_HEADER_TOP; r <= lastRow; r += 1) {
    const row = sheet.getRow(r);
    const srcStyle = row.getCell(EV_COL_IMAGE).style;

    if (!srcStyle || Object.keys(srcStyle).length === 0) {
      continue;
    }

    for (let c = EV_COL_IMAGE + 1; c <= lastCol; c += 1) {
      row.getCell(c).style = JSON.parse(JSON.stringify(srcStyle));
    }
  }

  const headerMerge = `${colName(EV_COL_IMAGE)}${EV_HEADER_TOP}:${colName(EV_COL_IMAGE)}${EV_HEADER_BOTTOM}`;

  try {
    sheet.unMergeCells(headerMerge);
  } catch {
    // 병합이 없으면 무시
  }

  sheet.mergeCells(
    EV_HEADER_TOP,
    EV_COL_IMAGE,
    EV_HEADER_BOTTOM,
    lastCol,
  );
  sheet.getCell(EV_HEADER_TOP, EV_COL_IMAGE).value = '증적';

  return width;
}

function colName(n) {
  let s = '';
  let num = n;

  while (num > 0) {
    const rem = (num - 1) % 26;
    s = String.fromCharCode(65 + rem) + s;
    num = Math.floor((num - 1) / 26);
  }

  return s;
}

async function loadImage(workbook, image, cache, maxStoredWidth) {
  if (cache.has(image.path)) {
    return cache.get(image.path);
  }

  let entry;

  try {
    const original = await readFile(image.path);
    const shrunk = shrinkEvidenceImage(original, { maxWidth: maxStoredWidth });

    if (!shrunk.width) {
      // PNG/JPEG 가 아니면 결과서가 깨질 수 있어 넣지 않음
      throw new Error(shrunk.warning ?? '이미지 형식을 알 수 없음');
    }

    const imageId = workbook.addImage({
      buffer: shrunk.buffer,
      extension: shrunk.extension,
    });

    entry = {
      imageId,
      width: shrunk.width,
      height: shrunk.height,
      resized: shrunk.resized,
      originalBytes: original.length,
      finalBytes: shrunk.buffer.length,
      warning: shrunk.warning,
    };
  } catch (error) {
    entry = {
      error: `${image.name}: ${error?.message ?? error}`,
    };
  }

  cache.set(image.path, entry);

  return entry;
}

/**
 * 한 시트에 TC 별 이미지 삽입. 첫 이미지는 증적 열(D), 나머지는 오른쪽 열(E, F…)로 가로 확장.
 * 셀에는 파일명을 캡션으로 쓰고 그 아래에 이미지를 둠.
 */
export async function insertEvidenceIntoSheet(
  workbook,
  sheet,
  byTc,
  {
    maxStoredWidth = EVIDENCE_LAYOUT.maxStoredWidth,
    onImage,
  } = {},
) {
  const rowIndex = buildEvidenceRowIndex(sheet);
  const stats = {
    sheet: sheet.name,
    tcWithImages: 0,
    images: 0,
    resized: 0,
    originalBytes: 0,
    finalBytes: 0,
    notInSheet: [],
    warnings: [],
  };
  const placements = [];
  let maxImages = 0;

  for (const [tc, images] of byTc) {
    const rowNumber = rowIndex.get(tc);

    if (!rowNumber) {
      stats.notInSheet.push(...images);
      continue;
    }

    if (images.length === 0) {
      continue;
    }

    placements.push({ tc, rowNumber, images });
    maxImages = Math.max(maxImages, images.length);
  }

  if (placements.length === 0) {
    return stats;
  }

  // 이미지는 셀 위에 뜨는 객체라, 열·행 크기를 먼저 확정한 뒤 배치
  const colWidth = widenEvidenceColumns(sheet, maxImages);
  const boxWidthPx = colWidthToPx(colWidth);
  const cache = new Map();

  placements.sort((a, b) => a.rowNumber - b.rowNumber);

  for (const { rowNumber, images } of placements) {
    const loaded = [];

    for (const image of images) {
      const entry = await loadImage(workbook, image, cache, maxStoredWidth);
      onImage?.(image, entry);

      if (entry.error) {
        stats.warnings.push(entry.error);
        continue;
      }

      if (entry.warning) {
        stats.warnings.push(`${image.name}: ${entry.warning}`);
      }

      loaded.push({ image, entry });
    }

    if (loaded.length === 0) {
      continue;
    }

    const boxes = loaded.map(({ entry }) => fitImageBox(entry.width, entry.height, boxWidthPx));
    const maxH = Math.max(...boxes.map(b => b.height));
    const row = sheet.getRow(rowNumber);
    const neededPt = Math.ceil((CAPTION_PX + maxH + PAD_PX * 2) * PT_PER_PX);

    if (!row.height || row.height < neededPt) {
      row.height = neededPt;
    }

    // 같은 TC 를 여러 run 에서 골랐으면 캡션에 run 수행 시각을 붙여 구분
    const multiRun = new Set(loaded.map(({ image }) => image.stamp)).size > 1;

    loaded.forEach(({ image, entry }, i) => {
      const col = EV_COL_IMAGE + i;
      const cell = row.getCell(col);
      cell.value = multiRun ? `[${image.stamp}] ${image.name}` : image.name;
      cell.font = { ...(cell.font ?? {}), size: 9, color: { argb: 'FF595959' } };
      cell.alignment = { vertical: 'top', horizontal: 'left', wrapText: false };

      sheet.addImage(entry.imageId, {
        tl: {
          nativeCol: col - 1,
          nativeColOff: PAD_PX * EMU_PER_PX,
          nativeRow: rowNumber - 1,
          nativeRowOff: CAPTION_PX * EMU_PER_PX,
        },
        ext: boxes[i],
        editAs: 'oneCell',
      });

      stats.images += 1;
      stats.originalBytes += entry.originalBytes;
      stats.finalBytes += entry.finalBytes;

      if (entry.resized) {
        stats.resized += 1;
      }
    });

    stats.tcWithImages += 1;
  }

  return stats;
}

/**
 * 제품의 증적 시트(망별)에 이미지 삽입.
 * @param collectedProduct collectEvidenceImages() 결과의 제품 항목 ({ envs })
 */
export async function fillEvidenceSheets(
  workbook,
  product,
  collectedProduct,
  options = {},
) {
  const envs = collectedProduct?.envs ?? [];
  const total = envs.reduce(
    (acc, e) => acc + [...e.byTc.values()].reduce((n, l) => n + l.length, 0),
    0,
  );

  if (total === 0) {
    return {
      product,
      skipped: true,
      sheets: [],
      unmatchedNoTc: envs.flatMap(e => e.unmatched),
    };
  }

  const targets = prepareEvidenceSheets(
    workbook,
    product,
    envs.map(e => e.env),
  );

  if (targets.length === 0) {
    return {
      product,
      skipped: true,
      missingSheet: true,
      sheets: [],
      unmatchedNoTc: envs.flatMap(e => e.unmatched),
    };
  }

  const sheets = [];

  for (const { env, sheet } of targets) {
    const data = envs.find(e => e.env === env);
    const st = await insertEvidenceIntoSheet(
      workbook,
      sheet,
      data?.byTc ?? new Map(),
      options,
    );

    sheets.push({ env, ...st });
  }

  return {
    product,
    skipped: false,
    sheets,
    unmatchedNoTc: envs.flatMap(e => e.unmatched),
  };
}
