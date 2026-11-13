import {
  readdirSync,
  readFileSync,
  statSync,
} from 'node:fs';
import {
  basename,
  resolve,
} from 'node:path';

export const CONTRABASS_FLOWS = [
  { label: '생성', directory: 'create' },
  { label: '삭제', directory: 'delete' },
];

export const CONTRABASS_SCENARIO_ORDER = [
  '01_preconditions',
  '02_nova',
  '03_cinder',
  '04_swift',
  '05_octavia',
  '06_barbican',
  '07_keystone',
  '08_management',
  '09_masakari',
  '10_dashboard',
];

export const CONTRABASS_RESOURCE_INFO_LABEL = '저장된 리소스 정보 보기';
export const CONTRABASS_INDIVIDUAL_SCENARIO_LABEL = '개별 시나리오 실행';
export const CONTRABASS_API_CONFIG_LABEL = '검증 환경 설정';
export const CONTRABASS_IMAGE_UPLOAD_LABEL = '이미지 업로드';
export const CONTRABASS_IMAGE_DELETE_LABEL = '이미지 삭제';
export const CONTRABASS_IMAGE_MENU_LABEL = '이미지 업로드·삭제';
export const CONTRABASS_RESOURCE_CLEANUP_LABEL = '잔여 리소스 삭제';

/**
 * 업로드 이미지 삭제 spec. 런처 이미지 메뉴에서만 실행한다.
 * 사전조건·전체 삭제 실행에서는 테스트 제목으로 빼고(--grep-invert), 개별 실행 목록에도 넣지 않는다.
 */
export const CONTRABASS_IMAGE_DELETE_SPEC = 'product/contrabass/delete/01_preconditions/02_DELETE_IMAGE.spec.ts';
const CONTRABASS_IMAGE_DELETE_TEST_TITLE = '업로드 이미지 삭제';

/**
 * 개별 시나리오 선택 목록에서 숨기는 spec(모듈 전체·생성 전체 실행에서만 돈다).
 * 02_nova/16_INT-CON-024: 024 복제본 마지막 확인. 개별 실행은 01_INT-CON-024가 확인까지 한다.
 */
export const CONTRABASS_HIDDEN_INDIVIDUAL_SPECS = [
  /[\\/]02_nova[\\/]16_INT-CON-024\.spec\.ts$/,
];

/** 생성 전체 실행에서 제외하고 개별 시나리오로만 돌리는 모듈 */
export const CONTRABASS_INDIVIDUAL_ONLY_CREATE_MODULES = [
  '08_management',
];

export function isContrabassWholeFlowTarget(target) {
  const normalized = target.replaceAll(
    '\\',
    '/',
  );

  return /^product\/contrabass\/(create|delete)\/?$/.test(normalized);
}

/*
 * product/contrabass/create|delete 한 번에 돌릴 때 스위트(모듈)별 Playwright 타깃으로 펼칩니다.
 * run.mjs에서 스위트별 log/contrabass/... 폴더와 PW_LOG_FILE을 맞추기 위해 사용합니다.
 */
export function expandContrabassRunTargets(
  rootDir,
  target,
) {
  if (!isContrabassWholeFlowTarget(target)) {
    return [target.replaceAll('\\', '/')];
  }

  const flow = target.replaceAll('\\', '/').match(
    /\/(create|delete)/,
  )?.[1];
  const scenarioPath = resolve(
    rootDir,
    'product',
    'contrabass',
    flow,
  );
  let modules = contrabassScenarioDirectories(scenarioPath)
    .filter(name => containsContrabassSpec(resolve(scenarioPath, name)));

  if (flow === 'delete') {
    modules = [...modules].reverse();
  } else {
    modules = modules.filter(
      name => !CONTRABASS_INDIVIDUAL_ONLY_CREATE_MODULES.includes(name),
    );
  }

  return modules.map(
    name => `product/contrabass/${flow}/${name}`,
  );
}

export function containsContrabassSpec(directory) {
  return readdirSync(directory).some(entry => {
    const path = resolve(directory, entry);
    return statSync(path).isDirectory()
      ? containsContrabassSpec(path)
      : entry.endsWith('.spec.ts');
  });
}

export function contrabassScenarioDirectories(directory) {
  const directories = readdirSync(directory)
    .filter(name => statSync(resolve(directory, name)).isDirectory());
  const known = CONTRABASS_SCENARIO_ORDER
    .filter(name => directories.includes(name));
  const additional = directories
    .filter(name => !CONTRABASS_SCENARIO_ORDER.includes(name))
    .filter(name => containsContrabassSpec(resolve(directory, name)))
    .sort();

  return [...known, ...additional];
}

export function contrabassSpecFiles(directory) {
  return readdirSync(directory)
    .flatMap(name => {
      const path = resolve(directory, name);
      if (statSync(path).isDirectory()) {
        return contrabassSpecFiles(path);
      }
      return name.endsWith('.spec.ts') ? [path] : [];
    })
    .filter(path => basename(path) !== '10_INT-CON-004.spec.ts')
    .filter(path => !path.replaceAll('\\', '/').endsWith(CONTRABASS_IMAGE_DELETE_SPEC))
    .sort((a, b) => a.localeCompare(b));
}

/** 화면 표시용 모듈 이름. 메뉴 번호와 겹치는 앞 숫자를 빼고 첫 글자를 대문자로 쓴다(02_nova → Nova). 폴더 이름은 그대로 쓴다. */
export function contrabassModuleLabel(name) {
  const label = name.replace(/^\d+_/, '');
  return label.charAt(0).toUpperCase() + label.slice(1);
}

export function contrabassSpecLabel(path) {
  const content = readFileSync(path, 'utf8');
  const titleMatch = content.match(
    /const\s+TC_TITLE\s*=\s*(['"`])([^'"`]+)\1/,
  );
  return titleMatch?.[2] ?? basename(path, '.spec.ts');
}

export function contrabassRunnerOptions(target) {
  const args = [
    '--project=contrabass-chromium',
    '--workers=1',
  ];
  if (
    target === 'product/contrabass/create'
    || target === 'product/contrabass/create/01_preconditions'
  ) {
    args.push('--grep-invert=INT-CON-004|INT-CON-010');
  }
  if (
    target === 'product/contrabass/delete'
    || target === 'product/contrabass/delete/01_preconditions'
  ) {
    args.push(`--grep-invert=${CONTRABASS_IMAGE_DELETE_TEST_TITLE}`);
  }
  return {
    args,
    authProduct: 'contrabass',
  };
}
