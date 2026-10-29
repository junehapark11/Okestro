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
  const match = folderName.match(/^(\d{12})/);

  return match?.[1] ?? folderName.trim();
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

/** 스위트 폴더({scen_name}) 또는 스탬프 폴더에 있는 merge 결과 xlsx */
export function isMergedScenarioReportFileName(
  fileName: string,
): boolean {
  const match = fileName.match(
    /^(.+)-(\d{12})\.xlsx$/,
  );

  if (!match) {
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

  return true;
}
