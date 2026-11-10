import {
  createRequire,
} from 'node:module';

const require = createRequire(import.meta.url);
const {
  copyStyle,
} = require('exceljs/lib/utils/copy-style.js');

// --- column / merge helpers ---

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

export function colNumber(address) {
  const letters = address.replace(/[0-9$]/g, '');
  let n = 0;

  for (let i = 0; i < letters.length; i += 1) {
    n = n * 26 + letters.charCodeAt(i) - 64;
  }

  return n;
}

export function parseMergeRef(ref) {
  const [start, end] = ref.split(':');
  const startCol = colNumber(start.replace(/\d/g, ''));
  const startRow = Number(start.replace(/\D/g, ''));
  const endCol = colNumber(end.replace(/\d/g, ''));
  const endRow = Number(end.replace(/\D/g, ''));

  return {
    r1: startRow,
    c1: startCol,
    r2: endRow,
    c2: endCol,
  };
}

function shiftMergeRef(ref, insertCol, count) {
  const {
    r1,
    c1,
    r2,
    c2,
  } = parseMergeRef(ref);

  if (c2 < insertCol) {
    return ref;
  }

  if (c1 >= insertCol) {
    return `${colLetter(c1 + count)}${r1}:${colLetter(c2 + count)}${r2}`;
  }

  return `${colLetter(c1)}${r1}:${colLetter(c2 + count)}${r2}`;
}

function sheetExtents(sheet) {
  let maxRow = 0;
  let maxCol = 0;

  sheet.eachRow({
    includeEmpty: true,
  }, (row, rowNumber) => {
    maxRow = Math.max(maxRow, rowNumber);
    row.eachCell({
      includeEmpty: true,
    }, (cell, colNumber) => {
      maxCol = Math.max(maxCol, colNumber);
    });
  });

  return {
    maxRow,
    maxCol,
  };
}

function copyCell(srcCell, dstCell) {
  if (srcCell.formula) {
    dstCell.value = {
      formula: srcCell.formula,
      result: srcCell.result,
    };
  } else {
    dstCell.value = srcCell.value;
  }

  if (srcCell.style) {
    dstCell.style = copyStyle(srcCell.style);
  }

  dstCell.numFmt = srcCell.numFmt;
}

function clearCell(cell) {
  cell.value = null;
  cell.style = {};
}

/**
 * spliceColumns 대신 열을 밀어 넣고 병합·서식을 유지합니다.
 * templateCol(보통 첫 결과 열 M)의 행 서식을 새 결과 열에 복사합니다.
 */
export function insertColumnsPreserveLayout(
  sheet,
  insertCol,
  count,
  templateCol,
) {
  if (count <= 0) {
    return;
  }

  const originalMerges = [...(sheet.model.merges ?? [])];

  for (const ref of originalMerges) {
    sheet.unMergeCells(ref);
  }

  const {
    maxRow,
    maxCol,
  } = sheetExtents(sheet);
  const lastCol = Math.max(maxCol, insertCol + count);

  for (let r = 1; r <= maxRow; r += 1) {
    const row = sheet.getRow(r);

    for (let c = lastCol; c >= insertCol; c -= 1) {
      const src = row.getCell(c);
      const dst = row.getCell(c + count);
      copyCell(src, dst);
      clearCell(src);
    }

    for (let i = 0; i < count; i += 1) {
      const dst = row.getCell(insertCol + i);
      const tmpl = row.getCell(templateCol);
      clearCell(dst);

      if (tmpl.style) {
        dst.style = copyStyle(tmpl.style);
      }

      dst.numFmt = tmpl.numFmt;
    }
  }

  const templateWidth = sheet.getColumn(templateCol).width;
  const templateStyle = sheet.getColumn(templateCol).style;

  for (let i = 0; i < count; i += 1) {
    const col = sheet.getColumn(insertCol + i);

    if (templateWidth) {
      col.width = templateWidth;
    }

    if (templateStyle) {
      col.style = copyStyle(templateStyle);
    }
  }

  const shiftedMerges = originalMerges.map(ref => (
    shiftMergeRef(ref, insertCol, count)
  ));

  for (const ref of shiftedMerges) {
    try {
      sheet.mergeCells(ref);
    } catch {
      // overlapping merge — skip
    }
  }

  for (let i = 1; i <= count; i += 1) {
    const newCol = insertCol + i - 1;

    if (newCol === templateCol) {
      continue;
    }

    for (const ref of originalMerges) {
      const {
        r1,
        c1,
        r2,
        c2,
      } = parseMergeRef(ref);

      if (c1 !== c2 || c1 !== templateCol) {
        continue;
      }

      try {
        sheet.mergeCells(r1, newCol, r2, newCol);
      } catch {
        // skip
      }
    }
  }
}

/** 1행 시트 제목(A1:…) 병합·서식 복구 — 비고 열(noteCol)까지 포함 */
export function repairTitleRowMerge(sheet, noteCol) {
  const mergeEnd = noteCol;

  if (mergeEnd < 2) {
    return;
  }

  const row = sheet.getRow(1);
  const master = row.getCell(1);
  const refs = [...(sheet.model.merges ?? [])];

  for (const ref of refs) {
    if (ref.startsWith('A1:')) {
      try {
        sheet.unMergeCells(ref);
      } catch {
        // skip
      }
    }
  }

  try {
    sheet.mergeCells(1, 1, 1, mergeEnd);
  } catch {
    return;
  }

  for (let c = 2; c <= mergeEnd; c += 1) {
    row.getCell(c).style = copyStyle(master.style);
  }
}

/** 템플릿 M열 조건부 서식(PASS/FAIL 색)을 추가된 결과 열에도 복제 */
export function extendResultConditionalFormatting(
  sheet,
  resultCol,
  extraCols,
  firstRow = 5,
) {
  if (extraCols <= 0) {
    return;
  }

  const templateRules = sheet.conditionalFormattings?.find(cf => (
    cf.ref?.startsWith(colLetter(resultCol))
  ))?.rules ?? [];

  const passRule = templateRules.find(r => r.text === 'PASS');
  const failRule = templateRules.find(r => r.text === 'FAIL');

  const passStyle = passRule?.style ?? {
    font: {
      color: {
        argb: 'FF00B050',
      },
    },
  };
  const failStyle = failRule?.style ?? {
    font: {
      color: {
        argb: 'FFC00000',
      },
    },
  };

  for (let i = 1; i <= extraCols; i += 1) {
    const col = colLetter(resultCol + i);
    const ref = `${col}${firstRow}:${col}1048576`;

    sheet.addConditionalFormatting({
      ref,
      rules: [
        {
          type: 'containsText',
          operator: 'containsText',
          text: 'FAIL',
          priority: 2,
          style: failStyle,
        },
        {
          type: 'containsText',
          operator: 'containsText',
          text: 'PASS',
          priority: 3,
          style: passStyle,
        },
      ],
    });
  }
}

const RESULT_FONT_ARGB = {
  PASS: 'FF00B050',
  FAIL: 'FFC00000',
  'N/A': 'FF808080',
  BLOCK: 'FF808080',
};

/** 요약 시트 블록 복제 시 행 병합(헤더·제목)을 함께 복제 */
export function cloneWorksheetBlockMerges(
  sheet,
  srcStart,
  dstStart,
  srcEnd,
) {
  const rowOffset = dstStart - srcStart;
  const merges = [...(sheet.model.merges ?? [])];

  for (const ref of merges) {
    const {
      r1,
      c1,
      r2,
      c2,
    } = parseMergeRef(ref);

    if (r1 < srcStart || r2 > srcEnd) {
      continue;
    }

    try {
      sheet.mergeCells(
        r1 + rowOffset,
        c1,
        r2 + rowOffset,
        c2,
      );
    } catch {
      // skip overlap
    }
  }
}

export function applyResultCellDisplay(cell, resultText) {
  const text = resultText == null ? '' : String(resultText);
  cell.value = text;

  if (!text) {
    return;
  }

  const key = text.toUpperCase();
  const argb = RESULT_FONT_ARGB[key];

  if (!argb) {
    return;
  }

  const prev = cell.style ?? {};
  const font = {
    ...(prev.font ?? {}),
    color: {
      argb,
    },
  };

  cell.style = {
    ...prev,
    font,
  };
}
