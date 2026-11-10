import { type Page } from '@playwright/test';

import {
  detail,
  resource as logResource,
  step,
} from '../../../../common/logging/contrabass-run-log';
import {
  getIdsEnv,
  IDS_KEYS,
  removeIdsEnv,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { deleteFailuresError, type DeleteFailure } from '../../support/delete-failure';
import { deleteListResource } from '../../support/delete';
import { ALL_PROJECTS, switchContrabassProject } from '../../support/project';
import { CONTRABASS_MENU } from '../../ui/menu';

const INSTANCE_PATH = '/contrabass/compute/instance';

/**
 * INT-CON-046 쿼터 테스트 자원 삭제(생성의 역순).
 * 쿼터 프로젝트로 상단 프로젝트를 바꿔 쿼터 테스트 인스턴스를 지우고,
 * 상단 프로젝트를 "전체 프로젝트"로 바꿔 쿼터 프로젝트를 지운 뒤 원래 프로젝트로 되돌린다.
 * 프로젝트는 안에 인스턴스가 남아 있으면 지울 수 없으므로, 인스턴스 삭제가 하나라도 실패하면 프로젝트 삭제는 건너뛴다.
 */
export async function deleteKeystoneResources(page: Page): Promise<void> {
  const projectName = getIdsEnv(IDS_KEYS.QUOTA_PROJECT_NAME);
  const instanceNames = (getIdsEnv(IDS_KEYS.QUOTA_INSTANCE_NAMES) ?? '')
    .split(',').map(name => name.trim()).filter(Boolean);
  if (!projectName) {
    throw new Error('삭제할 쿼터 테스트 프로젝트 이름이 ids.env에 없습니다(PW_QUOTA_PROJECT_NAME). INT-CON-046을 먼저 실행하세요.');
  }

  const failures: DeleteFailure[] = [];
  const total = instanceNames.length + 1;
  let stepIndex = 0;

  if (instanceNames.length > 0) {
    const remaining = [...instanceNames];
    try {
      await switchContrabassProject(page, projectName);
      for (const name of instanceNames) {
        stepIndex += 1;
        try {
          await step(stepIndex, total, '쿼터 테스트 인스턴스 삭제', async () => {
            detail({ name, project: projectName });
            const deleted = await deleteListResource(page, INSTANCE_PATH, name);
            if (deleted) {
              logResource('DELETED', 'instance', name);
            } else {
              detail({ result: '목록에 없음 — 건너뜀' });
              logResource('SKIPPED', 'instance', name);
            }
          });
          remaining.splice(remaining.indexOf(name), 1);
          if (remaining.length > 0) saveIdsEnv(IDS_KEYS.QUOTA_INSTANCE_NAMES, remaining.join(','));
          else removeIdsEnv(IDS_KEYS.QUOTA_INSTANCE_NAMES);
        } catch (error) {
          failures.push({ name, detail: error instanceof Error ? error.message : String(error) });
        }
      }
    } catch (error) {
      // 쿼터 프로젝트로 전환하지 못하면(이미 지워짐 등) 인스턴스 삭제를 모두 실패로 남긴다.
      for (const name of remaining) {
        failures.push({ name, detail: error instanceof Error ? error.message : String(error) });
      }
    } finally {
      await switchContrabassProject(page, TEST_ENV.projectName)
        .catch(error => console.log(` >> 상단 프로젝트를 ${TEST_ENV.projectName}로 되돌리지 못했습니다: ${error instanceof Error ? error.message.split('\n')[0] : error}`));
    }
  }

  stepIndex += 1;
  if (failures.length > 0) {
    failures.push({
      name: projectName,
      detail: '쿼터 테스트 인스턴스 삭제가 끝나지 않아 프로젝트 삭제를 건너뛰었습니다.',
    });
  } else {
    try {
      await step(stepIndex, total, '쿼터 테스트 프로젝트 삭제', async () => {
        // 프로젝트 삭제는 상단 프로젝트를 "전체 프로젝트"로 둔 상태에서만 할 수 있다.
        await switchContrabassProject(page, ALL_PROJECTS);
        detail({ name: projectName, project: ALL_PROJECTS });
        const deleted = await deleteListResource(page, CONTRABASS_MENU.project.pathPrefix, projectName);
        if (deleted) {
          logResource('DELETED', 'project', projectName);
        } else {
          detail({ result: '목록에 없음 — 건너뜀' });
          logResource('SKIPPED', 'project', projectName);
        }
      });
      removeIdsEnv(IDS_KEYS.QUOTA_PROJECT_NAME);
    } catch (error) {
      failures.push({ name: projectName, detail: error instanceof Error ? error.message : String(error) });
    } finally {
      await switchContrabassProject(page, TEST_ENV.projectName)
        .catch(error => console.log(` >> 상단 프로젝트를 ${TEST_ENV.projectName}로 되돌리지 못했습니다: ${error instanceof Error ? error.message.split('\n')[0] : error}`));
    }
  }

  if (failures.length) {
    throw deleteFailuresError(failures);
  }
}
