const FILENAME_UNSAFE = /[\\/:*?"<>|]/g;

export function sanitizeReportNameSegment(label) {
  return String(label).trim().replace(FILENAME_UNSAFE, '_');
}

export function runReportFolderName(
  runStamp,
  executionNetwork,
) {
  const stamp = String(runStamp).trim();

  if (!/^\d{12}$/.test(stamp)) {
    return stamp;
  }

  const network = String(executionNetwork ?? '').trim();

  if (!network) {
    return stamp;
  }

  return `${stamp}-${sanitizeReportNameSegment(network)}`;
}

export function isRunReportFolderEntry(entryName) {
  return /^\d{12}$/.test(entryName)
    || /^\d{12}-.+$/.test(entryName);
}

export function runStampFromReportFolder(folderName) {
  const match = String(folderName).match(/^(\d{12})/);

  return match?.[1] ?? String(folderName).trim();
}

export function mergedScenarioReportFileName(
  scenarioName,
  executionNetwork,
  runStamp,
) {
  const network = sanitizeReportNameSegment(
    executionNetwork || '미지정',
  );
  const stamp = String(runStamp).trim();

  return `${scenarioName}-${network}-${stamp}.xlsx`;
}

export function isLegacyContrabassModuleMergeFileName(
  fileName,
) {
  return /^\d+\.[A-Za-z]+-\d{12}\.xlsx$/.test(fileName);
}

export function isMergedScenarioReportFileName(
  fileName,
) {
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

export function isTcStepsXlsxInRunDir(
  fileName,
) {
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
