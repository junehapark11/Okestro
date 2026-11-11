const FILENAME_UNSAFE = /[\\/:*?"<>|]/g;

export function sanitizeReportNameSegment(
  label: string,
): string {
  return label.trim().replace(FILENAME_UNSAFE, '_');
}

/** report/run/.../{scen_name}/ 아래 실행 폴더 (캡처·video 등) */
export function runReportFolderName(
  runStamp: string,
  executionNetwork: string,
): string {
  const stamp = runStamp.trim();

  if (!/^\d{12}$/.test(stamp)) {
    return stamp;
  }

  const network = executionNetwork.trim();

  if (!network) {
    return stamp;
  }

  return `${stamp}-${sanitizeReportNameSegment(network)}`;
}

const CONTRABASS_INDIVIDUAL_XLSX_RE =
  /^(INT-CON-\d{3})-(.+)-(\d{12})\.xlsx$/i;
const CONTRABASS_INDIVIDUAL_FOLDER_RE =
  /^(\d{12})-(.+)-(INT-CON-\d{3})$/i;
const CONTRABASS_IMAGE_UPLOAD_FOLDER_RE = /^(\d{12})-IMAGE$/i;

/** Contrabass 이미지 업로드 실행 폴더: {stamp}-IMAGE */
export function contrabassImageUploadRunFolderName(
  runStamp: string,
): string {
  return `${runStamp.trim()}-IMAGE`;
}

export function isContrabassImageUploadRunFolder(
  entryName: string,
): boolean {
  return CONTRABASS_IMAGE_UPLOAD_FOLDER_RE.test(
    entryName.trim(),
  );
}

/** Contrabass 개별 TC 실행 폴더: {stamp}-{망}-INT-CON-xxx */
export function contrabassIndividualRunFolderName(
  runStamp: string,
  executionNetwork: string,
  tcId: string,
): string {
  const stamp = runStamp.trim();
  const network = sanitizeReportNameSegment(
    executionNetwork.trim() || '미지정',
  );
  const id = sanitizeReportNameSegment(
    tcId.trim().toUpperCase(),
  );

  return `${stamp}-${network}-${id}`;
}

/** Contrabass 개별 TC xlsx: INT-CON-021-{망}-261109164320.xlsx */
export function contrabassIndividualXlsxFileName(
  tcId: string,
  executionNetwork: string,
  runStamp: string,
): string {
  const id = sanitizeReportNameSegment(
    tcId.trim().toUpperCase(),
  );
  const network = sanitizeReportNameSegment(
    executionNetwork.trim() || '미지정',
  );
  const stamp = runStamp.trim();

  return `${id}-${network}-${stamp}.xlsx`;
}

export function parseContrabassIndividualXlsxFileName(
  fileName: string,
) {
  const match = fileName.trim().match(
    CONTRABASS_INDIVIDUAL_XLSX_RE,
  );

  if (!match) {
    return null;
  }

  return {
    tcId: match[1].toUpperCase(),
    network: match[2],
    stamp: match[3],
    fileName,
  };
}

export function isContrabassIndividualReportXlsxFileName(
  fileName: string,
): boolean {
  return CONTRABASS_INDIVIDUAL_XLSX_RE.test(
    fileName.trim(),
  );
}

/** 통합 결과서 merge(wizard) 후보에서 제외 — Contrabass 개별 TC xlsx 등 */
export function isIntegrationMergeExcludedRunXlsxFileName(
  fileName: string,
): boolean {
  return /^INT/i.test(fileName.trim());
}

export function isRunReportFolderEntry(
  entryName: string,
): boolean {
  return /^\d{12}$/.test(entryName)
    || /^\d{12}-.+$/.test(entryName);
}

/** merge xlsx 파일명용 12자리 stamp */
export function runStampFromReportFolder(
  folderName: string,
): string {
  const trimmed = folderName.trim();
  const individualNew = trimmed.match(
    CONTRABASS_INDIVIDUAL_FOLDER_RE,
  );

  if (individualNew) {
    return individualNew[1];
  }

  const imageUpload = trimmed.match(
    CONTRABASS_IMAGE_UPLOAD_FOLDER_RE,
  );

  if (imageUpload) {
    return imageUpload[1];
  }

  const legacyIndividual = trimmed.match(
    /^INT-CON-\d{3}-(\d{12})$/i,
  );

  if (legacyIndividual) {
    return legacyIndividual[1];
  }

  const match = trimmed.match(/^(\d{12})/);

  return match?.[1] ?? trimmed;
}

export function mergedScenarioReportFileName(
  scenarioName: string,
  executionNetwork: string,
  runStamp: string,
): string {
  const network = sanitizeReportNameSegment(
    executionNetwork || '미지정',
  );
  const stamp = runStamp.trim();

  return `${scenarioName}-${network}-${stamp}.xlsx`;
}

/** 통합 xlsx: {scen_name}-{망}-{stamp}.xlsx */
export function parseContrabassIntegratedXlsxFileName(
  fileName: string,
  scenarioName: string,
) {
  const prefix = `${scenarioName}-`;

  if (!fileName.startsWith(prefix)) {
    return null;
  }

  const rest = fileName.slice(prefix.length);
  const match = rest.match(/^(.+)-(\d{12})\.xlsx$/);

  if (!match) {
    return null;
  }

  return {
    scenarioName,
    network: match[1],
    stamp: match[2],
    fileName,
  };
}

/** yymmddhhmmss 문자열 stamp 비교 */
export function compareContrabassRunStamp(
  left: string,
  right: string,
): number {
  const a = left.trim();
  const b = right.trim();

  if (a === b) {
    return 0;
  }

  return a < b ? -1 : 1;
}

/** 스위트 폴더({scen_name}) 또는 스탬프 폴더에 있는 merge 결과 xlsx */
export function isMergedScenarioReportFileName(
  fileName: string,
): boolean {
  if (isIntegrationMergeExcludedRunXlsxFileName(fileName)) {
    return false;
  }

  const match = fileName.match(
    /^(.+)-(\d{12})\.xlsx$/,
  );

  if (!match) {
    return false;
  }

  if (isContrabassIndividualReportXlsxFileName(fileName)) {
    return false;
  }

  const prefix = match[1];

  if (isLegacyContrabassModuleMergeFileName(fileName)) {
    return true;
  }

  return prefix.includes('-');
}

export function isLegacyContrabassModuleMergeFileName(
  fileName: string,
): boolean {
  return /^\d+\.[A-Za-z]+-\d{12}\.xlsx$/.test(fileName);
}

/** 스탬프 폴더 안 TC 단위 xlsx (merge 소스) */
export function isTcStepsXlsxInRunDir(
  fileName: string,
): boolean {
  if (!fileName.endsWith('.xlsx')) {
    return false;
  }

  if (fileName.startsWith('~$')) {
    return false;
  }

  if (isLegacyContrabassModuleMergeFileName(fileName)) {
    return false;
  }

  if (isMergedScenarioReportFileName(fileName)) {
    return false;
  }

  if (isContrabassIndividualReportXlsxFileName(fileName)) {
    return false;
  }

  return true;
}
