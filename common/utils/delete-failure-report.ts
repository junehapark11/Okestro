export type ResourceFailure = {
  name: string;
  detail: string;
};

/** `리소스이름 | 오류 내용` 한 줄 */
export function formatResourceFailureLine(
  name: string,
  detail: string,
): string {
  const trimmedName = name.trim();
  const trimmedDetail = detail.trim();
  const barePrefix = new RegExp(
    `^[^\\n]*"${escapeRegExp(trimmedName)}"\\s*:\\s*`,
    'u',
  );

  const message = trimmedDetail.replace(barePrefix, '').trim() || trimmedDetail;
  return `${trimmedName} | ${message}`;
}

export function formatResourceFailureReport(
  failures: readonly ResourceFailure[],
): string {
  return failures
    .map(failure => formatResourceFailureLine(failure.name, failure.detail))
    .join('\n');
}

export function mergeFailureReportLines(
  earlier: string,
  later: string,
): string {
  const lines = [
    ...splitFailureReportLines(earlier),
    ...splitFailureReportLines(later),
  ];
  return [...new Set(lines)].join('\n');
}

export function splitFailureReportLines(text: string | undefined): string[] {
  if (!text?.trim()) {
    return [];
  }

  return text
    .split(/\r?\n/)
    .map(line => line.trim())
    .filter(Boolean);
}

/*
 * Contrabass 삭제 실패 Error.message 를
 * `리소스 | 오류` 여러 줄 형식으로 맞춥니다.
 */
export function normalizeDeleteFailureReport(
  reason: string,
): string | undefined {
  const lines = reason
    .split(/\r?\n/)
    .map(line => line.trim())
    .filter(Boolean);

  if (lines.length === 0) {
    return undefined;
  }

  const reportLines = lines.filter(line => isResourceFailureLine(line));

  if (reportLines.length === lines.length) {
    return reportLines.join('\n');
  }

  const bullets = lines
    .filter(line => line.startsWith('- '))
    .map(line => line.slice(2).trim());

  if (bullets.length > 0) {
    return bullets
      .map(line => {
        const separator = line.indexOf(': ');
        if (separator === -1) {
          return line;
        }

        const name = line.slice(0, separator).trim();
        const detail = line.slice(separator + 2).trim();
        return formatResourceFailureLine(name, detail);
      })
      .join('\n');
  }

  if (lines.length === 1 && isResourceFailureLine(lines[0])) {
    return lines[0];
  }

  return undefined;
}

function isResourceFailureLine(line: string): boolean {
  const separator = line.indexOf(' | ');
  if (separator <= 0) {
    return false;
  }

  const name = line.slice(0, separator).trim();
  const detail = line.slice(separator + 3).trim();
  return Boolean(name && detail);
}

function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}
