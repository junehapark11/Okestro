import {
  expect,
  type Page,
} from '@playwright/test';

import {
  UI_TIMEOUT,
  clickMenuItem,
  openMenuGroup,
} from '../../../../common/utils/actions';

import {
  clickTab,
  createResourceFromYaml,
} from '../utils';

import {
  catalogEntry,
  type YamlCatalogEntry,
} from './yaml';

/*
 * catalog.yml의 kind 경로로 이동합니다.
 * 메뉴 그룹, 항목, 탭은 openMenuGroup, clickMenuItem, clickTab을 그대로 사용합니다.
 */
export async function openCatalogScreen(
  page: Page,
  kind: string,
) {
  await openCatalogEntry(page, catalogEntry(kind));
}

async function openCatalogEntry(
  page: Page,
  entry: YamlCatalogEntry,
) {
  for (const group of entry.menu) {
    await openMenuGroup(page, group);
  }

  if (entry.item) {
    await clickMenuItem(page, entry.item);
  }

  if (entry.tab) {
    await clickTab(page, entry.tab);
  }

  if (entry.radio) {
    const radio = page
      .getByRole('radio', {
        name: entry.radio,
        exact: true,
      })
      .first()
      .locator('xpath=ancestor::label[1]');

    await expect(radio).toBeVisible({
      timeout: UI_TIMEOUT,
    });
    await radio.click();
  }
}

/*
 * catalog.yml 경로로 이동한 뒤 yaml/ 매니페스트를 고급 모드로 생성합니다.
 */
export async function createFromYaml(
  page: Page,
  options: {
    kind: string;
    file: string;
    vars?: Record<string, string>;
    clusterName?: string;
  },
) {
  const entry = catalogEntry(options.kind);

  if (!entry.createTitle && !entry.directYaml) {
    throw new Error(
      `catalog.yml의 ${options.kind}에 createTitle이 없습니다`,
    );
  }

  await openCatalogEntry(page, entry);

  await createResourceFromYaml(page, options.file, {
    vars: options.vars,
    createTitle: entry.createTitle,
    selectCluster: entry.selectCluster,
    clusterName: options.clusterName,
    directYaml: entry.directYaml,
  });
}
