export type DeleteFailure = {
  name: string;
  detail: string;
};

/** 첫 줄만 FAILED_STEP와 종료 요약에 남는다. 건수는 그 TC에서 실패한 리소스 수다. */
export function deleteFailuresError(failures: readonly DeleteFailure[], note?: string): Error {
  const summary = `삭제 실패 ${failures.length}건: ${failures.map(failure => failure.name).join(', ')}`;
  const details = failures.map(failure => `${failure.name}: ${failure.detail}`).join('\n- ');
  return new Error(note ? `${summary}\n${note}\n- ${details}` : `${summary}\n- ${details}`);
}
