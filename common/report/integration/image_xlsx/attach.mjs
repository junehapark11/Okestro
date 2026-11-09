import {
  rename,
  rm,
} from 'node:fs/promises';
import ExcelJS from 'exceljs';

import {
  collectEvidenceImages,
} from '../evidence-images.mjs';
import {
  fillEvidenceSheets,
  findEvidenceSheet,
} from './patch-sheet.mjs';

export function summarizeEvidence(results) {
  const sheets = results.flatMap(r => r.sheets);
  const sum = key => sheets.reduce((n, s) => n + s[key], 0);

  return {
    results,
    inserted: sum('images'),
    tcWithImages: sum('tcWithImages'),
    resized: sum('resized'),
    originalBytes: sum('originalBytes'),
    finalBytes: sum('finalBytes'),
    unmatchedNoTc: results.reduce((n, r) => n + r.unmatchedNoTc.length, 0),
    unmatchedNotInSheet: sheets.reduce((n, s) => n + s.notInSheet.length, 0),
    warnings: sheets.flatMap(s => s.warnings),
  };
}

async function insertEvidenceImages(
  workbook,
  {
    products,
    networkOrder,
    selectedMeta,
    onEvidenceImage,
  },
) {
  const collected = collectEvidenceImages({
    selectedMeta,
    networkOrder,
  });
  const results = [];

  for (const product of products) {
    const result = await fillEvidenceSheets(
      workbook,
      product,
      collected.get(product),
      { onImage: onEvidenceImage },
    );

    results.push(result);
  }

  return summarizeEvidence(results);
}

/** 이미 생성된 결과서에 증적 이미지만 추가해 새 파일로 저장 (원본 결과서는 그대로 둠) */
export async function attachEvidenceToReport({
  reportPath,
  outputPath,
  productMode,
  networkOrder,
  selectedMeta,
  onEvidenceImage,
}) {
  const workbook = new ExcelJS.Workbook();
  await workbook.xlsx.readFile(reportPath);

  const products = productMode === 'both'
    ? ['contrabass', 'viola']
    : [productMode];

  for (const product of products) {
    const sheet = findEvidenceSheet(workbook, product);

    if (sheet && sheet.getImages().length > 0) {
      throw new Error(`이미 증적 이미지가 들어 있는 결과서입니다: ${sheet.name}`);
    }
  }

  const evidence = await insertEvidenceImages(workbook, {
    products,
    networkOrder,
    selectedMeta,
    onEvidenceImage,
  });

  if (evidence.inserted > 0) {
    const tmpPath = `${outputPath}.tmp-${process.pid}`;

    try {
      await workbook.xlsx.writeFile(tmpPath);
      await rename(tmpPath, outputPath);
    } catch (error) {
      await rm(tmpPath, { force: true });
      throw error;
    }
  }

  return {
    outputPath: evidence.inserted > 0 ? outputPath : null,
    evidence,
  };
}
