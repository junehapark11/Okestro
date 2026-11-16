import {
  mkdir,
} from 'node:fs/promises';
import {
  dirname,
} from 'node:path';

import ExcelJS from 'exceljs';

export function cellText(value) {
  if (value == null) {
    return '';
  }

  if (
    typeof value === 'object'
    && 'error' in value
    && value.error != null
  ) {
    return String(value.error);
  }

  if (
    typeof value === 'object'
    && 'richText' in value
    && Array.isArray(value.richText)
  ) {
    return value.richText.map(part => part.text).join('');
  }

  return String(value);
}

/** 통합 결과서·CLI 병합용 (결과 값: pass | fail | block | n/a) */
export function parseIntegrationResult(value) {
  const result = value.trim().toLowerCase();

  if (result === 'pass') {
    return 'pass';
  }

  if (result === 'fail') {
    return 'fail';
  }

  if (result === 'block') {
    return 'block';
  }

  if (result === 'n/a' || result === '#n/a') {
    return 'n/a';
  }

  return 'fail';
}

/** Playwright TC 단계 xlsx·Contrabass 모듈 병합용 (결과 값: pass | fail | BLOCK | 빈칸) */
export function parsePlaywrightStepResult(value) {
  const result = value.trim().toLowerCase();

  if (result === 'pass' || result === 'fail') {
    return result;
  }

  if (
    result === 'n/a'
    || result === '#n/a'
    || result === 'block'
  ) {
    return 'BLOCK';
  }

  if (result === '') {
    return '';
  }

  return 'fail';
}

/**
 * @param {{ resultFormat?: 'integration' | 'playwright' }} [options]
 */
export async function readStepsXlsx(
  filePath,
  options = {},
) {
  const resultFormat = options.resultFormat ?? 'integration';
  const parseResult = resultFormat === 'playwright'
    ? parsePlaywrightStepResult
    : parseIntegrationResult;

  const workbook = new ExcelJS.Workbook();
  await workbook.xlsx.readFile(filePath);
  const sheet = workbook.getWorksheet('Test Steps')
    ?? workbook.worksheets[0];

  if (!sheet) {
    return [];
  }

  const rows = [];

  sheet.eachRow((row, rowNumber) => {
    if (rowNumber === 1) {
      return;
    }

    const errorText = cellText(row.getCell(5).value);
    const entry = {
      testTitle: cellText(row.getCell(1).value),
      tcId: cellText(row.getCell(2).value),
      tcName: cellText(row.getCell(3).value),
      result: parseResult(cellText(row.getCell(4).value)),
      ...(resultFormat === 'playwright'
        ? { error: errorText || undefined }
        : { error: errorText || '' }),
    };

    rows.push(entry);
  });

  return rows;
}

/** Viola 시나리오 병합 xlsx 등 스타일 없는 저장 */
export async function writeStepsXlsxPlain(filePath, rows) {
  const workbook = new ExcelJS.Workbook();
  const sheet = workbook.addWorksheet('Test Steps');

  sheet.columns = [
    { header: 'Test Title', key: 'testTitle', width: 40 },
    { header: 'TC ID', key: 'tcId', width: 18 },
    { header: 'TC Name', key: 'tcName', width: 48 },
    { header: 'Result', key: 'result', width: 12 },
    { header: 'Error', key: 'error', width: 64 },
  ];

  for (const row of rows) {
    sheet.addRow(row);
  }

  await mkdir(dirname(filePath), { recursive: true });
  await workbook.xlsx.writeFile(filePath);
}
