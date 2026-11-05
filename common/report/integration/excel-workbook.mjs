import {
  copyFile,
  mkdir,
} from 'node:fs/promises';
import {
  join,
} from 'node:path';

import ExcelJS from 'exceljs';

import {
  COL_DATE,
  COL_NOTE,
  COL_RESULT,
  COL_TC,
  HEADER_ROW,
  START_ROW,
  SUMMARY_BLOCK_END,
  SUMMARY_BLOCK_GAP,
  SUMMARY_BLOCK_START,
  SUMMARY_SHEET_NAME,
  TEMPLATE_REL,
} from './constants.mjs';
import {
  applyResultCellDisplay,
  cloneWorksheetBlockMerges,
  extendResultConditionalFormatting,
  insertColumnsPreserveLayout,
  repairTitleRowMerge,
} from './sheet-layout.mjs';
import {
  normalizeTcId,
} from './run-sources.mjs';

const RE_INT = /^INT-/i;
const SUMMARY_LABEL_COL = 2;

/** 템플릿 `1. 요약` 제품별 데이터 행 (prune 전 고정) */
const SUMMARY_KIND_TEMPLATE_ROW = {
  contrabass: SUMMARY_BLOCK_START + 3,
  sds: SUMMARY_BLOCK_START + 4,
  viola: SUMMARY_BLOCK_START + 5,
};

let summaryBlockEnd = SUMMARY_BLOCK_END;
/** prune 전 템플릿 행에서 캡처한 제품별 요약 수식 */
let summaryTemplateFormulasByKind = null;

function summaryBlockHeight() {
  return summaryBlockEnd - SUMMARY_BLOCK_START + 1;
}

function summaryStride() {
  return summaryBlockHeight() + SUMMARY_BLOCK_GAP;
}

// --- sheet helpers ---

export function colLetter(n) {
  let s = '';
  let num = n;

  while (num > 0) {
    const rem = (num - 1) % 26;
    s = String.fromCharCode(65 + rem) + s;
    num = Math.floor((num - 1) / 26);
  }

  return s;
}

function cellStr(value) {
  if (value == null) {
    return '';
  }

  if (typeof value === 'object' && value.richText) {
    return value.richText.map(p => p.text).join('');
  }

  if (typeof value === 'object' && value.result != null) {
    return String(value.result);
  }

  return String(value).trim();
}

export function isProductSheet(sheetName, product) {
  const u = sheetName.toUpperCase();

  switch (product) {
    case 'contrabass':
      return u.includes('CONTRABASS')
        && !u.includes('SDS+')
        && !u.includes('CEPH');
    case 'viola':
      return u.includes('VIOLA');
    default:
      return false;
  }
}

function findProductSheet(workbook, product) {
  for (const sheet of workbook.worksheets) {
    if (isProductSheet(sheet.name, product)) {
      return sheet;
    }
  }

  throw new Error(`제품 시트를 찾지 못함: ${product}`);
}

function buildTcRowIndex(sheet) {
  const index = new Map();

  sheet.eachRow((row, rowNumber) => {
    if (rowNumber < START_ROW) {
      return;
    }

    const tc = cellStr(row.getCell(COL_TC).value);

    if (!tc || !RE_INT.test(tc)) {
      return;
    }

    const key = normalizeTcId(tc);

    if (!index.has(key)) {
      index.set(key, rowNumber);
    }
  });

  return index;
}

// --- template copy / tab prune ---

export async function copyTemplate(rootDir, destPath) {
  const src = join(rootDir, TEMPLATE_REL);
  await mkdir(join(destPath, '..'), { recursive: true });
  await copyFile(src, destPath);
}

export async function pruneProductSheets(workbookPath, productMode) {
  const workbook = new ExcelJS.Workbook();
  await workbook.xlsx.readFile(workbookPath);

  const keep = new Set();

  if (productMode === 'contrabass' || productMode === 'both') {
    keep.add('contrabass');
  }

  if (productMode === 'viola' || productMode === 'both') {
    keep.add('viola');
  }

  for (const sheet of [...workbook.worksheets]) {
    const name = sheet.name;

    if (isProductSheet(name, 'ceph')
      || name.toUpperCase().includes('SDS+')) {
      workbook.removeWorksheet(sheet.id);
      continue;
    }

    if (!keep.has('contrabass') && isProductSheet(name, 'contrabass')) {
      workbook.removeWorksheet(sheet.id);
      continue;
    }

    if (!keep.has('viola') && isProductSheet(name, 'viola')) {
      workbook.removeWorksheet(sheet.id);
    }
  }

  await workbook.xlsx.writeFile(workbookPath);
}

// --- summary (multi network) ---

function shiftFormulaRows(formula, rowOffset) {
  return formula.replace(
    /(\$?)([A-Z]{1,3})(\$?)(\d+)/g,
    (match, c1, col, c2, rowStr) => {
      const row = Number(rowStr);

      if (c2 === '$') {
        return match;
      }

      return `${c1}${col}${c2}${row + rowOffset}`;
    },
  );
}

/** 요약 블록 복제 시 — 다른 시트 참조(`'…'!A5:A756`) 행은 그대로, 요약 시트 내부 참조만 행 이동 */
const SUMMARY_FORMULA_COL_END = 10;

function summaryRateFormula(col, row) {
  if (col === 8) {
    return `IFERROR((C${row}+D${row}+E${row}+F${row})/G${row},"-")`;
  }

  if (col === 9) {
    return `IFERROR(C${row}/(G${row}-F${row}),"-")`;
  }

  return null;
}

function summaryProductKindAtRow(sheet, rowNumber) {
  return classifySummaryProductLabel(
    cellStr(sheet.getRow(rowNumber).getCell(SUMMARY_LABEL_COL).value),
  );
}

function clearNonProductSummaryFormulas(sheet, blockStart) {
  const blockEnd = blockStart + summaryBlockHeight() - 1;

  for (let r = blockStart; r <= blockEnd; r += 1) {
    if (summaryProductKindAtRow(sheet, r)) {
      continue;
    }

    for (let c = 3; c <= SUMMARY_FORMULA_COL_END; c += 1) {
      const cell = sheet.getRow(r).getCell(c);

      if (readStoredFormula(cell)) {
        cell.value = null;
      }
    }
  }
}

/** sharedFormula clone 해석(getter) 없이 셀에 들어 있는 수식 문자열만 읽음 */
function readStoredFormula(cell) {
  const value = cell.value;

  if (value && typeof value === 'object' && typeof value.formula === 'string') {
    return value.formula;
  }

  return null;
}

function assignPlainFormula(cell, formula) {
  const body = String(formula).replace(/^=/, '');

  cell.value = null;
  cell.value = {
    formula: body,
  };
}

function shiftSummaryBlockFormula(formula, rowOffset) {
  const externalRefs = [];
  let slot = 0;
  const masked = formula.replace(
    /'(?:[^']|'')*'![^+,;)]+/g,
    (match) => {
      const token = `__SUMMARY_EXT_${slot}__`;

      externalRefs[slot] = match;
      slot += 1;
      return token;
    },
  );
  const shifted = shiftFormulaRows(masked, rowOffset);

  return shifted.replace(
    /__SUMMARY_EXT_(\d+)__/g,
    (_, index) => externalRefs[Number(index)],
  );
}

function escapeSheetName(name) {
  return String(name).replace(/'/g, "''");
}

function retargetProductSheetInFormula(formula, productSheet) {
  const escaped = escapeSheetName(productSheet);

  return formula.replace(
    /'[^']+'!/g,
    `'${escaped}'!`,
  );
}

function retargetCountIf(formula, productSheet, resultCol) {
  const colName = colLetter(resultCol);
  const escaped = escapeSheetName(productSheet);
  const re = new RegExp(
    `(COUNTIF\\('${escaped}'!\\$)[A-Z]+(\\$\\d+:\\$)[A-Z]+(\\$\\d+,)`,
    'gi',
  );

  return formula.replace(re, `$1${colName}$2${colName}$3`);
}

function retargetSummaryFormula(formula, productSheet, resultCol) {
  let next = retargetProductSheetInFormula(formula, productSheet);

  if (/COUNTIF/i.test(next)) {
    next = retargetCountIf(next, productSheet, resultCol);
  }

  return next;
}

function summaryProductSheetName(workbook, kind) {
  if (kind !== 'contrabass' && kind !== 'viola') {
    return null;
  }

  try {
    return findProductSheet(workbook, kind).name;
  } catch {
    return null;
  }
}

function classifySummaryProductLabel(text) {
  const upper = String(text ?? '').toUpperCase();

  if (!upper) {
    return null;
  }

  if (upper.includes('SDS')) {
    return 'sds';
  }

  if (upper.includes('VIOLA')) {
    return 'viola';
  }

  if (upper.includes('CONTRABASS')) {
    return 'contrabass';
  }

  return null;
}

function summaryProductsToKeep(productMode) {
  switch (productMode) {
    case 'contrabass':
      return new Set(['contrabass']);
    case 'viola':
      return new Set(['viola']);
    case 'both':
      return new Set(['contrabass', 'viola']);
    default:
      return new Set(['contrabass', 'viola']);
  }
}

export function resetSummaryLayoutState() {
  summaryBlockEnd = SUMMARY_BLOCK_END;
  summaryTemplateFormulasByKind = null;
}

/** SDS 등 행 제거 전 호출 — 제품별 COUNT/COUNTIF·수행률 수식 보존 */
export function captureSummaryTemplateFormulas(workbook) {
  const summary = workbook.getWorksheet(SUMMARY_SHEET_NAME);

  if (!summary) {
    summaryTemplateFormulasByKind = null;
    return;
  }

  const byKind = new Map();

  for (let r = SUMMARY_BLOCK_START; r <= SUMMARY_BLOCK_END; r += 1) {
    const kind = classifySummaryProductLabel(
      cellStr(summary.getRow(r).getCell(SUMMARY_LABEL_COL).value),
    );

    if (!kind) {
      continue;
    }

    const formulas = {};

    for (let c = 3; c <= SUMMARY_FORMULA_COL_END; c += 1) {
      const cell = summary.getRow(r).getCell(c);
      let formula = readStoredFormula(cell);

      if (!formula) {
        formula = summaryRateFormula(c, r);
      }

      if (formula) {
        formulas[c] = formula;
      }
    }

    byKind.set(kind, {
      formulas,
      templateRow: r,
    });
  }

  summaryTemplateFormulasByKind = byKind;
}

/**
 * 요약 블록의 수식을 행 번호와 함께 떠 둡니다.
 * 공유 수식(sharedFormula)은 기준 행을 지우면 남은 셀이 자기 자신을 가리키게 되어,
 * ExcelJS 가 수식을 번역하다 스택이 넘칩니다(Maximum call stack size exceeded).
 */
function snapshotBlockFormulas(sheet, fromRow, toRow) {
  const entries = [];

  for (let r = fromRow; r <= toRow; r += 1) {
    const row = sheet.getRow(r);

    for (let c = 1; c <= 16; c += 1) {
      const cell = row.getCell(c);
      const model = cell._value?.model ?? cell.model;

      if (!model?.formula && !model?.sharedFormula) {
        continue;
      }

      entries.push({
        row: r,
        col: c,
        formula: cell.formula,
        result: model.result,
      });
    }
  }

  return entries;
}

/**
 * 행이 밀린 만큼 수식 안의 같은 시트 참조를 옮겨 다시 넣습니다.
 * (C~G 열은 다른 시트 참조라 shiftSummaryBlockFormula 가 건드리지 않음)
 */
function restoreBlockFormulas(sheet, entries, deletedRows) {
  const deleted = new Set(deletedRows);

  for (const { row, col, formula, result } of entries) {
    if (!formula || deleted.has(row)) {
      continue;
    }

    const shift = deletedRows.filter(r => r < row).length;
    const newRow = row - shift;

    if (newRow < SUMMARY_BLOCK_START) {
      continue;
    }

    sheet.getRow(newRow).getCell(col).value = {
      formula: shiftSummaryBlockFormula(formula, -shift),
      result,
    };
  }
}

export function pruneSummaryProductRows(workbook, productMode) {
  const summary = workbook.getWorksheet(SUMMARY_SHEET_NAME);

  if (!summary) {
    return;
  }

  const keep = summaryProductsToKeep(productMode);
  const deleteRows = [];

  for (let r = SUMMARY_BLOCK_START; r <= summaryBlockEnd + 4; r += 1) {
    const label = cellStr(
      summary.getRow(r).getCell(SUMMARY_LABEL_COL).value,
    );
    const kind = classifySummaryProductLabel(label);

    if (kind && !keep.has(kind)) {
      deleteRows.push(r);
    }
  }

  if (deleteRows.length === 0) {
    return;
  }

  // 행을 지우기 전에 수식을 떠 두고, 지운 뒤 새 행 위치에 맞춰 다시 넣음
  const snapshot = snapshotBlockFormulas(
    summary,
    SUMMARY_BLOCK_START,
    summaryBlockEnd + 4,
  );

  deleteRows.sort((a, b) => b - a);

  for (const rowNum of deleteRows) {
    summary.spliceRows(rowNum, 1);

    if (rowNum <= summaryBlockEnd) {
      summaryBlockEnd -= 1;
    }
  }

  restoreBlockFormulas(summary, snapshot, deleteRows);
}

function cloneSummaryBlock(sheet, srcStart, dstStart) {
  const rowOffset = dstStart - srcStart;
  const blockEnd = srcStart + summaryBlockHeight() - 1;

  for (let r = srcStart; r <= blockEnd; r += 1) {
    const dstRow = r + rowOffset;
    const src = sheet.getRow(r);
    const dst = sheet.getRow(dstRow);

    dst.height = src.height;

    const productKind = summaryProductKindAtRow(sheet, r);

    for (let c = 1; c <= 12; c += 1) {
      const srcCell = src.getCell(c);
      const dstCell = dst.getCell(c);
      let formula = readStoredFormula(srcCell);

      if (!formula && productKind && c >= 8 && c <= 9) {
        formula = summaryRateFormula(c, r);
      }

      if (formula) {
        assignPlainFormula(
          dstCell,
          shiftSummaryBlockFormula(formula, rowOffset),
        );
      } else {
        dstCell.value = srcCell.value;
      }

      if (srcCell.style) {
        dstCell.style = { ...srcCell.style };
      }
    }
  }
}

function setBlockTitle(sheet, blockStart, envName) {
  sheet.getRow(blockStart).getCell(SUMMARY_LABEL_COL).value = (
    `▶︎ 통합테스트 현황 (${envName})`
  );
}

function fixBlockFormulas(sheet, blockStart, workbook, resultCol) {
  const blockEnd = blockStart + summaryBlockHeight() - 1;
  const firstDataRow = blockStart + 3;

  for (let r = firstDataRow; r <= blockEnd; r += 1) {
    const kind = classifySummaryProductLabel(
      cellStr(sheet.getRow(r).getCell(SUMMARY_LABEL_COL).value),
    );
    const productSheet = summaryProductSheetName(workbook, kind);

    if (!productSheet) {
      continue;
    }

    const snapshot = summaryTemplateFormulasByKind?.get(kind);
    const templateRow = snapshot?.templateRow
      ?? SUMMARY_KIND_TEMPLATE_ROW[kind]
      ?? (SUMMARY_BLOCK_START + (r - blockStart));

    for (let c = 3; c <= SUMMARY_FORMULA_COL_END; c += 1) {
      const cell = sheet.getRow(r).getCell(c);
      let formula = snapshot?.formulas[c]
        ?? summaryRateFormula(c, templateRow);

      if (!formula) {
        continue;
      }

      formula = shiftSummaryBlockFormula(formula, r - templateRow);

      assignPlainFormula(
        cell,
        retargetSummaryFormula(
          formula,
          productSheet,
          resultCol,
        ),
      );
    }
  }
}

/** 저장 전 요약 시트 sharedFormula 메타 제거 (ExcelJS write 오류 방지) */
export function flattenSummarySharedFormulas(workbook) {
  const summary = workbook.getWorksheet(SUMMARY_SHEET_NAME);

  if (!summary) {
    return;
  }

  summary.eachRow((row, rowNumber) => {
    if (rowNumber < SUMMARY_BLOCK_START) {
      return;
    }

    if (!summaryProductKindAtRow(summary, rowNumber)) {
      return;
    }

    row.eachCell({
      includeEmpty: false,
    }, (cell, colNumber) => {
      if (colNumber < 3 || colNumber > SUMMARY_FORMULA_COL_END) {
        return;
      }

      const stored = readStoredFormula(cell);
      const value = cell.value;

      if (!stored && value && typeof value === 'object' && value.sharedFormula) {
        const synthesized = summaryRateFormula(colNumber, rowNumber);

        if (synthesized) {
          assignPlainFormula(cell, synthesized);
        }

        return;
      }

      if (stored) {
        assignPlainFormula(cell, stored);
      }
    });
  });
}

function refreshSummaryBlock(
  sheet,
  workbook,
  blockStart,
  envName,
  resultCol,
) {
  setBlockTitle(sheet, blockStart, envName);
  clearNonProductSummaryFormulas(sheet, blockStart);
  fixBlockFormulas(sheet, blockStart, workbook, resultCol);
}

export async function applyMultiEnvSummary(
  workbook,
  envNames,
) {
  if (!envNames.length) {
    return;
  }

  const summary = workbook.getWorksheet(SUMMARY_SHEET_NAME);

  if (!summary) {
    return;
  }

  const srcStart = SUMMARY_BLOCK_START;
  const srcEnd = srcStart + summaryBlockHeight() - 1;

  refreshSummaryBlock(
    summary,
    workbook,
    srcStart,
    envNames[0],
    COL_RESULT,
  );

  if (envNames.length <= 1) {
    flattenSummarySharedFormulas(workbook);
    return;
  }

  for (let i = 1; i < envNames.length; i += 1) {
    const dstStart = srcStart + i * summaryStride();

    cloneSummaryBlock(summary, srcStart, dstStart);
    cloneWorksheetBlockMerges(
      summary,
      srcStart,
      dstStart,
      srcEnd,
    );
    refreshSummaryBlock(
      summary,
      workbook,
      dstStart,
      envNames[i],
      COL_RESULT + i,
    );
  }

  flattenSummarySharedFormulas(workbook);
}

// --- fill product sheet ---

function mergeEnvNotes(envs, tc) {
  const parts = [];

  for (const e of envs) {
    const row = e.rows[tc];

    if (!row?.note?.trim()) {
      continue;
    }

    parts.push(`[${e.env}]\n${row.note.trim()}`);
  }

  return parts.join('\n\n');
}

function expandResultColumns(sheet, envNames) {
  const n = envNames.length;
  let noteCol = COL_NOTE;

  sheet.getRow(HEADER_ROW).getCell(COL_RESULT).value = envNames[0];

  if (n <= 1) {
    return noteCol;
  }

  const extra = n - 1;
  insertColumnsPreserveLayout(
    sheet,
    COL_RESULT + 1,
    extra,
    COL_RESULT,
  );
  noteCol = COL_NOTE + extra;
  repairTitleRowMerge(sheet, noteCol);
  extendResultConditionalFormatting(
    sheet,
    COL_RESULT,
    extra,
    START_ROW,
  );

  for (let i = 0; i < n; i += 1) {
    const headerCell = sheet.getRow(HEADER_ROW).getCell(COL_RESULT + i);
    headerCell.value = envNames[i];
  }

  return noteCol;
}

export async function fillProductSheet(
  workbook,
  product,
  {
    envs,
    latestDate,
  },
) {
  const sheet = findProductSheet(workbook, product);
  const envNames = envs.map(e => e.env);
  const noteCol = expandResultColumns(sheet, envNames);
  const tcIndex = buildTcRowIndex(sheet);
  const inAny = new Set();

  for (const e of envs) {
    for (const tc of Object.keys(e.rows)) {
      inAny.add(tc);
    }
  }

  for (const [tc, rowNum] of tcIndex) {
    const row = sheet.getRow(rowNum);

    if (!inAny.has(tc)) {
      row.getCell(COL_DATE).value = '';
      for (let i = 0; i < envNames.length; i += 1) {
        applyResultCellDisplay(
          row.getCell(COL_RESULT + i),
          '',
        );
      }
      row.getCell(noteCol).value = '';
      continue;
    }

    row.getCell(COL_DATE).value = latestDate;

    for (let i = 0; i < envNames.length; i += 1) {
      const data = envs[i].rows[tc];
      applyResultCellDisplay(
        row.getCell(COL_RESULT + i),
        data?.result ?? '',
      );
    }

    const note = envNames.length === 1
      ? (envs[0].rows[tc]?.note ?? '')
      : mergeEnvNotes(envs, tc);

    row.getCell(noteCol).value = note;
  }

  return {
    sheet: sheet.name,
    matched: inAny.size,
    xlsxTC: tcIndex.size,
  };
}
