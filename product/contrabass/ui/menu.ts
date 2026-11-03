import { type Page } from '@playwright/test';
import { clickMenuItem, openMenuGroup } from '../../../common/utils/actions';
import { waitForContrabassReady, waitForContrabassListReady } from './screen';

/** CONTRABASS 목록 경로로 이동해 제품·목록 로딩이 끝날 때까지 기다린다. */
export async function openContrabassList(
  page: Page,
  path: string,
  expectedProject?: string,
): Promise<void> {
  await page.goto(path, { waitUntil: 'domcontentloaded' });
  await waitForContrabassReady(page, expectedProject);
  await waitForContrabassListReady(page).catch(() => undefined);
}

/** 왼쪽 메뉴로 열리는 목록 화면의 그룹·항목·목록 pathname. */
export type ContrabassMenuList = {
  group: string;
  item: string;
  pathPrefix: string;
};

export const CONTRABASS_MENU = {
  project: {
    group: '관리',
    item: '프로젝트',
    pathPrefix: '/contrabass/management/project',
  },
  sslCertificate: {
    group: '관리',
    item: 'SSL 인증서',
    pathPrefix: '/contrabass/management/ssl-certificate',
  },
  segment: {
    group: 'VPC',
    item: '세그먼트',
    pathPrefix: '/contrabass/network/network',
  },
  router: {
    group: 'VPC',
    item: '라우터',
    pathPrefix: '/contrabass/network/router',
  },
  securityGroup: {
    group: 'VPC',
    item: '보안 그룹',
    pathPrefix: '/contrabass/network/security-group',
  },
  loadBalancer: {
    group: 'VPC',
    item: '로드밸런서',
    pathPrefix: '/contrabass/network/load-balancer',
  },
  flavor: {
    group: '기본 설정',
    item: '인스턴스 유형',
    pathPrefix: '/contrabass/initialization/flavor',
  },
  host: {
    group: '관리',
    item: '호스트',
    pathPrefix: '/contrabass/management/host',
  },
  keypair: {
    group: '기본 설정',
    item: '키페어',
    pathPrefix: '/contrabass/initialization/key-pair',
  },
  image: {
    group: '기본 설정',
    item: '이미지',
    pathPrefix: '/contrabass/initialization/image',
  },
  volumeGroupType: {
    group: '기본 설정',
    item: '볼륨 그룹 타입',
    pathPrefix: '/contrabass/initialization/volume-group-type',
  },
  volume: {
    group: '스토리지',
    item: '볼륨',
    pathPrefix: '/contrabass/storage/volume',
  },
  volumeType: {
    group: '스토리지',
    item: '볼륨 타입',
    pathPrefix: '/contrabass/storage/volume-type',
  },
  volumeGroup: {
    group: '스토리지',
    item: '볼륨 그룹',
    pathPrefix: '/contrabass/storage/volume-group',
  },
  volumeSnapshot: {
    group: '스토리지',
    item: '볼륨 스냅샷',
    pathPrefix: '/contrabass/storage/volume-snapshot',
  },
  instance: {
    group: '컴퓨트',
    item: '인스턴스',
    pathPrefix: '/contrabass/compute/instance',
  },
  instanceSnapshot: {
    group: '컴퓨트',
    item: '인스턴스 스냅샷',
    pathPrefix: '/contrabass/compute/instance-snapshot',
  },
  serverGroup: {
    group: '기본 설정',
    item: '배치 그룹',
    pathPrefix: '/contrabass/compute/server-group',
  },
} as const satisfies Record<string, ContrabassMenuList>;

export function isContrabassListPath(pathname: string, pathPrefix: string): boolean {
  const normalized = pathname.replace(/\/$/, '') || '/';
  const prefix = pathPrefix.replace(/\/$/, '') || '/';
  return normalized === prefix;
}

export function isContrabassDetailPath(pathname: string, pathPrefix: string): boolean {
  const normalized = pathname.replace(/\/$/, '') || '/';
  const prefix = pathPrefix.replace(/\/$/, '') || '/';
  if (!normalized.startsWith(`${prefix}/`)) return false;
  const rest = normalized.slice(prefix.length + 1);
  return Boolean(rest) && !rest.includes('/');
}

/** 목록 URL을 왼쪽 메뉴 정의로 변환한다. */
export function contrabassMenuForPath(path: string): ContrabassMenuList {
  const normalized = path.replace(/\/$/, '') || '/';
  const match = Object.values(CONTRABASS_MENU).find(menu => menu.pathPrefix === normalized);
  if (!match) {
    throw new Error(`메뉴 맵에 없는 목록 경로입니다: ${path}`);
  }
  return match;
}

/** 왼쪽 메뉴로 목록에 진입한다. 이미 같은 목록이면 메뉴를 다시 누르지 않는다. */
export async function openContrabassMenuList(
  page: Page,
  menu: ContrabassMenuList,
  expectedProject?: string,
  forceMenuClick = false,
): Promise<void> {
  const pathname = new URL(page.url()).pathname;
  if (forceMenuClick || !isContrabassListPath(pathname, menu.pathPrefix)) {
    await openMenuGroup(page, menu.group);
    await clickMenuItem(page, menu.item);
  }
  await waitForContrabassReady(page, expectedProject);
  await waitForContrabassListReady(page);
}

/** 현재 화면의 새로고침 버튼을 누른다. 버튼이 없으면 false를 반환한다. */
export async function clickListRefresh(page: Page): Promise<boolean> {
  const semanticRefresh = page.getByRole('button', { name: /새로고침|Refresh/i }).first();
  const legacyRefresh = page
    .locator('button:has(.anticon-reload), button:has(.anticon-sync), button:has(.anticon-redo)')
    .first();
  const refresh = await semanticRefresh.isVisible().catch(() => false)
    ? semanticRefresh
    : legacyRefresh;

  if (
    await refresh.isVisible().catch(() => false)
    && await refresh.isEnabled().catch(() => false)
  ) {
    await refresh.click();
    await waitForContrabassListReady(page);
    return true;
  }

  return false;
}

/** 목록 화면을 갱신한다. 새로고침 버튼이 없으면 현재 왼쪽 메뉴를 다시 누른다. */
export async function refreshContrabassMenuList(page: Page): Promise<void> {
  if (await clickListRefresh(page)) return;
  const pathname = new URL(page.url()).pathname;
  const menu = Object.values(CONTRABASS_MENU).find(item => (
    isContrabassListPath(pathname, item.pathPrefix)
  ));
  if (!menu) {
    throw new Error(`새로고침할 CONTRABASS 목록 화면을 확인하지 못했습니다: ${pathname}`);
  }
  await openContrabassMenuList(page, menu, undefined, true);
}
