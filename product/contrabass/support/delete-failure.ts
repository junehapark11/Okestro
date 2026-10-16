export type DeleteFailure = {
  name: string;
  detail: string;
};

/** 종료 요약은 첫 줄만 남기므로, 실패 종류를 앞에 둔다. */
export function classifyDeleteFailure(detail: string): string {
  if (/건너뜁니다|건너뜀/.test(detail)) return '앞 단계 실패로 건너뜀';
  if (/화면 목록에 남아|화면 목록에서 행이 사라지지|화면에서 행이 사라지지/.test(detail)) {
    return '화면에서 행이 사라지지 않음';
  }
  if (/element\(s\) not found|toBeVisible|locator|찾지 못했|확인 팝업/i.test(detail)) {
    return '화면 요소를 찾지 못함';
  }
  if (/목록 API를 .*확인하지|목록 API 요청이 실패|목록 API가 일시적|목록 API returnCode|목록 API 응답에|목록 API 네트워크|읽지 못했/.test(detail)) {
    return '조회 실패';
  }
  if (/Timeout|exceeded|시간 초과/i.test(detail)) return '화면에서 삭제 확인 시간 초과';
  return '삭제 실패';
}

export function deleteFailuresError(failures: readonly DeleteFailure[], note?: string): Error {
  const groups = new Map<string, string[]>();
  for (const failure of failures) {
    const kind = classifyDeleteFailure(failure.detail);
    const names = groups.get(kind) ?? [];
    names.push(failure.name);
    groups.set(kind, names);
  }
  const summary = [...groups]
    .map(([kind, names]) => `${kind}: ${names.join(', ')}`)
    .join(' / ');
  const details = failures.map(failure => `${failure.name}: ${failure.detail}`).join('\n- ');
  return new Error(note ? `${summary}\n${note}\n- ${details}` : `${summary}\n- ${details}`);
}
