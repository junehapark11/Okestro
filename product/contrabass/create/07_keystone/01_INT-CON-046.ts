import { expect, type Page, type TestInfo } from '@playwright/test';

import { detail, resource, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
  saveIdsEnv,
  TEST_ENV,
} from '../../support/env';
import { assertContrabassResponse } from '../../ui/screen';
import {
  clickListCreate,
  fillNumberByLabel,
  fillPlaceholder,
  numberInputByLabel,
  submitCreateForm,
  waitForCreateSurface,
} from '../../ui/form';
import { openInstanceListByMenu } from '../../support/nova-instance';
import { createInstance, expectInstanceCreationRejected, presetInstanceOptions } from '../../support/instance-create';
import { waitForInstancesReadyByApi } from '../../support/instance-status-api';
import { findTableRow } from '../../ui/table';
import {
  findProjectRow,
  openProjectQuotaEdit,
  switchContrabassProject,
} from './keystone-ui';

const QUOTA_INSTANCE_LIMIT = '1';
/** 새 프로젝트에 자동으로 생기는 보안 그룹. 사전조건 보안 그룹(PW_SG_NAME)은 메인 프로젝트 소속이라 안 보인다. */
const QUOTA_SECURITY_GROUP = 'default';
const INSTANCE_QUOTA_LABEL = /^인스턴스\s*\*?$/;
const INSTANCE_QUOTA_PLACEHOLDER = '인스턴스를 입력해 주세요.';

async function readInstanceQuota(page: Page, projectName: string): Promise<string> {
  await openProjectQuotaEdit(page, projectName);
  const input = await numberInputByLabel(page, INSTANCE_QUOTA_LABEL, INSTANCE_QUOTA_PLACEHOLDER);
  await expect(input).toBeVisible({ timeout: 15_000 });
  return (await input.inputValue()).trim();
}

async function createQuotaProject(page: Page, projectName: string): Promise<void> {
  if (await findProjectRow(page, projectName)) {
    throw new Error(`쿼터 테스트 프로젝트 "${projectName}"가 이미 있습니다. delete 07_keystone으로 먼저 정리하세요.`);
  }
  await clickListCreate(page);
  const surface = await waitForCreateSurface(page, /프로젝트 생성|Create Project/);
  await fillPlaceholder(surface, /이름을 입력해 주세요/, projectName);
  const description = surface.getByPlaceholder(/설명/).first();
  if (await description.isVisible().catch(() => false)) {
    await description.fill('BQA 쿼터 테스트용 프로젝트');
  }
  await submitCreateForm(
    page,
    surface,
    (url, method) => method === 'POST' && /\/identity\/projects(?:\?|$)/.test(url),
    '쿼터 테스트 프로젝트 생성',
  );
  saveIdsEnv(IDS_KEYS.QUOTA_PROJECT_NAME, projectName);
  resource('CREATED', 'project', projectName);
  if (!await findProjectRow(page, projectName)) {
    throw new Error(`생성한 쿼터 테스트 프로젝트 "${projectName}"가 목록에 보이지 않습니다.`);
  }
}

/**
 * INT-CON-046 [3.0.6] 프로젝트 인스턴스 쿼터(Quota) 임계치 제한 및 확장 확인.
 * API 자동화(cb_create_keystone.sh)와 같은 흐름:
 * 쿼터 전용 프로젝트 생성 → 쿼터 조회 → 인스턴스 쿼터 1로 수정 → 첫 VM 생성(성공) → 두 번째 VM 생성(거절).
 * 메인 테스트 프로젝트(PROJECT_NAME)는 건드리지 않고, 끝나면 상단 프로젝트를 원래대로 되돌린다.
 */
export async function verifyProjectInstanceQuota(page: Page, testInfo: TestInfo): Promise<void> {
  const projectName = generateResourceName('quota');
  const firstName = generateResourceName('qvm1');
  const secondName = generateResourceName('qvm2');
  const flavorName = requireIdsEnv(IDS_KEYS.FLAVOR_NAME);
  const networkName = requireIdsEnv(IDS_KEYS.DHCP_NETWORK_NAME);

  await step(1, 5, '쿼터 테스트 프로젝트 생성', async () => {
    await createQuotaProject(page, projectName);
    detail({ name: projectName });
    await captureStep(page, testInfo, 'INT-CON-046-project');
  });

  await step(2, 5, '프로젝트 쿼터 조회', async () => {
    const value = await readInstanceQuota(page, projectName);
    detail({ instances: value });
    await captureStep(page, testInfo, 'INT-CON-046-quota-before');
  });

  await step(3, 5, '인스턴스 쿼터 1로 수정', async () => {
    await openProjectQuotaEdit(page, projectName);
    await fillNumberByLabel(page, INSTANCE_QUOTA_LABEL, INSTANCE_QUOTA_PLACEHOLDER, QUOTA_INSTANCE_LIMIT);
    const quotaResponse = page.waitForResponse(response => (
      response.request().method() === 'PUT'
      && /\/identity\/projects\/[^/]+\/quota(?:\?|$)/.test(response.url())
    ));
    await page.getByRole('button', { name: /수정|Edit/ }).click();
    await assertContrabassResponse(await quotaResponse, '프로젝트 쿼터 수정');
    await page.waitForURL(url => url.pathname === '/contrabass/management/project', { timeout: 25_000 });

    const value = await readInstanceQuota(page, projectName);
    expect(value, '인스턴스 쿼터가 1로 반영되어야 합니다.').toBe(QUOTA_INSTANCE_LIMIT);
    detail({ instances: value });
    await captureStep(page, testInfo, 'INT-CON-046-quota-updated');
  });

  // 두 번째 VM이 쿼터를 무시하고 생성되는 경우에도 delete가 지울 수 있게 미리 기록한다.
  saveIdsEnv(IDS_KEYS.QUOTA_INSTANCE_NAMES, `${firstName},${secondName}`);
  try {
    await step(4, 5, '첫 번째 인스턴스 생성(쿼터 이내)', async () => {
      await switchContrabassProject(page, projectName);
      await createInstance(page, {
        ...presetInstanceOptions(QUOTA_SECURITY_GROUP),
        name: firstName,
        description: 'BQA Quota Test Instance 1',
        projectName,
      });
      await waitForInstancesReadyByApi(page, [firstName], projectName);
      await findTableRow(page, firstName);
      resource('CREATED', 'instance', firstName);
      detail({ name: firstName, project: projectName, flavor: flavorName, network: networkName });
      await captureStep(page, testInfo, 'INT-CON-046-first-instance');
    });

    await step(5, 5, '두 번째 인스턴스 생성 거절 확인(쿼터 초과)', async () => {
      await expectInstanceCreationRejected(page, {
        ...presetInstanceOptions(QUOTA_SECURITY_GROUP),
        name: secondName,
        description: 'BQA Quota Test Instance 2',
        projectName,
      });
      await captureStep(page, testInfo, 'INT-CON-046-quota-exceeded');

      await openInstanceListByMenu(page);
      const secondRow = page.locator('tbody tr').filter({ hasText: secondName });
      await expect(
        secondRow,
        `쿼터(인스턴스 ${QUOTA_INSTANCE_LIMIT}개)를 넘는 두 번째 인스턴스 ${secondName}가 목록에 생기면 안 됩니다.`,
      ).toHaveCount(0, { timeout: 10_000 });
      detail({ rejected: secondName });
      await captureStep(page, testInfo, 'INT-CON-046-success');
    });
  } finally {
    await switchContrabassProject(page, TEST_ENV.projectName)
      .catch(error => console.log(` >> 상단 프로젝트를 ${TEST_ENV.projectName}로 되돌리지 못했습니다: ${error instanceof Error ? error.message.split('\n')[0] : error}`));
  }
}
