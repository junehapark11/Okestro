import {
  existsSync,
  readdirSync,
} from 'node:fs';
import {
  join,
  relative,
  resolve,
} from 'node:path';
import {
  stdout,
} from 'node:process';

import {
  createEnvironmentManager,
} from '../../../common/env/env-config.mjs';
import {
  BACK,
  select,
} from '../../../common/utils/menu.mjs';
import {
  color,
} from '../../../common/utils/ui.mjs';
import {
  MIGRATION_SAVE_ENV_LABEL as SAVE_ENV_LABEL,
  MIGRATION_SAVE_ONCE_LABEL as SAVE_ONCE_LABEL,
} from './migration-config.mjs';

/*
 * 06_barbican SSL 설정(TEST_SSL_CERT_PATH: SSL 인증서 파일 경로).
 * 시나리오 선택 > 06_barbican > "SSL 관련 설정"에서 입력하고,
 * 이번 실행에만 쓰거나 .env(contrabass 구역)에 저장한다. 02_nova 마이그레이션 설정과 같은 방식.
 */

export const BARBICAN_SSL_SETTING_LABEL = 'SSL 관련 설정';

const NOT_CONFIGURED_LABEL = '(미설정)';
const CERT_MANUAL_LABEL = '직접 입력';

// SSL 인증서를 넣어 두는 폴더(저장소 기준). 고른 인증서는 이 기준 상대 경로로 저장해 PC가 바뀌어도 그대로 쓴다.
export const CERTS_DIR = 'product/contrabass/certs';
const CERT_EXTENSIONS = /\.(pem|crt|cer|cert|der|key|p12|pfx)$/i;

/** certs 폴더(하위 폴더 포함)의 인증서 파일을 저장소 기준 상대 경로로 돌려준다. */
function listCertFiles(rootDir) {
  const base = resolve(rootDir, CERTS_DIR);
  if (!existsSync(base)) return [];
  const walk = directory => readdirSync(directory, { withFileTypes: true }).flatMap(entry => {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) return walk(path);
    return CERT_EXTENSIONS.test(entry.name) ? [relative(rootDir, path).replaceAll('\\', '/')] : [];
  });
  return walk(base).sort((a, b) => a.localeCompare(b));
}
const STEP_TOTAL = 2;

/** "이번 실행에만 사용"으로 고른 값. 06_barbican이 들어간 다음 실행 한 번에 쓰고 비운다. */
let oneTimeSsl;

export function effectiveBarbicanSslValues(values) {
  return oneTimeSsl ? { ...values, ...oneTimeSsl } : values;
}

export function consumeOneTimeBarbicanSsl() {
  const values = oneTimeSsl ?? {};
  oneTimeSsl = undefined;
  return values;
}

/** SSL 인증서 경로가 비어 있지 않으면 설정된 것으로 본다. */
export function isBarbicanSslConfigured(values) {
  return Boolean(values.TEST_SSL_CERT_PATH?.trim());
}

/** 생성 전체, 06_barbican 전체, 06_barbican 개별 실행에 Barbican 시나리오가 포함된다. */
export function includesBarbican(targets) {
  return targets.some(target => (
    target === 'product/contrabass/create'
    || /\/(create|delete)\/06_barbican(\/|$)/.test(target)
  ));
}

export function printBarbicanSslSettings(values) {
  const sslPath = effectiveBarbicanSslValues(values).TEST_SSL_CERT_PATH?.trim();
  stdout.write(oneTimeSsl
    ? '\n 📌 현재 SSL 설정 (이번 실행에만 사용 - .env에 저장 안 됨)\n'
    : '\n 📌 현재 SSL 설정\n');
  stdout.write(`   • SSL 인증서 경로(TEST_SSL_CERT_PATH) : ${color.magenta}${sslPath || NOT_CONFIGURED_LABEL}${color.reset}\n`);
}

/**
 * SSL 인증서 경로 입력 → 저장 방식 선택.
 * 반환: 저장했으면 true, 취소(뒤로)면 BACK.
 */
export async function configureBarbicanSsl(input, showTitle, env, rootDir) {
  const printHeader = (step, label) => {
    showTitle();
    stdout.write(`\n▶ 06_barbican ${BARBICAN_SSL_SETTING_LABEL} [${step}/${STEP_TOTAL}] ${label}\n`);
    printBarbicanSslSettings(env.values);
  };

  let sslPath;
  let step = 1;
  while (true) {
    if (step === 1) {
      // product/contrabass/certs 안의 인증서를 고르게 하고, 목록에 없으면 직접 입력한다.
      const certs = listCertFiles(rootDir);
      const current = effectiveBarbicanSslValues(env.values).TEST_SSL_CERT_PATH?.trim() ?? '';
      const choice = await select(input, [...certs, CERT_MANUAL_LABEL], {
        showDivider: false,
        backLabel: '이전 메뉴로 돌아가기',
        backPosition: 'top',
        defaultChoice: certs.includes(current) ? current : undefined,
        spacerAfterIndexes: certs.length > 0 ? [certs.length - 1] : [],
        redraw: () => {
          printHeader(1, 'SSL 인증서 선택');
          stdout.write(`\n${color.yellow}※ ${CERTS_DIR}/ 폴더의 인증서 목록입니다. 목록에 없으면 폴더에 파일을 넣거나 직접 입력하세요.${color.reset}\n`);
          if (certs.length === 0) {
            stdout.write(`${color.yellow}  (${CERTS_DIR}/ 폴더에 인증서 파일이 없습니다)${color.reset}\n`);
          }
          stdout.write('\n');
        },
      });
      if (choice === BACK) return BACK;

      if (choice === CERT_MANUAL_LABEL) {
        printHeader(1, 'SSL 인증서 경로 직접 입력');
        stdout.write(`\n${color.yellow}※ [Enter] 현재값 유지 · [b] 인증서 목록으로 돌아가기${color.reset}\n`);
        const answer = (await input.question(`\n   ✏️ SSL 인증서 파일 경로 입력${current ? ` (현재: ${current})` : ''} > `)).trim();
        if (answer.toLowerCase() === 'b') continue;
        sslPath = answer || current;
        if (!sslPath) {
          stdout.write(`\n${color.red}❌ SSL 인증서 경로를 입력해 주세요.${color.reset}\n`);
          await input.question('[Enter] 계속 진행');
          continue;
        }
        if (!existsSync(resolve(rootDir, sslPath))) {
          stdout.write(`\n${color.yellow}ℹ️ 이 PC에서 파일을 찾지 못했습니다: ${sslPath} (경로가 맞으면 그대로 진행해도 됩니다)${color.reset}\n`);
          await input.question('[Enter] 계속 진행');
        }
      } else {
        sslPath = choice;
      }
      step = 2;
      continue;
    }

    const saveMode = await select(input, [SAVE_ONCE_LABEL, SAVE_ENV_LABEL], {
      showDivider: false,
      backLabel: 'SSL 인증서 경로 입력으로 돌아가기',
      backPosition: 'top',
      redraw: () => {
        printHeader(2, '저장 방식');
        stdout.write(`\n입력한 경로: ${sslPath}\n`);
      },
    });
    if (saveMode === BACK) {
      step = 1;
      continue;
    }

    const updates = { TEST_SSL_CERT_PATH: sslPath };
    showTitle();
    if (saveMode === SAVE_ENV_LABEL) {
      createEnvironmentManager(rootDir).updateEnv(updates, ['contrabass']);
      Object.assign(env.values, updates);
      oneTimeSsl = undefined;
      stdout.write(`\n${color.green}✅ SSL 설정을 .env에 저장했습니다.${color.reset}\n`);
    } else {
      oneTimeSsl = updates;
      stdout.write(`\n${color.green}✅ SSL 설정을 이번 실행에만 사용합니다. (.env는 바뀌지 않습니다)${color.reset}\n`);
    }
    printBarbicanSslSettings(env.values);
    await input.question('\n[Enter] 계속 진행');
    return true;
  }
}
