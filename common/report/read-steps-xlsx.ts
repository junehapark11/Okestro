import ExcelJS from 'exceljs';

import {
  type StepResultRow,
} from './write-steps-xlsx';

function cellText(
  value: ExcelJS.CellValue,
) {
  if (value == null) {
    return '';
  }

  if (
    typeof value === 'object'
    && 'richText' in value
    && Array.isArray(value.richText)
  ) {
    return value.richText
      .map(part => part.text)
      .join('');
  }

  return String(value);
}

export async function readStepsXlsx(
  filePath: string,
) {
  const workbook = new ExcelJS.Workbook();
  await workbook.xlsx.readFile(filePath);
  const sheet = workbook.getWorksheet('Test Steps')
    ?? workbook.worksheets[0];

  if (!sheet) {
    return [];
  }

  const rows: StepResultRow[] = [];

  sheet.eachRow((row, rowNumber) => {
    if (rowNumber === 1) {
      return;
    }

    const result = cellText(
      row.getCell(4).value,
    ).toLowerCase();

    rows.push({
      testTitle: cellText(row.getCell(1).value),
      tcId: cellText(row.getCell(2).value),
      tcName: cellText(row.getCell(3).value),
      result: result === 'pass' || result === 'fail'
        ? result
        : 'fail',
      error: cellText(row.getCell(5).value) || undefined,
    });
  });

  return rows;
}
