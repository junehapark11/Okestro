package main

import (
	"fmt"

	"github.com/xuri/excelize/v2"
)

type styleIDCache map[int]int

func (c styleIDCache) mapStyle(src, dst *excelize.File, sid int) (int, error) {
	if sid == 0 {
		return 0, nil
	}
	if mapped, ok := c[sid]; ok {
		return mapped, nil
	}
	st, err := src.GetStyle(sid)
	if err != nil || st == nil {
		return 0, err
	}
	newID, err := dst.NewStyle(st)
	if err != nil {
		return 0, err
	}
	c[sid] = newID
	return newID, nil
}

func duplicateCellStyleBetween(src, dst *excelize.File, cache styleIDCache, srcSheet, dstSheet string, srcCol, srcRow, dstCol, dstRow int) error {
	srcAxis := resolveCellAxis(src, srcSheet, fmt.Sprintf("%s%d", colName(srcCol), srcRow))
	dstAxis := fmt.Sprintf("%s%d", colName(dstCol), dstRow)
	sid, err := src.GetCellStyle(srcSheet, srcAxis)
	if err != nil || sid == 0 {
		return nil
	}
	newID, err := cache.mapStyle(src, dst, sid)
	if err != nil || newID == 0 {
		return err
	}
	return dst.SetCellStyle(dstSheet, dstAxis, dstAxis, newID)
}

func mergeOverlapsRange(sc, sr, ec, er, minCol, maxCol, minRow, maxRow int) bool {
	if ec < minCol || sc > maxCol || er < minRow || sr > maxRow {
		return false
	}
	return true
}

func clearMergesInRange(f *excelize.File, sheet string, minCol, maxCol, minRow, maxRow int) error {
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
		if !mergeOverlapsRange(sc, sr, ec, er, minCol, maxCol, minRow, maxRow) {
			continue
		}
		if err := f.UnmergeCell(sheet, start, end); err != nil {
			return err
		}
	}
	return nil
}

func copyMergesFromSourceRange(src, dst *excelize.File, srcSheet, dstSheet string, minCol, maxCol, minRow, maxRow int) error {
	if err := clearMergesInRange(dst, dstSheet, minCol, maxCol, minRow, maxRow); err != nil {
		return err
	}
	merges, err := src.GetMergeCells(srcSheet)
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
		if !mergeOverlapsRange(sc, sr, ec, er, minCol, maxCol, minRow, maxRow) {
			continue
		}
		if err := dst.MergeCell(dstSheet, start, end); err != nil {
			return err
		}
	}
	return nil
}

// syncProductSheetPresentation: 테스트 일자~비고 열의 행 높이·테두리·병합을 소스와 동일하게 맞춤.
func syncProductSheetPresentation(src, dst *excelize.File, srcSheet, dstSheet string, srcLayout sheetLayout) error {
	minCol := colDate
	maxCol := srcLayout.noteCol
	cache := make(styleIDCache)

	tcIndex, err := buildTCRowIndex(src, srcSheet)
	if err != nil {
		return err
	}
	maxRow := headerRow
	for _, row := range tcIndex {
		if row > maxRow {
			maxRow = row
		}
	}
	if maxRow < startRow {
		maxRow = startRow
	}

	for r := 3; r <= maxRow; r++ {
		if h, err := src.GetRowHeight(srcSheet, r); err == nil && h > 0 {
			dstH, _ := dst.GetRowHeight(dstSheet, r)
			if h > dstH {
				_ = dst.SetRowHeight(dstSheet, r, h)
			}
		}
		for c := minCol; c <= maxCol; c++ {
			if err := duplicateCellStyleBetween(src, dst, cache, srcSheet, dstSheet, c, r, c, r); err != nil {
				return err
			}
		}
	}

	return copyMergesFromSourceRange(src, dst, srcSheet, dstSheet, minCol, maxCol, 3, maxRow)
}

func syncSummaryPresentationRange(src, dst *excelize.File, srcSheet, dstSheet string, rowStart, rowEnd, colStart, colEnd int) error {
	cache := make(styleIDCache)
	for r := rowStart; r <= rowEnd; r++ {
		if h, err := src.GetRowHeight(srcSheet, r); err == nil && h > 0 {
			dstH, _ := dst.GetRowHeight(dstSheet, r)
			if h > dstH {
				_ = dst.SetRowHeight(dstSheet, r, h)
			}
		}
		for c := colStart; c <= colEnd; c++ {
			if err := duplicateCellStyleBetween(src, dst, cache, srcSheet, dstSheet, c, r, c, r); err != nil {
				return err
			}
		}
	}
	return copyMergesFromSourceRange(src, dst, srcSheet, dstSheet, colStart, colEnd, rowStart, rowEnd)
}
