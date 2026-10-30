import {
  join,
  normalize,
} from 'node:path';

import {
  runReportFolderName,
} from './report-names';

export function isViolaResourceDeleteTest(
  testFile: string,
): boolean {
  return testFile.replaceAll(
    '\\',
    '/',
  ).includes('/product/viola/viola-common/delete/delete.spec.ts');
}

function scenarioReportParts(
  testFile: string,
) {
  const normalized = testFile.replaceAll(
    '\\',
    '/',
  );
  const violaDeleteMatch = normalized.match(
    /^(.*)\/product\/viola\/viola-common\/delete\/delete\.spec\.ts$/,
  );
  const contrabassMatch = normalized.match(
    /^(.*)\/product\/(contrabass)\/(create|delete)\/([^/]+)\/([^/]+)\.spec\.ts$/,
  );
  const match = normalized.match(
    /^(.*)\/product\/([^/]+)\/([^/]+)\//,
  );

  if (violaDeleteMatch) {
    return {
      rootDir: normalize(violaDeleteMatch[1]),
      product: 'viola',
      scenario: '리소스 삭제',
      reportParts: [
        'viola',
        '리소스 삭제',
      ],
    };
  }

  if (contrabassMatch) {
    const scenario = contrabassMatch[5]
      .replace(/^\d+_/, '');

    return {
      rootDir: normalize(contrabassMatch[1]),
      product: contrabassMatch[2],
      scenario,
      reportParts: [
        contrabassMatch[2],
        contrabassMatch[3],
        contrabassMatch[4],
        scenario,
      ],
    };
  }

  return {
    rootDir: match?.[1]
      ? normalize(match[1])
      : process.cwd(),
    product: match?.[2] ?? 'unknown',
    scenario: match?.[3] ?? 'unknown',
    reportParts: [
      match?.[2] ?? 'unknown',
      match?.[3] ?? 'unknown',
    ],
  };
}

/*
 * 스펙 경로에서 시나리오 리포트 디렉터리를 만듭니다.
 * Viola는 report/run/viola/{시나리오}/yymmddhhmmss[-{수행망}],
 * Contrabass는 report/run/contrabass/{create|delete}/{스위트}/yymmddhhmmss[-{수행망}] 에 모읍니다.
 */
export function scenarioReportDir(
  testFile: string,
) {
  const {
    rootDir,
    product,
    reportParts,
  } = scenarioReportParts(testFile);
  const folderParts = product === 'contrabass'
    ? reportParts.slice(0, -1)
    : reportParts;
  const parts = product === 'viola' || product === 'contrabass'
    ? [
        ...folderParts,
        runSessionFolderForTest(testFile),
      ]
    : reportParts;

  return join(
    rootDir,
    'report',
    'run',
    ...parts,
  );
}

const violaRunStampByFile = new Map<string, string>();

export function reportTimestamp(
  date = new Date(),
) {
  const year = String(date.getFullYear()).slice(-2);
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const day = String(date.getDate()).padStart(2, '0');
  const hour = String(date.getHours()).padStart(2, '0');
  const minute = String(date.getMinutes()).padStart(2, '0');
  const second = String(date.getSeconds()).padStart(2, '0');

  return `${year}${month}${day}${hour}${minute}${second}`;
}

/*
 * 한 번 실행의 리포트 폴더는 모듈 안 TC가 같은 시각 폴더를 씁니다.
 * 워커가 테스트마다 다시 떠도 부모 프로세스가 넣어 둔 값을 그대로 씁니다.
 */
export function ensureRunStamp() {
  const existing = process.env.RUN_STAMP?.trim();

  if (existing) {
    return existing;
  }

  const stamp = reportTimestamp();
  process.env.RUN_STAMP = stamp;
  return stamp;
}

function runSessionFolderForTest(testFile: string) {
  const cached = violaRunStampByFile.get(testFile);

  if (cached) {
    return cached;
  }

  const stamp = ensureRunStamp();
  const folder = runReportFolderName(
    stamp,
    process.env.PW_EXECUTION_NETWORK?.trim() ?? '',
  );
  violaRunStampByFile.set(testFile, folder);
  return folder;
}

export function stepsXlsxPath(
  testFile: string,
  at = new Date(),
) {
  const {
    product,
    scenario,
  } = scenarioReportParts(testFile);
  const fileName = product === 'viola' || product === 'contrabass'
    ? `${scenario}.xlsx`
    : `${scenario}-${reportTimestamp(at)}.xlsx`;

  return join(
    scenarioReportDir(testFile),
    fileName,
  );
}
