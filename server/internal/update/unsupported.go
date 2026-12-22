//go:build !linux

package update

import "errors"

func checkDir(string) error  { return nil }
func Supervise(string) error { return errors.New("automatic updates require Linux") }
func Ready() error           { return errors.New("automatic updates require Linux") }
