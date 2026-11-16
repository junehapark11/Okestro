export const COL_TC = 5;
export const COL_DATE = 12;
export const COL_RESULT = 13;
export const COL_NOTE = 15;
export const START_ROW = 5;
export const HEADER_ROW = 4;

export const SUMMARY_SHEET_NAME = '1. 요약';
export const SUMMARY_BLOCK_START = 9;
export const SUMMARY_BLOCK_END = 14;
export const SUMMARY_BLOCK_GAP = 2;

export const TEMPLATE_REL = 'report/tc_template/Integration_Test_Result_Template.xlsx';
export const RESULT_DIR_REL = 'report/result';
export const STAGING_DIR_REL = 'report/result/.staging';

export const PRODUCT_SHEET_HINTS = {
  contrabass: ['CONTRABASS'],
  viola: ['VIOLA'],
};

export const OUTPUT_BASENAME = {
  contrabass: 'CONTRABASS_통합테스트결과서_최종',
  viola: 'VIOLA_통합테스트결과서_최종',
  both: 'CONTRABASS_VIOLA_통합테스트결과서_최종',
};

export const PPT_TEMPLATE_REL = {
  contrabass: 'report/tc_template/QA_Contrabass_Test_Capture_Template.pptx',
  viola: 'report/tc_template/QA_Viola_Test_Capture_Template.pptx',
};

export const PPT_OUTPUT_BASENAME = {
  contrabass: 'CONTRABASS_통합테스트결과서_증적',
  viola: 'VIOLA_통합테스트결과서_증적',
};
