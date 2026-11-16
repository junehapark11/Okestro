import {
  join,
  normalize,
} from 'node:path';

import {
  contrabassImageUploadRunFolderName,
  contrabassIndividualRunFolderName,
  contrabassIndividualXlsxFileName,
  runReportFolderName,
} from './report-names';

export const CONTRABASS_SUITE_VIDEO_DIR = 'contrabass-suite-video';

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

export function contrabassTcIdFromTestFile(
  testFile: string,
): string | undefined {
  const normalized = testFile.replaceAll(
    '\\',
    '/',
  );
  const match = normalized.match(
    /\/product\/contrabass\/(?:create|delete)\/[^/]+\/([^/]+)\.spec\.ts$/,
  );

  if (!match) {
    return undefined;
  }

  return match[1].replace(/^\d+_/, '').toUpperCase();
}

/** 이미지 업로드 전용 스펙 (한 파일에 004·010 두 test) */
export function isContrabassImageUploadSpecFile(
  testFile: string,
): boolean {
  return testFile
    .replaceAll('\\', '/')
    .includes('/10_INT-CON-004.spec.ts');
}

/** Contrabass 이미지 업로드 전용 spec (10_INT-CON-004) */
export function isContrabassImageUploadRun(
  testFile?: string,
): boolean {
  if (
    testFile
    && isContrabassImageUploadSpecFile(testFile)
  ) {
    return true;
  }

  const target = process.env.PW_CONTRABASS_MERGE_TARGET
    ?.replaceAll('\\', '/')
    .trim() ?? '';

  return isContrabassImageUploadSpecFile(target);
}

/** Contrabass 개별 TC 실행(런처 또는 단일 spec 타깃). 이미지 업로드는 제외 */
export function isContrabassIndividualRun(): boolean {
  if (isContrabassImageUploadRun()) {
    return false;
  }

  if (process.env.PW_INDIVIDUAL_SCENARIO === '1') {
    return true;
  }

  const target = process.env.PW_CONTRABASS_MERGE_TARGET
    ?.replaceAll('\\', '/')
    .trim() ?? '';

  return target.endsWith('.spec.ts');
}

function executionNetworkFromEnv(): string {
  return process.env.TEST_EXECUTION?.trim() ?? '';
}

export function contrabassModuleReportDir(
  testFile: string,
): string {
  const {
    rootDir,
    reportParts,
  } = scenarioReportParts(testFile);

  return join(
    rootDir,
    'report',
    'run',
    ...reportParts.slice(0, -1),
  );
}

/*
 * 스펙 경로에서 시나리오 리포트 디렉터리를 만듭니다.
 * Viola는 report/run/viola/{시나리오}/yymmddhhmmss[-{수행망}],
 * Contrabass 모듈 실행은 report/run/contrabass/{create|delete}/{스위트}/{stamp}-{망},
 * Contrabass 개별 TC는 report/run/.../{stamp}-{망}-INT-CON-xxx,
 * Contrabass 이미지 업로드는 report/run/.../{stamp}-IMAGE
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
  const network = executionNetworkFromEnv();
  let folder: string;

  if (isContrabassImageUploadRun()) {
    folder = contrabassImageUploadRunFolderName(stamp);
  } else if (isContrabassIndividualRun()) {
    const tcId = contrabassTcIdFromTestFile(testFile);

    folder = tcId
      ? contrabassIndividualRunFolderName(
        stamp,
        network,
        tcId,
      )
      : runReportFolderName(stamp, network);
  } else {
    folder = runReportFolderName(stamp, network);
  }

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

  if (product === 'contrabass' && isContrabassIndividualRun()) {
    const stamp = ensureRunStamp();
    const tcId = contrabassTcIdFromTestFile(testFile) ?? scenario;
    const fileName = contrabassIndividualXlsxFileName(
      tcId,
      executionNetworkFromEnv(),
      stamp,
    );

    return join(
      contrabassModuleReportDir(testFile),
      fileName,
    );
  }

  const fileName = product === 'viola' || product === 'contrabass'
    ? `${scenario}.xlsx`
    : `${scenario}-${reportTimestamp(at)}.xlsx`;

  return join(
    scenarioReportDir(testFile),
    fileName,
  );
}
