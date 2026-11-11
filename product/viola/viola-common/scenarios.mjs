import {
  readdirSync,
  statSync,
} from 'node:fs';
import {
  resolve,
} from 'node:path';

/**
 * Viola 시나리오 폴더(s1, s2, …)와 메인 메뉴 한글 표시를 매핑합니다.
 */
export const VIOLA_SCENARIOS = [
  {
    number: 1,
    folder: 's1',
    menuLabel: 'S01 기본 리소스 생성·배포 및 스케줄 백업복원',
    title: '기본 리소스 생성·배포 및 스케줄 백업복원',
  },
  {
    number: 2,
    folder: 's2',
    menuLabel: 'S02. 배치 작업 및 스케줄',
    title: '배치 작업 및 스케줄',
  },
  {
    number: 3,
    folder: 's3',
    menuLabel: 'S03. 네트워크 검증',
    title: '네트워크 검증',
  },
  {
    number: 4,
    folder: 's4',
    menuLabel: 'S04. HPA 오토스케일링',
    title: 'HPA 오토스케일링',
  },
  {
    number: 5,
    folder: 's5',
    menuLabel: 'S05. VPA 오토스케일링',
    title: 'VPA 오토스케일링',
  },
  {
    number: 6,
    folder: 's6',
    menuLabel: 'S06. 서비스 메시 구성',
    title: '서비스 메시 구성',
  },
  {
    number: 7,
    folder: 's7',
    menuLabel: 'S07. 대시보드 확인',
    title: '대시보드 확인',
  },
  {
    number: 8,
    folder: 's8',
    menuLabel: 'S08. 추가 클러스터 생성 및 검증',
    title: '추가 클러스터 생성 및 검증',
  },
  {
    number: 9,
    folder: 's9',
    menuLabel: 'S09. Helm 기반 MariaDB 배포-업그레이드-롤백',
    title: 'Helm 기반 MariaDB 배포-업그레이드-롤백',
  },
  {
    number: 10,
    folder: 's10',
    menuLabel: 'S10. GPU 사용하는 pod 부하 확인 - 지원 예정',
    title: 'GPU 사용하는 pod 부하 확인 - 지원 예정',
    planned: true,
  },
  {
    number: 11,
    folder: 's11',
    menuLabel: 'S11. CSI 기반 MariaDB 배포업그레이드-롤백',
    title: 'CSI 기반 MariaDB 배포업그레이드-롤백',
  },
  {
    number: 12,
    folder: 's12',
    menuLabel: 'S12. Grafana 연동 확인',
    title: 'Grafana 연동 확인',
  },
];

const BY_FOLDER = new Map(
  VIOLA_SCENARIOS.map(entry => [entry.folder, entry]),
);

export function violaScenarioByFolder(folder) {
  return BY_FOLDER.get(folder);
}

export function violaMenuLabel(folder) {
  return violaScenarioByFolder(folder)?.menuLabel ?? folder;
}

export function violaScenarioTitle(folder) {
  return violaScenarioByFolder(folder)?.title ?? folder;
}

/** 로그·리포트 헤더에 쓰는 시나리오 표시명 */
export function violaLogScenarioLabel(key) {
  if (key === '전체') {
    return '전체 시나리오';
  }

  if (key === '삭제' || key === '리소스 삭제') {
    return '리소스 삭제';
  }

  return violaMenuLabel(key);
}

/** log/viola/… 경로 세그먼트 (폴더 id 또는 특수 키) */
export function violaLogDirSegment(key) {
  if (key === '전체') {
    return '전체';
  }

  if (key === '삭제' || key === '리소스 삭제') {
    return '리소스 삭제';
  }

  return key;
}

/** 런처(menu·batch)에서 init_log에 넘길 logDir·한글 scenario */
export function resolveViolaLogContext(key) {
  return {
    logDir: `log/viola/${violaLogDirSegment(key)}`,
    scenario: violaLogScenarioLabel(key),
  };
}

export function listViolaScenarioMenuFolders(productPath) {
  const onDisk = new Set(
    readdirSync(productPath)
      .filter(name => {
        const path = resolve(productPath, name);

        if (
          !statSync(path).isDirectory()
          || name === 'viola-common'
          || name === 'all'
          || name === 'yaml'
        ) {
          return false;
        }

        return /^s\d+$/i.test(name);
      }),
  );

  return VIOLA_SCENARIOS
    .filter(entry => onDisk.has(entry.folder))
    .map(entry => entry.folder);
}

/*
 * Playwright CLI 인자는 경로에 대한 정규식입니다.
 * product/viola/s1 은 s10·s11·s12 경로에도 걸리므로 spec.ts 전체 경로를 씁니다.
 */
export function listViolaScenarioSpecTargets(productPath, folder) {
  const full = resolve(productPath, folder);

  try {
    if (!statSync(full).isDirectory()) {
      return [];
    }
  } catch {
    return [];
  }

  return readdirSync(full)
    .filter(entry => entry.endsWith('.spec.ts'))
    .sort((left, right) => left.localeCompare(right))
    .map(entry => `product/viola/${folder}/${entry}`);
}
