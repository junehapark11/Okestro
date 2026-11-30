import {
  stdout,
} from 'node:process';

import {
  createEnvironmentManager,
} from '../../../common/env/env-config.mjs';
import {
  BACK,
  select,
} from '../../../common/utils/menu.mjs';
import {
  color,
} from '../../../common/utils/ui.mjs';

/*
 * INT-CON-024 인스턴스 복제 설정(CLONE_CONSISTENT_SNAPSHOT: 일관성 보장 스냅샷 허용 'true'/'false').
 * 시나리오 선택 > 02_nova > "복제 관련 설정"에서 고르고 .env(contrabass 구역)에 저장한다.
 * 화면 기본값이 ON이라 미설정이면 허용(ON)으로 실행하고, 생성을 막지 않는다.
 */

export const CLONE_SETTING_LABEL = '복제 관련 설정';

const CONSISTENT_ON_LABEL = '허용 (ON, 화면 기본값)';
const CONSISTENT_OFF_LABEL = '해제 (OFF)';
const STEP_TOTAL = 1;

/** 예전 "이번 실행에만 사용" 값. 저장 방식 단계를 없애 항상 비어 있다(index.mjs 호환용으로 함수만 남김). */
let oneTimeClone;

export function effectiveCloneValues(values) {
  return oneTimeClone ? { ...values, ...oneTimeClone } : values;
}

export function consumeOneTimeClone() {
  const values = oneTimeClone ?? {};
  oneTimeClone = undefined;
  return values;
}

/** 생성 전체, 02_nova 전체, INT-CON-024 개별 실행에 복제(024)가 포함된다. */
export function includesClone(targets) {
  return targets.some(target => (
    target === 'product/contrabass/create'
    || target === 'product/contrabass/create/02_nova'
    || /\/02_nova\/\d+_INT-CON-024\.spec\.ts$/.test(target)
  ));
}

/** 미설정이면 화면 기본값(ON)으로 본다. */
export function cloneConsistentSnapshotLabel(values) {
  const value = effectiveCloneValues(values).CLONE_CONSISTENT_SNAPSHOT?.trim().toLowerCase();
  return value === 'false' ? '해제 (OFF)' : value === 'true' ? '허용 (ON)' : '허용 (ON, 미설정 - 화면 기본값)';
}

export function printCloneSettings(values) {
  stdout.write('\n 📌 현재 복제 설정\n');
  stdout.write(`   • INT-CON-024 일관성 보장 스냅샷 : ${color.magenta}${cloneConsistentSnapshotLabel(values)}${color.reset}\n`);
}

/**
 * 일관성 보장 스냅샷 허용 여부를 고르고 항상 .env에 저장한다(2026-11-27 사용자 요청: 저장 방식 단계 제거).
 * 반환: 저장했으면 true, 취소(뒤로)면 BACK.
 */
export async function configureClone(input, showTitle, env, rootDir) {
  const printHeader = (step, label) => {
    showTitle();
    stdout.write(`\n▶ Nova ${CLONE_SETTING_LABEL} [${step}/${STEP_TOTAL}] ${label}\n`);
    printCloneSettings(env.values);
    stdout.write(`\n${color.yellow}※ 일부 장비(예: Hitachi SAN)에서는 일관성 보장 스냅샷이 동작하지 않거나 오류를 낼 수 있어 해제 후 사용해야 합니다.${color.reset}\n`);
  };

  const choice = await select(input, [CONSISTENT_ON_LABEL, CONSISTENT_OFF_LABEL], {
    showDivider: false,
    backLabel: '이전 메뉴로 돌아가기',
    backPosition: 'top',
    redraw: () => printHeader(1, '일관성 보장 스냅샷 허용'),
  });
  if (choice === BACK) return BACK;

  const updates = { CLONE_CONSISTENT_SNAPSHOT: choice === CONSISTENT_OFF_LABEL ? 'false' : 'true' };
  showTitle();
  createEnvironmentManager(rootDir).updateEnv(updates, ['contrabass']);
  Object.assign(env.values, updates);
  oneTimeClone = undefined;
  stdout.write(`\n${color.green}✅ 복제 설정을 .env에 저장했습니다.${color.reset}\n`);
  printCloneSettings(env.values);
  await input.question('\n[Enter] 계속 진행');
  return true;
}
