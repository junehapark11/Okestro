const FILENAME_UNSAFE = /[\\/:*?"<>|]/g;

export function sanitizeReportNameSegment(label) {
  return String(label).trim().replace(FILENAME_UNSAFE, '_');
}

const CONTRABASS_INDIVIDUAL_XLSX_RE =
  /^(INT-CON-\d{3})-(.+)-(\d{12})\.xlsx$/i;
const CONTRABASS_INDIVIDUAL_FOLDER_RE =
  /^(\d{12})-(.+)-(INT-CON-\d{3})$/i;
const CONTRABASS_IMAGE_UPLOAD_FOLDER_RE = /^(\d{12})-IMAGE$/i;

export function contrabassImageUploadRunFolderName(runStamp) {
  return `${String(runStamp).trim()}-IMAGE`;
}

export function isContrabassImageUploadRunFolder(entryName) {
  return CONTRABASS_IMAGE_UPLOAD_FOLDER_RE.test(
    String(entryName).trim(),
  );
}

export function contrabassIndividualRunFolderName(
  runStamp,
  executionNetwork,
  tcId,
) {
  const stamp = String(runStamp).trim();
  const network = sanitizeReportNameSegment(
    String(executionNetwork).trim() || '미지정',
  );
  const id = sanitizeReportNameSegment(
    String(tcId).trim().toUpperCase(),
  );

  return `${stamp}-${network}-${id}`;
}

export function contrabassIndividualXlsxFileName(
  tcId,
  executionNetwork,
  runStamp,
) {
  const id = sanitizeReportNameSegment(
    String(tcId).trim().toUpperCase(),
  );
  const network = sanitizeReportNameSegment(
    String(executionNetwork).trim() || '미지정',
  );
  const stamp = String(runStamp).trim();

  return `${id}-${network}-${stamp}.xlsx`;
}

export function parseContrabassIndividualXlsxFileName(fileName) {
  const match = String(fileName).trim().match(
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

export function isContrabassIndividualReportXlsxFileName(fileName) {
  return CONTRABASS_INDIVIDUAL_XLSX_RE.test(
    String(fileName).trim(),
  );
}

export function isIntegrationMergeExcludedRunXlsxFileName(fileName) {
  return /^INT/i.test(String(fileName).trim());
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
  const trimmed = String(folderName).trim();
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

  if (isContrabassIndividualReportXlsxFileName(fileName)) {
    return false;
  }

  return true;
}
