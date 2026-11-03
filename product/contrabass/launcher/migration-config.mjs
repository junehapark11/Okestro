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
 * 02_nova 마이그레이션 설정(INT-CON-028·047).
 * 시나리오 선택 > 02_nova > "마이그레이션 관련 설정"에서 고르고 .env(contrabass 구역)에 저장한다.
 */

export const NOVA_MIGRATION_SETTING_LABEL = '마이그레이션 관련 설정';

export const MIGRATION_TARGET_AUTO_LABEL = 'CPU·메모리 사용량이 가장 낮은 호스트로 자동 이동';

export const SHARED_STORAGE_MIGRATION_LABEL = '공유 스토리지 환경 - 블록 마이그레이션 사용 안 함';
export const LOCAL_DISK_MIGRATION_LABEL = '로컬 디스크 환경 - 블록 마이그레이션 사용';

const STORAGE_NOTICE = '  - 공유 스토리지(Ceph, NFS 등): 블록 마이그레이션 사용 안 함 / 호스트 로컬 디스크: 사용';
const STEP_TOTAL = 4;

export const MIGRATION_SAVE_ONCE_LABEL = '이번 실행에만 사용 (.env에 저장 안 함)';
export const MIGRATION_SAVE_ENV_LABEL = '.env에 저장해 계속 사용';

/*
 * "이번 실행에만 사용"으로 고른 값. 런처 세션 메모리에만 두고,
 * 028·047이 들어간 다음 실행 한 번에 쓰고 비운다(consumeOneTimeNovaMigration).
 */
let oneTimeMigration;

/** .env 값 위에 "이번 실행에만 사용" 값을 덮은 실제 적용 값. */
export function effectiveNovaMigrationValues(values) {
  return oneTimeMigration ? { ...values, ...oneTimeMigration } : values;
}

/** 이번 실행에 넘길 1회용 값을 꺼내고 비운다. 없으면 빈 객체. */
export function consumeOneTimeNovaMigration() {
  const values = oneTimeMigration ?? {};
  oneTimeMigration = undefined;
  return values;
}

/** 생성 전체, 02_nova 전체, INT-CON-047 개별 실행에 다중 마이그레이션(047)이 포함된다. */
export function includesMultiMigration(targets) {
  return targets.some(target => (
    target === 'product/contrabass/create'
    || target === 'product/contrabass/create/02_nova'
    || /\/02_nova\/\d+_INT-CON-047\.spec\.ts$/.test(target)
  ));
}

/** 생성 전체, 02_nova 전체, INT-CON-028 개별 실행에 Live/Cold 마이그레이션(028)이 포함된다. */
export function includesLiveMigration(targets) {
  return targets.some(target => (
    target === 'product/contrabass/create'
    || target === 'product/contrabass/create/02_nova'
    || /\/02_nova\/\d+_INT-CON-028\.spec\.ts$/.test(target)
  ));
}

const NOVA_MIGRATION_KEYS = ['PW_MIGRATION_TARGET_HOST', 'PW_MIGRATION_BLOCK', 'TEST_LIVE_BLOCK_MIGRATION'];
const NOT_CONFIGURED_LABEL = '(미설정)';

/** .env에 마이그레이션 설정 3개가 모두 있는지 본다. 이동 호스트는 빈 값(자동)도 설정한 것으로 본다. */
export function isNovaMigrationConfigured(values) {
  return NOVA_MIGRATION_KEYS.every(key => values[key] !== undefined);
}

/** 현재 .env 값 기준 마이그레이션 설정 요약(화면 표시용). */
export function novaMigrationSummary(values) {
  const show = (key, format) => (values[key] === undefined ? NOT_CONFIGURED_LABEL : format(values[key]));
  return {
    targetHost: show('PW_MIGRATION_TARGET_HOST', value => value.trim() || MIGRATION_TARGET_AUTO_LABEL),
    block: show('PW_MIGRATION_BLOCK', value => (value === '1' ? '사용' : '사용 안 함')),
    liveBlock: show('TEST_LIVE_BLOCK_MIGRATION', value => (value.trim().toLowerCase() === 'true' ? '사용' : '사용 안 함')),
  };
}

export function printNovaMigrationSettings(values) {
  const summary = novaMigrationSummary(effectiveNovaMigrationValues(values));
  stdout.write(oneTimeMigration
    ? '\n 📌 현재 마이그레이션 설정 (이번 실행에만 사용 - .env에 저장 안 됨)\n'
    : '\n 📌 현재 마이그레이션 설정\n');
  stdout.write(`   • INT-CON-047 이동 호스트          : ${color.magenta}${summary.targetHost}${color.reset}\n`);
  stdout.write(`   • INT-CON-047 블록 마이그레이션    : ${color.magenta}${summary.block}${color.reset}\n`);
  stdout.write(`   • INT-CON-028 Live 블록 마이그레이션 : ${color.magenta}${summary.liveBlock}${color.reset}\n`);
}

/**
 * 047 이동 호스트 → 047 블록 마이그레이션 → 028 Live 블록 마이그레이션 → 저장 방식 순서로 고른다.
 * - .env에 저장: env.values에도 반영해 같은 런처 세션의 다음 실행부터 계속 쓴다.
 * - 이번 실행에만 사용: .env는 그대로 두고 028·047이 들어간 다음 실행 한 번에만 쓴다.
 * 반환: 저장했으면 true, 취소(뒤로)면 BACK.
 */
export async function configureNovaMigration(input, showTitle, env, rootDir) {
  const printHeader = (step, label) => {
    showTitle();
    stdout.write(`\n▶ 02_nova ${NOVA_MIGRATION_SETTING_LABEL} [${step}/${STEP_TOTAL}] ${label}\n`);
    printNovaMigrationSettings(env.values);
    stdout.write(`\n${color.yellow}※ 주의 사항\n`);
    stdout.write('  - INT-CON-047: VM이 생성된 출발 호스트는 이동 대상이 될 수 없습니다.\n');
    stdout.write(`${STORAGE_NOTICE}${color.reset}\n`);
  };

  printHeader(1, '047 이동 호스트');
  stdout.write('\n 🔑 컴퓨트 호스트 목록을 조회합니다...\n');

  let hosts = [];
  try {
    const { listContrabassComputeHosts } = await import('./api-config.mjs');
    hosts = await listContrabassComputeHosts(env.values);
  } catch (error) {
    stdout.write(
      `\n${color.yellow}ℹ️ 호스트 목록을 조회하지 못해 자동 선택만 가능합니다: ${error instanceof Error ? error.message : String(error)}${color.reset}\n`,
    );
    await input.question('[Enter] 계속 진행');
  }

  const storageChoices = [SHARED_STORAGE_MIGRATION_LABEL, LOCAL_DISK_MIGRATION_LABEL];
  let step = 1;
  let host;
  let block;
  let liveBlock;
  while (step <= STEP_TOTAL) {
    if (step === 1) {
      host = await select(input, [MIGRATION_TARGET_AUTO_LABEL, ...hosts], {
        showDivider: false,
        backLabel: '이전 메뉴로 돌아가기',
        backPosition: 'top',
        redraw: () => printHeader(1, '047 이동 호스트'),
      });
      if (host === BACK) return BACK;
      step = 2;
      continue;
    }
    if (step === 2) {
      block = await select(input, storageChoices, {
        showDivider: false,
        backLabel: '이동 호스트 선택으로 돌아가기',
        backPosition: 'top',
        redraw: () => printHeader(2, '047 블록 마이그레이션'),
      });
      step = block === BACK ? 1 : 3;
      continue;
    }

    if (step === 3) {
      liveBlock = await select(input, storageChoices, {
        showDivider: false,
        backLabel: '047 블록 마이그레이션 선택으로 돌아가기',
        backPosition: 'top',
        redraw: () => printHeader(3, '028 Live 블록 마이그레이션'),
      });
      step = liveBlock === BACK ? 2 : 4;
      continue;
    }

    const saveMode = await select(input, [MIGRATION_SAVE_ONCE_LABEL, MIGRATION_SAVE_ENV_LABEL], {
      showDivider: false,
      backLabel: '028 Live 블록 마이그레이션 선택으로 돌아가기',
      backPosition: 'top',
      redraw: () => printHeader(4, '저장 방식'),
    });
    if (saveMode === BACK) {
      step = 3;
      continue;
    }

    const updates = {
      PW_MIGRATION_TARGET_HOST: host === MIGRATION_TARGET_AUTO_LABEL ? '' : host,
      PW_MIGRATION_BLOCK: block === LOCAL_DISK_MIGRATION_LABEL ? '1' : '0',
      TEST_LIVE_BLOCK_MIGRATION: liveBlock === LOCAL_DISK_MIGRATION_LABEL ? 'true' : 'false',
    };
    showTitle();
    if (saveMode === MIGRATION_SAVE_ENV_LABEL) {
      createEnvironmentManager(rootDir).updateEnv(updates, ['contrabass']);
      Object.assign(env.values, updates);
      oneTimeMigration = undefined;
      stdout.write(`\n${color.green}✅ 마이그레이션 설정을 .env에 저장했습니다.${color.reset}\n`);
    } else {
      oneTimeMigration = updates;
      stdout.write(`\n${color.green}✅ 마이그레이션 설정을 이번 실행에만 사용합니다. (.env는 바뀌지 않습니다)${color.reset}\n`);
    }
    printNovaMigrationSettings(env.values);
    await input.question('\n[Enter] 계속 진행');
    return true;
  }
  return BACK;
}
