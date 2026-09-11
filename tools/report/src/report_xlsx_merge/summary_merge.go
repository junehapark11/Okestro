package main

import (
	"fmt"
	"os"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"github.com/xuri/excelize/v2"
)

const (
	sumColPass      = 3
	sumColFail      = 4
	sumColBlock     = 5
	sumColNA        = 6
	sumColTC        = 7
	sumColExecRate  = 8
	sumColSuccRate  = 9
	sumMetricFirst  = sumColPass
	sumMetricLast   = sumColSuccRate
	summaryMetaEnd  = summaryBlockStart - 1
	countIFStartRow = startRow
)

var (
	reLocalCell = regexp.MustCompile(`(^|[^A-Z0-9_'!$])([A-Z]{1,3})(\d+)`)
)

var productSummaryLabels = map[string][]string{
	"contrabass": {"CONTRABASS"},
	"viola":      {"VIOLA"},
	"ceph":       {"SDS+", "CEPH"},
}

// canonicalEnvPriority: 최종 요약 블록 순서 (망 이름 기준). index가 아닌 이름으로 COUNTIF 매칭.
var canonicalEnvPriority = []string{"내부망", "외부망", "DMZ", "운영망"}

type productSummaryProfile struct {
	product       string
	productSheet  string
	envNames      []string
	envCount      int
	countifEndRow int
}

type summaryPlan struct {
	participating []string
	excluded      []string
	totalBlocks   int
	blockTitles   []string
	profiles      map[string]productSummaryProfile
}

func summaryBlockHeight() int {
	return summaryBlockEnd - summaryBlockStart + 1
}

func summaryBlockStartRow(blockIndex int) int {
	return summaryBlockStart + blockIndex*summaryBlockStride()
}

func summaryBlockHasContent(f *excelize.File, sheet string, startRow int) bool {
	endRow := startRow + summaryBlockHeight() - 1
	for r := startRow; r <= endRow; r++ {
		for c := 1; c <= summaryCopyMaxCol; c++ {
			axis := fmt.Sprintf("%s%d", colName(c), r)
			form, err := f.GetCellFormula(sheet, axis)
			if err == nil && strings.TrimSpace(form) != "" {
				return true
			}
			val, err := f.GetCellValue(sheet, axis)
			if err == nil && strings.TrimSpace(val) != "" {
				return true
			}
		}
	}
	return false
}

func countSummaryEnvBlocks(f *excelize.File, sheet string, firstBlockStart int) int {
	stride := summaryBlockStride()
	count := 0
	for start := firstBlockStart; start <= 300; start += stride {
		if !summaryBlockHasContent(f, sheet, start) {
			break
		}
		count++
	}
	if count < 1 && summaryBlockHasContent(f, sheet, firstBlockStart) {
		return 1
	}
	return count
}

func summaryLastRow(blocks int) int {
	if blocks < 1 {
		blocks = 1
	}
	stride := summaryBlockStride()
	return summaryBlockStart + (blocks-1)*stride + summaryBlockHeight() - 1
}

func resolveCellAxis(f *excelize.File, sheet, axis string) string {
	if merges, err := f.GetMergeCells(sheet); err == nil {
		c, r, err := excelize.CellNameToCoordinates(axis)
		if err == nil {
			for _, m := range merges {
				sc, sr, err1 := excelize.CellNameToCoordinates(m.GetStartAxis())
				ec, er, err2 := excelize.CellNameToCoordinates(m.GetEndAxis())
				if err1 != nil || err2 != nil {
					continue
				}
				if c >= sc && c <= ec && r >= sr && r <= er {
					return m.GetStartAxis()
				}
			}
		}
	}
	return axis
}

func allKnownProducts() []string {
	return []string{"contrabass", "viola", "ceph"}
}

func collectSummaryProfiles(dst *excelize.File, sources []productSource) (map[string]productSummaryProfile, error) {
	profiles := make(map[string]productSummaryProfile, len(sources))
	for _, ps := range sources {
		sheet, err := findProductSheet(dst, ps.product)
		if err != nil {
			return nil, err
		}
		layout := detectSheetLayout(dst, sheet)
		envNames := readEnvHeadersFromLayout(dst, sheet, layout)
		endRow := countifEndRowForSheet(dst, sheet)
		profiles[ps.product] = productSummaryProfile{
			product:       ps.product,
			productSheet:  sheet,
			envNames:      envNames,
			envCount:      layout.envCount,
			countifEndRow: endRow,
		}
	}
	return profiles, nil
}

func countifEndRowForSheet(f *excelize.File, sheet string) int {
	tcIndex, err := buildTCRowIndex(f, sheet)
	if err != nil || len(tcIndex) == 0 {
		return countIFStartRow + 500
	}
	maxRow := countIFStartRow
	for _, row := range tcIndex {
		if row > maxRow {
			maxRow = row
		}
	}
	return maxRow
}

func normalizeEnvName(name string) string {
	return strings.TrimSpace(name)
}

func extractEnvFromBlockTitle(title string) string {
	title = strings.TrimSpace(title)
	if i := strings.Index(title, "("); i >= 0 {
		if j := strings.LastIndex(title, ")"); j > i {
			return normalizeEnvName(title[i+1 : j])
		}
	}
	return normalizeEnvName(title)
}

func buildCanonicalEnvOrder(profiles map[string]productSummaryProfile, participating []string) []string {
	all := make(map[string]struct{})
	for _, p := range participating {
		prof, ok := profiles[p]
		if !ok {
			continue
		}
		for _, name := range prof.envNames {
			if n := normalizeEnvName(name); n != "" {
				all[n] = struct{}{}
			}
		}
	}

	var order []string
	used := make(map[string]bool)
	for _, pref := range canonicalEnvPriority {
		if _, ok := all[pref]; ok {
			order = append(order, pref)
			used[pref] = true
		}
	}
	for _, p := range sortProductKeys(participating) {
		prof, ok := profiles[p]
		if !ok {
			continue
		}
		for _, name := range prof.envNames {
			n := normalizeEnvName(name)
			if n == "" || used[n] {
				continue
			}
			order = append(order, n)
			used[n] = true
		}
	}
	if len(order) == 0 {
		order = []string{"망1"}
	}
	return order
}

func envIndexForProduct(profile productSummaryProfile, blockTitle string) (int, bool) {
	want := normalizeEnvName(blockTitle)
	for i, name := range profile.envNames {
		if normalizeEnvName(name) == want {
			return i, true
		}
	}
	return 0, false
}

func findBlockIndexByEnvName(f *excelize.File, sheet, envName string) (int, bool) {
	want := normalizeEnvName(envName)
	for i := 0; i < 32; i++ {
		blockStart := summaryBlockStartRow(i)
		if !summaryBlockHasContent(f, sheet, blockStart) {
			break
		}
		title, _ := f.GetCellValue(sheet, fmt.Sprintf("B%d", blockStart))
		if normalizeEnvName(extractEnvFromBlockTitle(title)) == want {
			return i, true
		}
	}
	return 0, false
}

func buildSummaryPlan(profiles map[string]productSummaryProfile, participating []string) summaryPlan {
	partSet := make(map[string]struct{}, len(participating))
	for _, p := range participating {
		partSet[p] = struct{}{}
	}

	blockTitles := buildCanonicalEnvOrder(profiles, participating)

	var excluded []string
	for _, p := range allKnownProducts() {
		if _, ok := partSet[p]; !ok {
			excluded = append(excluded, p)
		}
	}

	return summaryPlan{
		participating: participating,
		excluded:      excluded,
		totalBlocks:   len(blockTitles),
		blockTitles:   blockTitles,
		profiles:      profiles,
	}
}

func sortProductKeys(products []string) []string {
	ordered := append([]string(nil), products...)
	sort.Slice(ordered, func(i, j int) bool {
		return productSourceRank(ordered[i]) < productSourceRank(ordered[j])
	})
	return ordered
}

func setProductSummaryRowFormulas(dst *excelize.File, dstSheet string, row int, productSheet string, resultCol, endRow int) error {
	resultLetter := colName(resultCol)
	for _, item := range []struct {
		col  int
		crit string
	}{
		{sumColPass, "PASS"},
		{sumColFail, "FAIL"},
		{sumColBlock, "BLOCK"},
		{sumColNA, "N/A"},
	} {
		axis := fmt.Sprintf("%s%d", colName(item.col), row)
		form := fmt.Sprintf("COUNTIF('%s'!$%s$%d:$%s$%d,\"%s\")",
			productSheet, resultLetter, countIFStartRow, resultLetter, endRow, item.crit)
		if err := dst.SetCellFormula(dstSheet, axis, form); err != nil {
			return err
		}
	}

	tcAxis := fmt.Sprintf("%s%d", colName(sumColTC), row)
	tcForm := fmt.Sprintf("COUNT('%s'!A%d:A%d)", productSheet, countIFStartRow, endRow)
	if err := dst.SetCellFormula(dstSheet, tcAxis, tcForm); err != nil {
		return err
	}

	execAxis := fmt.Sprintf("%s%d", colName(sumColExecRate), row)
	execForm := fmt.Sprintf("IFERROR((C%d+D%d+E%d+F%d)/G%d,\"-\")", row, row, row, row, row)
	if err := dst.SetCellFormula(dstSheet, execAxis, execForm); err != nil {
		return err
	}

	succAxis := fmt.Sprintf("%s%d", colName(sumColSuccRate), row)
	succForm := fmt.Sprintf("C%d/(G%d-F%d)", row, row, row)
	if err := dst.SetCellFormula(dstSheet, succAxis, succForm); err != nil {
		return err
	}
	return nil
}

func copySummaryRegionCells(src, dst *excelize.File, srcSheet, dstSheet string, rowStart, rowEnd, colStart, colEnd int) error {
	for r := rowStart; r <= rowEnd; r++ {
		for c := colStart; c <= colEnd; c++ {
			requested := fmt.Sprintf("%s%d", colName(c), r)
			srcAxis := resolveCellAxis(src, srcSheet, requested)
			if srcAxis != requested {
				continue
			}
			dstAxis := resolveCellAxis(dst, dstSheet, requested)

			form, err := src.GetCellFormula(srcSheet, srcAxis)
			if err == nil && strings.TrimSpace(form) != "" {
				if err := dst.SetCellFormula(dstSheet, dstAxis, form); err != nil {
					return err
				}
				continue
			}

			val, err := src.GetCellValue(srcSheet, srcAxis)
			if err != nil {
				continue
			}
			if strings.TrimSpace(val) == "" {
				_ = dst.SetCellValue(dstSheet, dstAxis, nil)
				continue
			}
			if f, perr := strconv.ParseFloat(val, 64); perr == nil {
				_ = dst.SetCellValue(dstSheet, dstAxis, f)
			} else {
				_ = dst.SetCellStr(dstSheet, dstAxis, val)
			}
		}
	}
	return nil
}

func shiftFormulaRows(formula string, srcStart, srcEnd, rowOffset int) string {
	return reLocalCell.ReplaceAllStringFunc(formula, func(m string) string {
		sub := reLocalCell.FindStringSubmatch(m)
		if len(sub) < 4 {
			return m
		}
		prefix, col, rowS := sub[1], sub[2], sub[3]
		row, err := strconv.Atoi(rowS)
		if err != nil {
			return m
		}
		if strings.HasSuffix(prefix, "$") || strings.HasSuffix(prefix, "!") {
			return m
		}
		if row < srcStart || row > srcEnd {
			return m
		}
		return fmt.Sprintf("%s%s%d", prefix, col, row+rowOffset)
	})
}

func cloneSummaryBlockOnDst(f *excelize.File, sheet string, srcStart, srcEnd, dstStart int) error {
	rowOffset := dstStart - srcStart
	for r := srcStart; r <= srcEnd; r++ {
		dstRow := r + rowOffset
		if h, err := f.GetRowHeight(sheet, r); err == nil && h > 0 {
			_ = f.SetRowHeight(sheet, dstRow, h)
		}
		for c := 1; c <= summaryCopyMaxCol; c++ {
			srcAxis := fmt.Sprintf("%s%d", colName(c), r)
			dstAxis := fmt.Sprintf("%s%d", colName(c), dstRow)

			if sid, err := f.GetCellStyle(sheet, srcAxis); err == nil && sid != 0 {
				_ = f.SetCellStyle(sheet, dstAxis, dstAxis, sid)
			}

			form, err := f.GetCellFormula(sheet, srcAxis)
			if err == nil && strings.TrimSpace(form) != "" {
				adj := shiftFormulaRows(form, srcStart, srcEnd, rowOffset)
				if err := f.SetCellFormula(sheet, dstAxis, adj); err != nil {
					return err
				}
				continue
			}
			val, err := f.GetCellValue(sheet, srcAxis)
			if err != nil {
				continue
			}
			if strings.TrimSpace(val) == "" {
				_ = f.SetCellValue(sheet, dstAxis, nil)
			} else if fv, perr := strconv.ParseFloat(val, 64); perr == nil {
				_ = f.SetCellValue(sheet, dstAxis, fv)
			} else {
				_ = f.SetCellStr(sheet, dstAxis, val)
			}
		}
	}

	merges, err := f.GetMergeCells(sheet)
	if err != nil {
		return err
	}
	for _, m := range merges {
		start := m.GetStartAxis()
		end := m.GetEndAxis()
		sc, sr, err1 := excelize.CellNameToCoordinates(start)
		ec, er, err2 := excelize.CellNameToCoordinates(end)
		if err1 != nil || err2 != nil {
			continue
		}
		if sr < srcStart || er > srcEnd {
			continue
		}
		ns := fmt.Sprintf("%s%d", colName(sc), sr+rowOffset)
		ne := fmt.Sprintf("%s%d", colName(ec), er+rowOffset)
		_ = f.MergeCell(sheet, ns, ne)
	}
	return nil
}

func copySummaryRowToRow(src, dst *excelize.File, srcSheet, dstSheet string, srcRow, dstRow int) error {
	for c := 1; c <= summaryCopyMaxCol; c++ {
		srcAxis := fmt.Sprintf("%s%d", colName(c), srcRow)
		srcAxis = resolveCellAxis(src, srcSheet, srcAxis)
		dstAxis := fmt.Sprintf("%s%d", colName(c), dstRow)
		dstAxis = resolveCellAxis(dst, dstSheet, dstAxis)

		form, err := src.GetCellFormula(srcSheet, srcAxis)
		if err == nil && strings.TrimSpace(form) != "" {
			if err := dst.SetCellFormula(dstSheet, dstAxis, form); err != nil {
				return err
			}
			continue
		}
		val, err := src.GetCellValue(srcSheet, srcAxis)
		if err != nil {
			continue
		}
		if strings.TrimSpace(val) == "" {
			_ = dst.SetCellValue(dstSheet, dstAxis, nil)
			continue
		}
		if f, perr := strconv.ParseFloat(val, 64); perr == nil {
			_ = dst.SetCellValue(dstSheet, dstAxis, f)
		} else {
			_ = dst.SetCellStr(dstSheet, dstAxis, val)
		}
	}
	return nil
}

func cloneSummaryRowOnDst(f *excelize.File, sheet string, srcRow, dstRow int) error {
	rowOffset := dstRow - srcRow
	for c := 1; c <= summaryCopyMaxCol; c++ {
		srcAxis := fmt.Sprintf("%s%d", colName(c), srcRow)
		dstAxis := fmt.Sprintf("%s%d", colName(c), dstRow)

		if sid, err := f.GetCellStyle(sheet, srcAxis); err == nil && sid != 0 {
			_ = f.SetCellStyle(sheet, dstAxis, dstAxis, sid)
		}

		form, err := f.GetCellFormula(sheet, srcAxis)
		if err == nil && strings.TrimSpace(form) != "" {
			adj := shiftFormulaRows(form, srcRow, srcRow, rowOffset)
			if err := f.SetCellFormula(sheet, dstAxis, adj); err != nil {
				return err
			}
			continue
		}
		val, err := f.GetCellValue(sheet, srcAxis)
		if err != nil {
			continue
		}
		if strings.TrimSpace(val) == "" {
			_ = f.SetCellValue(sheet, dstAxis, nil)
		} else if fv, perr := strconv.ParseFloat(val, 64); perr == nil {
			_ = f.SetCellValue(sheet, dstAxis, fv)
		} else {
			_ = f.SetCellStr(sheet, dstAxis, val)
		}
	}
	return nil
}

func setBlockTitle(f *excelize.File, sheet string, blockStart int, envName string) error {
	titleAxis := fmt.Sprintf("B%d", blockStart)
	title, _ := f.GetCellValue(sheet, titleAxis)
	title = strings.TrimSpace(title)
	if title == "" {
		title = "▶︎ 통합테스트 현황"
	}
	if i := strings.Index(title, " ("); i >= 0 {
		title = strings.TrimSpace(title[:i])
	}
	return f.SetCellStr(sheet, titleAxis, fmt.Sprintf("%s (%s)", title, envName))
}

func findProductRowInBlock(f *excelize.File, sheet string, blockStart int, product string) (int, bool) {
	labels, ok := productSummaryLabels[product]
	if !ok {
		return 0, false
	}
	blockEnd := blockStart + summaryBlockHeight() - 1
	dataStart := blockStart + 2
	if dataStart > blockEnd {
		dataStart = blockStart
	}
	for r := dataStart; r <= blockEnd; r++ {
		for c := 1; c <= 5; c++ {
			v := strings.ToUpper(getCellContent(f, sheet, c, r))
			for _, label := range labels {
				if strings.Contains(v, strings.ToUpper(label)) {
					return r, true
				}
			}
		}
	}
	return 0, false
}

func ensureProductRowInBlock(dst *excelize.File, sheet string, product string, blockIndex int) (int, error) {
	blockStart := summaryBlockStartRow(blockIndex)
	if row, ok := findProductRowInBlock(dst, sheet, blockStart, product); ok {
		return row, nil
	}
	row0, ok := findProductRowInBlock(dst, sheet, summaryBlockStartRow(0), product)
	if !ok {
		return 0, fmt.Errorf("block 0에 %s 행 없음", product)
	}
	offset := row0 - summaryBlockStartRow(0)
	dstRow := blockStart + offset
	if err := cloneSummaryRowOnDst(dst, sheet, row0, dstRow); err != nil {
		return 0, err
	}
	return dstRow, nil
}

func bootstrapSummaryMeta(dst, src *excelize.File) error {
	srcSummary, err := findSummarySheet(src)
	if err != nil {
		return err
	}
	dstSummary, err := findSummarySheet(dst)
	if err != nil {
		return err
	}
	if err := syncSummaryPresentationRange(src, dst, srcSummary, dstSummary, summaryMetaStart, summaryMetaEnd, 1, summaryCopyMaxCol); err != nil {
		return err
	}
	return copySummaryRegionCells(src, dst, srcSummary, dstSummary, summaryMetaStart, summaryMetaEnd, 1, summaryCopyMaxCol)
}

func copySummaryBlockFromSource(dst, src *excelize.File, blockIndex int) error {
	srcSummary, err := findSummarySheet(src)
	if err != nil {
		return err
	}
	dstSummary, err := findSummarySheet(dst)
	if err != nil {
		return err
	}
	blockStart := summaryBlockStartRow(blockIndex)
	blockEnd := blockStart + summaryBlockHeight() - 1
	if err := syncSummaryPresentationRange(src, dst, srcSummary, dstSummary, blockStart, blockEnd, 1, summaryCopyMaxCol); err != nil {
		return err
	}
	return copySummaryRegionCells(src, dst, srcSummary, dstSummary, blockStart, blockEnd, 1, summaryCopyMaxCol)
}

func ensureSummaryBlocks(dst *excelize.File, plan summaryPlan) error {
	dstSummary, err := findSummarySheet(dst)
	if err != nil {
		return err
	}

	if !summaryBlockHasContent(dst, dstSummary, summaryBlockStart) {
		return fmt.Errorf("요약 template block 0 없음")
	}

	for i := 1; i < plan.totalBlocks; i++ {
		blockStart := summaryBlockStartRow(i)
		if !summaryBlockHasContent(dst, dstSummary, blockStart) {
			if err := cloneSummaryBlockOnDst(dst, dstSummary, summaryBlockStart, summaryBlockEnd, blockStart); err != nil {
				return fmt.Errorf("요약 block %d clone: %w", i+1, err)
			}
		}
	}

	for i, title := range plan.blockTitles {
		if err := setBlockTitle(dst, dstSummary, summaryBlockStartRow(i), title); err != nil {
			return err
		}
	}
	return nil
}

func reconcileParticipatingRows(dst *excelize.File, plan summaryPlan, product string, src *excelize.File) error {
	profile, ok := plan.profiles[product]
	if !ok {
		return fmt.Errorf("profile 없음: %s", product)
	}
	dstSummary, err := findSummarySheet(dst)
	if err != nil {
		return err
	}
	srcSummary, err := findSummarySheet(src)
	if err != nil {
		return err
	}
	for i, blockTitle := range plan.blockTitles {
		if _, hasEnv := envIndexForProduct(profile, blockTitle); !hasEnv {
			continue
		}
		blockStart := summaryBlockStartRow(i)
		dstRow, dstOk := findProductRowInBlock(dst, dstSummary, blockStart, product)

		srcBlockIdx, srcBlockOk := findBlockIndexByEnvName(src, srcSummary, blockTitle)
		if !srcBlockOk {
			srcBlockIdx = i
		}
		srcBlockStart := summaryBlockStartRow(srcBlockIdx)
		srcRow, srcOk := findProductRowInBlock(src, srcSummary, srcBlockStart, product)

		if srcOk && summaryBlockHasContent(src, srcSummary, srcBlockStart) {
			if !dstOk {
				var err error
				dstRow, err = ensureProductRowInBlock(dst, dstSummary, product, i)
				if err != nil {
					fmt.Fprintf(os.Stderr, "⚠️  %s 요약 block %s 행 확보 실패: %v\n", product, blockTitle, err)
					continue
				}
			}
			if err := syncSummaryPresentationRange(src, dst, srcSummary, dstSummary, srcRow, srcRow, 1, summaryCopyMaxCol); err != nil {
				return err
			}
			if err := copySummaryRowToRow(src, dst, srcSummary, dstSummary, srcRow, dstRow); err != nil {
				return err
			}
			continue
		}
		if !dstOk {
			if _, err := ensureProductRowInBlock(dst, dstSummary, product, i); err != nil {
				fmt.Fprintf(os.Stderr, "⚠️  %s 요약 block %s 행 확보 실패: %v\n", product, blockTitle, err)
			}
		}
	}
	return nil
}

func clearCellFormulaAndValue(f *excelize.File, sheet, axis string) {
	_ = f.SetCellFormula(sheet, axis, "")
	_ = f.SetCellValue(sheet, axis, nil)
}

func applySummaryRowNA(dst *excelize.File, sheet string, row int) error {
	for c := sumColPass; c <= sumColNA; c++ {
		axis := fmt.Sprintf("%s%d", colName(c), row)
		clearCellFormulaAndValue(dst, sheet, axis)
		_ = dst.SetCellValue(sheet, axis, 0)
	}
	tcAxis := fmt.Sprintf("%s%d", colName(sumColTC), row)
	clearCellFormulaAndValue(dst, sheet, tcAxis)
	_ = dst.SetCellValue(sheet, tcAxis, 0)

	for _, c := range []int{sumColExecRate, sumColSuccRate} {
		axis := fmt.Sprintf("%s%d", colName(c), row)
		clearCellFormulaAndValue(dst, sheet, axis)
		_ = dst.SetCellStr(sheet, axis, "N/A")
	}
	return nil
}

func clearSummaryRow(dst *excelize.File, sheet string, row int) error {
	for c := 1; c <= summaryCopyMaxCol; c++ {
		axis := fmt.Sprintf("%s%d", colName(c), row)
		clearCellFormulaAndValue(dst, sheet, axis)
	}
	return nil
}

func copySummaryRowWithinSheet(f *excelize.File, sheet string, srcRow, dstRow int) error {
	return cloneSummaryRowOnDst(f, sheet, srcRow, dstRow)
}

func removeExcludedProductRows(dst *excelize.File, plan summaryPlan) error {
	dstSummary, err := findSummarySheet(dst)
	if err != nil {
		return err
	}
	for i := 0; i < plan.totalBlocks; i++ {
		blockStart := summaryBlockStartRow(i)
		blockEnd := blockStart + summaryBlockHeight() - 1

		var rows []int
		for _, product := range plan.excluded {
			row, ok := findProductRowInBlock(dst, dstSummary, blockStart, product)
			if !ok {
				continue
			}
			rows = append(rows, row)
		}
		if len(rows) == 0 {
			continue
		}
		sort.Sort(sort.Reverse(sort.IntSlice(rows)))

		for _, row := range rows {
			if row < blockStart || row > blockEnd {
				continue
			}
			for r := row; r < blockEnd; r++ {
				if err := copySummaryRowWithinSheet(dst, dstSummary, r+1, r); err != nil {
					return fmt.Errorf("요약 block %d 행 shift: %w", i+1, err)
				}
			}
			if err := clearSummaryRow(dst, dstSummary, blockEnd); err != nil {
				return err
			}
		}
	}
	return nil
}

func finalizeRowStates(dst *excelize.File, plan summaryPlan) error {
	dstSummary, err := findSummarySheet(dst)
	if err != nil {
		return err
	}
	for i, blockTitle := range plan.blockTitles {
		blockStart := summaryBlockStartRow(i)
		for _, product := range plan.participating {
			profile := plan.profiles[product]
			row, ok := findProductRowInBlock(dst, dstSummary, blockStart, product)
			if !ok {
				fmt.Fprintf(os.Stderr, "⚠️  %s 요약 block %s 행 없음 (finalize skip)\n", product, blockTitle)
				continue
			}
			envIdx, hasEnv := envIndexForProduct(profile, blockTitle)
			if !hasEnv {
				if err := applySummaryRowNA(dst, dstSummary, row); err != nil {
					return err
				}
				continue
			}
			resultCol := colResult + envIdx
			if err := setProductSummaryRowFormulas(dst, dstSummary, row, profile.productSheet, resultCol, profile.countifEndRow); err != nil {
				return fmt.Errorf("%s block %s summary formulas: %w", product, blockTitle, err)
			}
		}
	}
	return nil
}

func productSourceRank(p string) int {
	switch p {
	case "contrabass":
		return 1
	case "viola":
		return 2
	case "ceph":
		return 3
	default:
		return 9
	}
}

func sortProductSources(sources []productSource) []productSource {
	ordered := append([]productSource(nil), sources...)
	sort.Slice(ordered, func(i, j int) bool {
		return productSourceRank(ordered[i].product) < productSourceRank(ordered[j].product)
	})
	return ordered
}

func mergeAllSummaries(dst *excelize.File, sources []productSource) {
	ordered := sortProductSources(sources)
	if len(ordered) == 0 {
		return
	}

	profiles, err := collectSummaryProfiles(dst, ordered)
	if err != nil {
		fmt.Fprintf(os.Stderr, "⚠️  요약 프로필 수집 실패: %v\n", err)
		return
	}

	participating := make([]string, len(ordered))
	for i, ps := range ordered {
		participating[i] = ps.product
	}
	plan := buildSummaryPlan(profiles, participating)

	primary := ordered[0]
	src, err := excelize.OpenFile(primary.path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "⚠️  %s 요약 시트 병합 경고: xlsx 열기 실패: %v\n", primary.product, err)
		return
	}
	if err := bootstrapSummaryMeta(dst, src); err != nil {
		fmt.Fprintf(os.Stderr, "⚠️  요약 메타 복사 경고: %v\n", err)
	}
	if err := ensureSummaryBlocks(dst, plan); err != nil {
		fmt.Fprintf(os.Stderr, "⚠️  요약 블록 구성 경고: %v\n", err)
	}
	_ = src.Close()

	for _, ps := range ordered {
		src, err := excelize.OpenFile(ps.path)
		if err != nil {
			fmt.Fprintf(os.Stderr, "⚠️  %s 요약 시트 병합 경고: xlsx 열기 실패: %v\n", ps.product, err)
			continue
		}
		if err := reconcileParticipatingRows(dst, plan, ps.product, src); err != nil {
			fmt.Fprintf(os.Stderr, "⚠️  %s 요약 행 reconcile 경고: %v\n", ps.product, err)
		}
		_ = src.Close()
	}

	if err := removeExcludedProductRows(dst, plan); err != nil {
		fmt.Fprintf(os.Stderr, "⚠️  요약 excluded 행 삭제 경고: %v\n", err)
	}
	if err := finalizeRowStates(dst, plan); err != nil {
		fmt.Fprintf(os.Stderr, "⚠️  요약 finalize 경고: %v\n", err)
	}
}
