import { mkdir } from 'node:fs/promises';
import { dirname } from 'node:path';

import ExcelJS, {
  type FillPattern,
} from 'exceljs';

export type StepResultRow = {
  testTitle: string;
  tcId: string;
  tcName: string;
  result: 'pass' | 'fail';
  error?: string;
};

export function parseStepTitle(
  title: string,
) {
  const indent = title.match(/^\s*/)?.[0] ?? '';
  const trimmed = title.trim();
  const separator = trimmed.indexOf('|');

  if (separator === -1) {
    return {
      tcId: '',
      tcName: `${indent}${trimmed}`,
    };
  }

  return {
    tcId: `${indent}${trimmed.slice(0, separator).trim()}`,
    tcName: trimmed.slice(separator + 1).trim(),
  };
}

/*
 * 리포트/실행 결과 COUNT에 넣을 TC인지 확인합니다.
 * "- | 정리"처럼 tc_id 형식만 흉내 낸 runStep은 제외합니다.
 */
export function isReportableTcStep(
  tcId: string,
  tcName: string,
) {
  if (!tcId.trim() || !tcName.trim()) {
    return false;
  }

  return /^(?:INT[-_](?:VLA|CON)[-_]\d+|DEL-\d+)$/i.test(
    tcId.trim(),
  );
}

const passFill: FillPattern = {
  type: 'pattern',
  pattern: 'solid',
  fgColor: { argb: 'FFC6EFCE' },
};

const failFill: FillPattern = {
  type: 'pattern',
  pattern: 'solid',
  fgColor: { argb: 'FFFFC7CE' },
};

const headerFill: FillPattern = {
  type: 'pattern',
  pattern: 'solid',
  fgColor: { argb: 'FF1F4E79' },
};

export async function writeStepsXlsx(
  filePath: string,
  rows: StepResultRow[],
) {
  const workbook = new ExcelJS.Workbook();
  const sheet = workbook.addWorksheet(
    'Test Steps',
    {
      views: [
        {
          state: 'frozen',
          ySplit: 1,
        },
      ],
    },
  );

  sheet.columns = [
    {
      header: '테스트',
      key: 'testTitle',
      width: 28,
    },
    {
      header: 'tc_id',
      key: 'tcId',
      width: 18,
    },
    {
      header: 'tc_name',
      key: 'tcName',
      width: 48,
    },
    {
      header: '결과',
      key: 'result',
      width: 10,
    },
    {
      header: '에러',
      key: 'error',
      width: 80,
    },
  ];

  const header = sheet.getRow(1);
  header.font = {
    bold: true,
    color: { argb: 'FFFFFFFF' },
  };
  header.fill = headerFill;
  header.alignment = {
    vertical: 'middle',
  };

  for (const row of rows) {
    const added = sheet.addRow({
      testTitle: row.testTitle,
      tcId: row.tcId,
      tcName: row.tcName,
      result: row.result,
      error: row.error ?? '',
    });
    const resultCell = added.getCell(
      'result',
    );

    resultCell.fill =
      row.result === 'pass'
        ? passFill
        : failFill;
    resultCell.font = {
      bold: true,
      color: {
        argb:
          row.result === 'pass'
            ? 'FF006100'
            : 'FF9C0006',
      },
    };
    added.alignment = {
      vertical: 'middle',
      wrapText: true,
    };
  }

  sheet.autoFilter = {
    from: 'A1',
    to: 'E1',
  };

  await mkdir(dirname(filePath), {
    recursive: true,
  });
  await workbook.xlsx.writeFile(filePath);
}
