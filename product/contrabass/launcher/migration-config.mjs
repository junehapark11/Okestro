import {
  stdout,
} from 'node:process';

import {
  BACK,
  QUIT,
  select,
} from '../../../common/utils/menu.mjs';
import {
  CONTRABASS_TEST_MIGRATION_API_TOTAL,
  color,
  printEnvPromptGuide,
  printEnvPromptItem,
} from '../../../common/utils/ui.mjs';

export const MIGRATION_TARGET_AUTO_LABEL = 'CPU·메모리 사용량이 가장 낮은 호스트로 자동 이동';

export const SHARED_STORAGE_MIGRATION_LABEL = '공유 스토리지 환경 - 블록 마이그레이션 사용 안 함';
export const LOCAL_DISK_MIGRATION_LABEL = '로컬 디스크 환경 - 블록 마이그레이션 사용';

const MIGRATION_HOST_NOTICE = `${color.yellow}※ VM이 생성된 출발 호스트는 이동 대상이 될 수 없습니다. 고른 호스트가 출발 호스트와 같으면 실패합니다.${color.reset}`;

const MIGRATION_BLOCK_NOTICE = `${color.yellow}※ 공유 스토리지(Ceph, NFS 등) 환경: 블록 마이그레이션 미사용\n  호스트 로컬 디스크 환경: 블록 마이그레이션 사용${color.reset}`;

function migrationTargetDisplayValue(selections, envValues) {
  const configured = selections.migrationTargetHost ?? envValues.PW_MIGRATION_TARGET_HOST ?? '';
  return configured.trim() || MIGRATION_TARGET_AUTO_LABEL;
}

function blockMigrationDisplayValue(selections, envValues) {
  const raw = selections.migrationBlock ?? envValues.PW_MIGRATION_BLOCK ?? '0';
  return raw === '1' ? LOCAL_DISK_MIGRATION_LABEL : SHARED_STORAGE_MIGRATION_LABEL;
}

/**
 * INT-CON-047 다중 마이그레이션 이동 호스트 (테스트 환경 API 설정 1/2).
 * PW_MIGRATION_TARGET_HOST: 비어 있으면 047이 사용량이 가장 낮은 호스트를 고른다.
 */
export async function askMigrationTargetHost(
  input,
  {
    displayEnvState,
    selections,
    envValues,
    hosts,
    buildPendingEnvValues,
    stepIndex = 1,
    total = CONTRABASS_TEST_MIGRATION_API_TOTAL,
  },
) {
  stdout.write('\n 🔑 컴퓨트 호스트 목록을 조회합니다...\n');

  const hostChoices = [MIGRATION_TARGET_AUTO_LABEL, ...hosts];
  const { pending: hostPending } = buildPendingEnvValues(selections);
  const currentHostLabel = migrationTargetDisplayValue(selections, {
    ...envValues,
    ...hostPending,
  });
  const defaultChoice = hostChoices.includes(currentHostLabel)
    ? currentHostLabel
    : undefined;

  const choice = await select(
    input,
    hostChoices,
    {
      showDivider: false,
      allowBackCommand: true,
      allowQuit: true,
      defaultChoice,
      menuGuide: () => {
        stdout.write(`${MIGRATION_HOST_NOTICE}\n\n`);
      },
      redraw: () => {
        const { pending, changedKeys } = buildPendingEnvValues(selections);
        displayEnvState?.(pending, changedKeys);
        printEnvPromptGuide('CONTRABASS', {
          quitAction: '취소',
        });
        printEnvPromptItem({
          index: stepIndex,
          total,
          key: '다중 마이그레이션 이동 호스트',
          value: migrationTargetDisplayValue(selections, {
            ...envValues,
            ...pending,
          }),
        });
      },
    },
  );

  if (choice === BACK || choice === QUIT) return choice;
  return {
    PW_MIGRATION_TARGET_HOST: choice === MIGRATION_TARGET_AUTO_LABEL ? '' : choice,
  };
}

/**
 * INT-CON-047 블록 마이그레이션 (테스트 환경 API 설정 2/2).
 * PW_MIGRATION_BLOCK: '1' 사용 / '0' 미사용
 */
export async function askBlockMigration(
  input,
  {
    displayEnvState,
    selections,
    envValues,
    buildPendingEnvValues,
    stepIndex = 2,
    total = CONTRABASS_TEST_MIGRATION_API_TOTAL,
  },
) {
  const blockChoices = [SHARED_STORAGE_MIGRATION_LABEL, LOCAL_DISK_MIGRATION_LABEL];
  const { pending: blockPending } = buildPendingEnvValues(selections);
  const defaultChoice = blockMigrationDisplayValue(selections, {
    ...envValues,
    ...blockPending,
  });

  const choice = await select(
    input,
    blockChoices,
    {
      showDivider: false,
      allowBackCommand: true,
      allowQuit: true,
      defaultChoice,
      menuGuide: () => {
        stdout.write(`${MIGRATION_BLOCK_NOTICE}\n\n`);
      },
      redraw: () => {
        const { pending, changedKeys } = buildPendingEnvValues(selections);
        displayEnvState?.(pending, changedKeys);
        printEnvPromptGuide('CONTRABASS', {
          quitAction: '취소',
        });
        printEnvPromptItem({
          index: stepIndex,
          total,
          key: '다중 마이그레이션 방식',
          value: blockMigrationDisplayValue(selections, {
            ...envValues,
            ...pending,
          }),
        });
      },
    },
  );

  if (choice === BACK || choice === QUIT) return choice;
  return {
    PW_MIGRATION_BLOCK: choice === LOCAL_DISK_MIGRATION_LABEL ? '1' : '0',
  };
}
