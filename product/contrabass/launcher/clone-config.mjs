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
import {
  MIGRATION_SAVE_ENV_LABEL as SAVE_ENV_LABEL,
  MIGRATION_SAVE_ONCE_LABEL as SAVE_ONCE_LABEL,
} from './migration-config.mjs';

/*
 * INT-CON-024 인스턴스 복제 설정(CLONE_CONSISTENT_SNAPSHOT: 일관성 보장 스냅샷 허용 'true'/'false').
 * 시나리오 선택 > 02_nova > "복제 관련 설정"에서 고르고, 이번 실행에만 쓰거나 .env(contrabass 구역)에 저장한다.
 * 화면 기본값이 ON이라 미설정이면 허용(ON)으로 실행하고, 생성을 막지 않는다.
 */

export const CLONE_SETTING_LABEL = '복제 관련 설정';

const CONSISTENT_ON_LABEL = '허용 (ON, 화면 기본값)';
const CONSISTENT_OFF_LABEL = '해제 (OFF)';
const STEP_TOTAL = 2;

/** "이번 실행에만 사용"으로 고른 값. 024가 들어간 다음 실행 한 번에 쓰고 비운다. */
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
  stdout.write(oneTimeClone
    ? '\n 📌 현재 복제 설정 (이번 실행에만 사용 - .env에 저장 안 됨)\n'
    : '\n 📌 현재 복제 설정\n');
  stdout.write(`   • INT-CON-024 일관성 보장 스냅샷 : ${color.magenta}${cloneConsistentSnapshotLabel(values)}${color.reset}\n`);
}

/**
 * 일관성 보장 스냅샷 허용 여부 → 저장 방식 선택.
 * 반환: 저장했으면 true, 취소(뒤로)면 BACK.
 */
export async function configureClone(input, showTitle, env, rootDir) {
  const printHeader = (step, label) => {
    showTitle();
    stdout.write(`\n▶ Nova ${CLONE_SETTING_LABEL} [${step}/${STEP_TOTAL}] ${label}\n`);
    printCloneSettings(env.values);
    stdout.write(`\n${color.yellow}※ 일부 장비(예: Hitachi SAN)에서는 일관성 보장 스냅샷이 동작하지 않거나 오류를 낼 수 있어 해제 후 사용해야 합니다.${color.reset}\n`);
  };

  let consistent;
  let step = 1;
  while (true) {
    if (step === 1) {
      const choice = await select(input, [CONSISTENT_ON_LABEL, CONSISTENT_OFF_LABEL], {
        showDivider: false,
        backLabel: '이전 메뉴로 돌아가기',
        backPosition: 'top',
        redraw: () => printHeader(1, '일관성 보장 스냅샷 허용'),
      });
      if (choice === BACK) return BACK;
      consistent = choice === CONSISTENT_OFF_LABEL ? 'false' : 'true';
      step = 2;
      continue;
    }

    const saveMode = await select(input, [SAVE_ONCE_LABEL, SAVE_ENV_LABEL], {
      showDivider: false,
      backLabel: '일관성 보장 스냅샷 선택으로 돌아가기',
      backPosition: 'top',
      redraw: () => printHeader(2, '저장 방식'),
    });
    if (saveMode === BACK) {
      step = 1;
      continue;
    }

    const updates = { CLONE_CONSISTENT_SNAPSHOT: consistent };
    showTitle();
    if (saveMode === SAVE_ENV_LABEL) {
      createEnvironmentManager(rootDir).updateEnv(updates, ['contrabass']);
      Object.assign(env.values, updates);
      oneTimeClone = undefined;
      stdout.write(`\n${color.green}✅ 복제 설정을 .env에 저장했습니다.${color.reset}\n`);
    } else {
      oneTimeClone = updates;
      stdout.write(`\n${color.green}✅ 복제 설정을 이번 실행에만 사용합니다. (.env는 바뀌지 않습니다)${color.reset}\n`);
    }
    printCloneSettings(env.values);
    await input.question('\n[Enter] 계속 진행');
    return true;
  }
}
