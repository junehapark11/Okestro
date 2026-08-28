export function isSuccessfulReturnCode(value: unknown): boolean {
  if (value === undefined) return true;

  const normalized = typeof value === 'string' && value.trim() !== ''
    ? Number(value)
    : value;

  return typeof normalized === 'number'
    && Number.isInteger(normalized)
    && (normalized === 0 || (normalized >= 200 && normalized < 300));
}
