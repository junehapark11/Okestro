import {
  mergeContrabassCreateModuleReports,
} from '../../common/report/merge-contrabass-create-module';

export default async function globalTeardown() {
  if (process.env.PW_AUTH_PRODUCT !== 'contrabass') {
    return;
  }

  const target = process.env.PW_CONTRABASS_MERGE_TARGET;
  const runStartedAt = Number(
    process.env.PW_RUN_STARTED_AT ?? '',
  );

  if (
    !target?.includes('product/contrabass/create')
    || !Number.isFinite(runStartedAt)
    || runStartedAt <= 0
  ) {
    return;
  }

  await mergeContrabassCreateModuleReports({
    rootDir: process.cwd(),
    target,
    runStartedAt,
  });
}
