import {
  join,
  normalize,
} from 'node:path';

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
 * Viola는 report/run/viola/{시나리오}/yymmddhhmmss,
 * Contrabass는 report/run/contrabass/{create|delete}/{스위트}/yymmddhhmmss 에 모읍니다.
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
        violaRunStamp(testFile),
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

function reportTimestamp(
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

function violaRunStamp(testFile: string) {
  const cached = violaRunStampByFile.get(testFile);

  if (cached) {
    return cached;
  }

  /*
   * 리소스 이름에 쓰는 RUN_STAMP와 리포트 폴더명을 맞춥니다.
   * 둘 중 먼저 만들어진 쪽의 값을 process.env.RUN_STAMP로 공유합니다.
   */
  const fromEnv = process.env.RUN_STAMP?.trim();
  const stamp = fromEnv || reportTimestamp();

  if (!fromEnv) {
    process.env.RUN_STAMP = stamp;
  }

  violaRunStampByFile.set(testFile, stamp);

  return stamp;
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
