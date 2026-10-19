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
];

export const CONTRABASS_RESOURCE_INFO_LABEL = '저장된 리소스 정보 보기';
export const CONTRABASS_INDIVIDUAL_SCENARIO_LABEL = '개별 시나리오 실행';
export const CONTRABASS_API_CONFIG_LABEL = '검증 환경 설정';
export const CONTRABASS_IMAGE_UPLOAD_LABEL = '이미지 업로드';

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
    .sort((a, b) => a.localeCompare(b));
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
  return {
    args,
    authProduct: 'contrabass',
  };
}
