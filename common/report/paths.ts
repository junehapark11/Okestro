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
  const contrabassMatch = normalized.match(
    /^(.*)\/product\/(contrabass)\/(create|delete)\/([^/]+)\/([^/]+)\.spec\.ts$/,
  );
  const match = normalized.match(
    /^(.*)\/product\/([^/]+)\/([^/]+)\//,
  );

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
 * product/viola/s1/s1.spec.ts → report/viola/s1
 */
export function scenarioReportDir(
  testFile: string,
) {
  const {
    rootDir,
    reportParts,
  } = scenarioReportParts(testFile);

  return join(
    rootDir,
    'report',
    ...reportParts,
  );
}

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

export function stepsXlsxPath(
  testFile: string,
  at = new Date(),
) {
  const {
    rootDir,
    reportParts,
    scenario,
  } = scenarioReportParts(testFile);

  return join(
    rootDir,
    'report',
    ...reportParts,
    `${scenario}-${reportTimestamp(at)}.xlsx`,
  );
}
