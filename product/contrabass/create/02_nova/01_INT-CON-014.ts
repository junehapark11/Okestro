import { expect, type Page, type TestInfo } from '@playwright/test';

import { detail, step } from '../../../../common/logging/contrabass-run-log';
import { captureStep } from '../../../../common/utils/actions';
import {
  generateResourceName,
  IDS_KEYS,
  requireIdsEnv,
} from '../../support/env';
import { createReadyInstance, presetInstanceOptions } from '../../support/instance-create';
import { findTableRow } from '../../ui/table';
import { markDhcpInstanceFailed } from './dhcp-dependency';

export async function createDhcpNovaInstance(
  page: Page,
  testInfo: TestInfo,
): Promise<void> {
  const instanceName = generateResourceName('vm-dhcp');
  const row = await step(1, 3, '인스턴스 생성', async () => {
    const toggleKeypairName = requireIdsEnv(IDS_KEYS.KEYPAIR_NAME);
    await createReadyInstance(page, IDS_KEYS.DHCP_INSTANCE_NAME, {
      ...presetInstanceOptions(),
      name: instanceName,
      description: 'BQA Test DHCP Instance',
      toggleKeypairName,
      verifySecurityGuide: true,
    });
    detail({ name: instanceName, keypair: toggleKeypairName });
    return findTableRow(page, instanceName);
  }).catch(error => {
    // DHCP VM이 없거나 ERROR면 이 VM을 쓰는 뒤 TC는 의미가 없으므로 이번 실행에 기록한다(dhcp-dependency.ts).
    markDhcpInstanceFailed();
    throw error;
  });

  await step(2, 3, 'DHCP IP 할당 확인', async () => {
    await expect(row).toContainText(/172\.16\.0\./);
    const ip = (await row.innerText()).match(/172\.16\.0\.\d+/)?.[0];
    detail({ ip });
  });

  await step(3, 3, '보안 그룹 안내 문구 확인', async () => {
    await row.getByRole('link', { name: instanceName, exact: true }).click();
    const securityTab = page.getByRole('tab', { name: /보안 그룹/ }).first();
    await expect(securityTab).toBeVisible({ timeout: 20_000 });
    await securityTab.click();
    await expect(page.getByText(
      /(?:인스턴스 생성 시,\s*)?인스턴스에 설정한 보안\s*그룹보다 포트에 지정한 보안\s*그룹이 우선으로 적용됩니다/,
    ).first()).toBeVisible();
    // 보안 그룹 표가 로딩 중인 채로 찍히던 문제(2026-11-18 결과서 점검): 로딩 표시가 사라지고 적용된 보안 그룹 행이 보일 때 찍는다.
    await expect(page.locator('.ant-spin-spinning').filter({ visible: true })).toHaveCount(0, { timeout: 30_000 })
      .catch(() => undefined);
    await expect(
      // 보안 그룹 탭은 표가 아니라 펼침 목록이라 row가 아닌 이름 글자로 찾는다(2026-11-18 실행 실패).
      page.getByText(requireIdsEnv(IDS_KEYS.SG_NAME), { exact: true }).filter({ visible: true }).first(),
      '보안 그룹 탭에 적용된 보안 그룹이 보여야 합니다.',
    ).toBeVisible({ timeout: 30_000 });
    await captureStep(page, testInfo, 'INT-CON-014-success');
  });
}
