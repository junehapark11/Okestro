import { readFileSync } from 'node:fs';
import { mkdir } from 'node:fs/promises';
import { dirname } from 'node:path';

import ExcelJS, {
  type FillPattern,
} from 'exceljs';

export type StepResultRow = {
  testTitle: string;
  tcId: string;
  tcName: string;
  result: 'pass' | 'fail' | 'N/A';
  error?: string;
};

export type PlannedStep = {
  tcId: string;
  tcName: string;
  displayId: string;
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

const naFill: FillPattern = {
  type: 'pattern',
  pattern: 'solid',
  fgColor: { argb: 'FFD9D9D9' },
};

const headerFill: FillPattern = {
  type: 'pattern',
  pattern: 'solid',
  fgColor: { argb: 'FF1F4E79' },
};

/*
 * spec의 runStep 제목에서 리포트에 넣을 TC 목록을 뽑습니다.
 * 실행되지 않은 항목을 N/A로 채울 때 사용합니다.
 */
export function plannedStepsFromSpec(
  file: string,
): PlannedStep[] {
  let source = '';

  try {
    source = readFileSync(file, 'utf8');
  } catch {
    return [];
  }

  const constants = new Map<string, string>();

  for (const match of source.matchAll(
    /const\s+([A-Z_][A-Z0-9_]*)\s*=\s*(['"`])([^'"`]+)\2/g,
  )) {
    constants.set(match[1], match[3]);
  }

  const planned: PlannedStep[] = [];
  const seen = new Set<string>();

  for (const match of source.matchAll(
    /runStep\(\s*(?:([A-Z_][A-Z0-9_]*)|(['"`])([^'"`]+)\2)/g,
  )) {
    const title = match[1]
      ? constants.get(match[1])
      : match[3];

    if (!title) {
      continue;
    }

    const {
      tcId,
      tcName,
    } = parseStepTitle(title);

    if (!isReportableTcStep(tcId, tcName)) {
      continue;
    }

    const normalizedId = tcId.trim().toUpperCase().replace(/_/g, '-');

    if (seen.has(normalizedId)) {
      continue;
    }

    seen.add(normalizedId);
    planned.push({
      tcId: normalizedId,
      displayId: tcId.trim(),
      tcName,
    });
  }

  return planned;
}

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

    const resultStyle = row.result === 'pass'
      ? {
        fill: passFill,
        color: 'FF006100',
      }
      : row.result === 'N/A'
        ? {
          fill: naFill,
          color: 'FF595959',
        }
        : {
          fill: failFill,
          color: 'FF9C0006',
        };

    resultCell.fill = resultStyle.fill;
    resultCell.font = {
      bold: true,
      color: {
        argb: resultStyle.color,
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
