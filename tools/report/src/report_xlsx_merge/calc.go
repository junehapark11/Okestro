package main

import (
	"fmt"
	"os"

	"github.com/xuri/excelize/v2"
)

func boolPtr(v bool) *bool       { return &v }
func stringPtr(v string) *string { return &v }

func prepareWorkbookForExcelRecalc(f *excelize.File) error {
	if err := f.UpdateLinkedValue(); err != nil {
		return fmt.Errorf("UpdateLinkedValue: %w", err)
	}
	if err := f.SetCalcProps(&excelize.CalcPropsOptions{
		CalcMode:       stringPtr("auto"),
		FullCalcOnLoad: boolPtr(true),
		ForceFullCalc:  boolPtr(true),
	}); err != nil {
		return fmt.Errorf("SetCalcProps: %w", err)
	}
	return nil
}

func die(msg string) {
	fmt.Fprintf(os.Stderr, "❌ %s\n", msg)
	os.Exit(1)
}
