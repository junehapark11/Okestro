import {
  readFileSync,
} from 'node:fs';
import {
  isAbsolute,
  relative,
  resolve,
} from 'node:path';

import {
  storageClassVars,
} from '../s9_s11';

const yamlRoot = resolve(__dirname, '../../yaml');
const catalogPath = resolve(__dirname, '../catalog.yml');

const harborImageSuffix = '/library/nginx-golden:v1.2';

const envOverrideKeys = [
  'NAMESPACE',
  'CLUSTER_NAME',
  'WORKER_NODE_NAME',
  'HARBOR_URL',
  'CONTAINER_NAME',
  'RUN_STAMP',
  'IMAGE_REGISTRY',
];

function harborImage(value: string) {
  const withoutScheme = value
    .trim()
    .replace(/\/+$/, '')
    .replace(/^https?:\/\//i, '');

  if (!withoutScheme) {
    return '';
  }

  if (
    withoutScheme.toLowerCase().endsWith(harborImageSuffix)
    || withoutScheme.includes('/')
  ) {
    return withoutScheme;
  }

  return `${withoutScheme}${harborImageSuffix}`;
}

let runStamp: string | undefined;

function localRunStamp() {
  const fromEnv = process.env.RUN_STAMP?.trim();

  if (fromEnv) {
    runStamp = fromEnv;
    return runStamp;
  }

  if (runStamp) {
    return runStamp;
  }

  const now = new Date();
  const pad = (value: number) => String(value).padStart(2, '0');

  runStamp = [
    String(now.getFullYear()).slice(2),
    pad(now.getMonth() + 1),
    pad(now.getDate()),
    pad(now.getHours()),
    pad(now.getMinutes()),
    pad(now.getSeconds()),
  ].join('');
  process.env.RUN_STAMP = runStamp;

  return runStamp;
}

function expandVarReferences(vars: Record<string, string>) {
  for (let pass = 0; pass < 5; pass += 1) {
    let changed = false;

    for (const key of Object.keys(vars)) {
      const next = vars[key].replace(
        tokenPattern,
        (match, braced: string | undefined, plain: string | undefined) => {
          const token = braced ?? plain ?? '';
          const value = vars[token];

          if (!value || value.includes(`$${token}`) || value.includes(`\${${token}}`)) {
            return match;
          }

          changed = true;
          return value;
        },
      );

      if (next !== vars[key]) {
        vars[key] = next;
      }
    }

    if (!changed) {
      return;
    }
  }
}

const tokenPattern = /\$\{([A-Z][A-Z0-9_]*)\}|\$([A-Z][A-Z0-9_]*)/g;

type YamlNode =
  | string
  | boolean
  | YamlNode[]
  | {
    [key: string]: YamlNode;
  };

type YamlLine = {
  number: number;
  indent: number;
  text: string;
};

export type YamlCatalogEntry = {
  menu: string[];
  item?: string;
  tab?: string;
  radio?: string;
  createTitle?: string;
  selectCluster?: boolean;
  directYaml?: boolean;
};

function yamlFilePath(file: string) {
  const filePath = resolve(yamlRoot, file);
  const fromRoot = relative(yamlRoot, filePath);

  if (
    fromRoot.startsWith('..')
    || isAbsolute(fromRoot)
  ) {
    throw new Error(
      `YAML 경로가 허용 범위를 벗어났습니다: ${file}`,
    );
  }

  return filePath;
}

function readYamlFile(file: string) {
  return readFileSync(yamlFilePath(file), 'utf8').replace(/^\uFEFF/, '');
}

function parseScalar(raw: string): string | boolean {
  const value = raw.trim();

  if (
    (value.startsWith('"') && value.endsWith('"') && value.length >= 2)
    || (value.startsWith("'") && value.endsWith("'") && value.length >= 2)
  ) {
    return value.slice(1, -1);
  }

  if (value === 'true') {
    return true;
  }

  if (value === 'false') {
    return false;
  }

  return value;
}

function meaningfulLines(source: string) {
  const lines: YamlLine[] = [];

  source.split(/\r?\n/).forEach((line, index) => {
    if (line.includes('\t')) {
      throw new Error(
        `YAML 탭 들여쓰기는 지원하지 않습니다 (${index + 1}행)`,
      );
    }

    if (!line.trim() || /^\s*#/.test(line)) {
      return;
    }

    const indent = line.match(/^ */)?.[0].length ?? 0;

    if (indent % 2 !== 0) {
      throw new Error(
        `YAML 들여쓰기는 2칸이어야 합니다 (${index + 1}행)`,
      );
    }

    lines.push({
      number: index + 1,
      indent,
      text: line.slice(indent),
    });
  });

  return lines;
}

function parseBlock(
  lines: YamlLine[],
  start: number,
  indent: number,
) {
  const value: {
    [key: string]: YamlNode;
  } = {};
  let index = start;

  while (index < lines.length) {
    const line = lines[index];

    if (line.indent < indent) {
      break;
    }

    if (line.indent !== indent || line.text.startsWith('- ')) {
      throw new Error(
        `YAML 들여쓰기가 맞지 않습니다 (${line.number}행)`,
      );
    }

    const colon = line.text.indexOf(':');

    if (colon <= 0) {
      throw new Error(
        `YAML 키를 읽지 못했습니다 (${line.number}행)`,
      );
    }

    const key = line.text.slice(0, colon).trim();
    const rest = line.text.slice(colon + 1).trim();
    index += 1;

    if (rest) {
      value[key] = parseScalar(rest);
      continue;
    }

    const next = lines[index];

    if (!next || next.indent <= indent) {
      value[key] = '';
      continue;
    }

    if (next.text.startsWith('- ')) {
      const parsed = parseSequence(lines, index, next.indent);
      value[key] = parsed.value;
      index = parsed.next;
      continue;
    }

    const parsed = parseBlock(lines, index, next.indent);
    value[key] = parsed.value;
    index = parsed.next;
  }

  return {
    value,
    next: index,
  };
}

function parseSequence(
  lines: YamlLine[],
  start: number,
  indent: number,
) {
  const value: YamlNode[] = [];
  let index = start;

  while (index < lines.length) {
    const line = lines[index];

    if (line.indent < indent) {
      break;
    }

    if (line.indent !== indent || !line.text.startsWith('- ')) {
      break;
    }

    const rest = line.text.slice(2).trim();

    if (!rest || rest.includes(':')) {
      throw new Error(
        `YAML 목록은 문자열 항목만 지원합니다 (${line.number}행)`,
      );
    }

    value.push(parseScalar(rest));
    index += 1;
  }

  if (value.length === 0) {
    throw new Error(
      `YAML 목록이 비어 있습니다 (${lines[start]?.number ?? '?'}행)`,
    );
  }

  return {
    value,
    next: index,
  };
}

function parseSimpleYaml(source: string) {
  const lines = meaningfulLines(source);
  const parsed = parseBlock(lines, 0, 0);

  if (parsed.next !== lines.length) {
    throw new Error(
      `YAML을 끝까지 읽지 못했습니다 (${lines[parsed.next]?.number ?? '?'}행)`,
    );
  }

  return parsed.value;
}

function stringRecord(
  value: {
    [key: string]: YamlNode;
  },
  label: string,
) {
  const record: Record<string, string> = {};

  for (const [key, item] of Object.entries(value)) {
    if (typeof item === 'string' || typeof item === 'boolean') {
      record[key] = String(item);
      continue;
    }

    throw new Error(
      `${label}의 ${key}는 문자열이어야 합니다`,
    );
  }

  return record;
}

function scenarioOf(file: string) {
  const scenario = file.split(/[/\\]/)[0]?.toLowerCase() ?? '';

  if (!/^s\d+$/.test(scenario)) {
    throw new Error(
      `YAML 경로는 s01/configmap.yaml 형식이어야 합니다: ${file}`,
    );
  }

  return scenario;
}

function loadVars(scenario: string) {
  const file = `${scenario}/vars.yml`;

  return stringRecord(
    parseSimpleYaml(readYamlFile(file)),
    file,
  );
}

function resolvedVars(
  scenario: string,
  extra?: Record<string, string>,
) {
  const vars = loadVars(scenario);

  for (const key of envOverrideKeys) {
    const value = process.env[key]?.trim();

    if (value) {
      vars[key] = key === 'HARBOR_URL'
        ? harborImage(value)
        : value;
    }
  }

  Object.assign(vars, storageClassVars(scenario));

  if (extra) {
    Object.assign(vars, extra);
  }

  if (!vars.RUN_STAMP) {
    vars.RUN_STAMP = localRunStamp();
  }

  expandVarReferences(vars);

  return vars;
}

export function getYamlVar(
  scenario: string,
  name: string,
) {
  const value = resolvedVars(scenarioOf(`${scenario}/vars.yml`))[name];

  if (!value) {
    throw new Error(
      `YAML 변수 "${name}" 값이 없습니다. ${scenario}/vars.yml 또는 .env를 확인해주세요`,
    );
  }

  return value;
}

export function loadYamlText(
  file: string,
  extra?: Record<string, string>,
) {
  const scenario = scenarioOf(file);
  const vars = resolvedVars(scenario, extra);
  const missing = new Set<string>();
  const text = readYamlFile(file).replace(
    tokenPattern,
    (match, braced: string | undefined, plain: string | undefined) => {
      const key = braced ?? plain ?? '';
      const value = vars[key];

      if (!value) {
        missing.add(key);
        return match;
      }

      return value;
    },
  );

  if (missing.size > 0) {
    throw new Error(
      `${file}에 필요한 값이 없습니다: ${[...missing].sort().join(', ')}. ${scenario}/vars.yml 또는 .env를 확인해주세요`,
    );
  }

  return text.trimEnd();
}

function asCatalogEntry(
  kind: string,
  value: YamlNode,
): YamlCatalogEntry {
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    throw new Error(
      `catalog.yml의 ${kind} 형식이 올바르지 않습니다`,
    );
  }

  const menu = value.menu;
  const item = value.item;
  const menuNames: string[] = [];

  if (!Array.isArray(menu) || menu.length === 0) {
    throw new Error(
      `catalog.yml의 ${kind}.menu는 문자열 목록이어야 합니다`,
    );
  }

  for (const name of menu) {
    if (typeof name !== 'string' || !name) {
      throw new Error(
        `catalog.yml의 ${kind}.menu는 문자열 목록이어야 합니다`,
      );
    }

    menuNames.push(name);
  }

  if (item !== undefined && (typeof item !== 'string' || !item)) {
    throw new Error(
      `catalog.yml의 ${kind}.item은 문자열이어야 합니다`,
    );
  }

  if (value.tab !== undefined && typeof value.tab !== 'string') {
    throw new Error(
      `catalog.yml의 ${kind}.tab은 문자열이어야 합니다`,
    );
  }

  if (
    value.createTitle !== undefined
    && typeof value.createTitle !== 'string'
  ) {
    throw new Error(
      `catalog.yml의 ${kind}.createTitle은 문자열이어야 합니다`,
    );
  }

  if (
    value.selectCluster !== undefined
    && typeof value.selectCluster !== 'boolean'
  ) {
    throw new Error(
      `catalog.yml의 ${kind}.selectCluster는 true 또는 false여야 합니다`,
    );
  }

  if (
    value.directYaml !== undefined
    && typeof value.directYaml !== 'boolean'
  ) {
    throw new Error(
      `catalog.yml의 ${kind}.directYaml은 true 또는 false여야 합니다`,
    );
  }

  return {
    menu: menuNames,
    ...(typeof item === 'string' ? { item } : {}),
    ...(typeof value.tab === 'string' ? { tab: value.tab } : {}),
    ...(typeof value.radio === 'string' ? { radio: value.radio } : {}),
    ...(typeof value.createTitle === 'string'
      ? { createTitle: value.createTitle }
      : {}),
    ...(value.selectCluster === true
      ? { selectCluster: true }
      : {}),
    ...(value.directYaml === true
      ? { directYaml: true }
      : {}),
  };
}

export function catalogEntry(kind: string) {
  const catalog = parseSimpleYaml(
    readFileSync(catalogPath, 'utf8').replace(/^\uFEFF/, ''),
  );
  const entry = catalog[kind];

  if (!entry) {
    throw new Error(
      `catalog.yml에 kind "${kind}"가 없습니다`,
    );
  }

  return asCatalogEntry(kind, entry);
}
