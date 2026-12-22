//go:build linux

package update

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

func checkDir(dir string) error {
	info, err := os.Lstat(dir)
	if err != nil {
		return err
	}
	if !info.IsDir() || info.Mode().Perm()&0077 != 0 || info.Sys().(*syscall.Stat_t).Uid != uint32(os.Geteuid()) {
		return errors.New("update directory must be private and owned by the service user")
	}
	return nil
}

// The launcher stays PID 1 in Docker. Only the active worker opens SQLite.
func Supervise(dir string) error {
	base, err := os.Executable()
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	active, pending := filepath.Join(dir, "active"), filepath.Join(dir, "pending")
	current, version := base, Version
	if err = checkDir(dir); err == nil {
		if v := binaryVersion(ctx, active); newer(v, version) {
			current, version = active, v
		}
	} else if !os.IsNotExist(err) {
		return err
	}
	rolledBack := false
	next := current
	for ctx.Err() == nil {
		candidate := next == pending
		v := version
		if candidate {
			v = binaryVersion(ctx, pending)
			if !newer(v, version) {
				log.Print("Update failed version check, restoring previous worker")
				next, rolledBack = current, true
				continue
			}
		}
		running, err := runWorker(ctx, next, rolledBack, func() error {
			if !candidate {
				return nil
			}
			return os.Rename(pending, active)
		})
		if ctx.Err() != nil {
			return nil
		}
		if !running && next != base {
			log.Print("Updated worker failed startup, restoring previous worker")
			if next == active {
				current, version = base, Version
			}
			next, rolledBack = current, true
			continue
		}
		var exit *exec.ExitError
		if !running || !errors.As(err, &exit) || exit.ExitCode() != RestartCode {
			return err
		}
		if candidate {
			current, version = active, v
		}
		next, rolledBack = pending, false
	}
	return nil
}

func binaryVersion(ctx context.Context, file string) string {
	info, err := os.Lstat(file)
	if err != nil || !info.Mode().IsRegular() {
		return ""
	}
	c, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	data, err := exec.CommandContext(c, file, "version").Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(data))
}

// A private pipe reports readiness only after the worker has opened its DB
// and bound the API listener. Never activate an unresponsive candidate.
func runWorker(ctx context.Context, path string, rollback bool, activate func() error) (bool, error) {
	r, w, err := os.Pipe()
	if err != nil {
		return false, err
	}
	defer r.Close()
	cmd := exec.Command(path, "serve-worker")
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	cmd.ExtraFiles = []*os.File{w}
	cmd.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGKILL}
	if rollback {
		cmd.Env = append(os.Environ(), "WINGBELL_ROLLED_BACK=1")
	}
	err = cmd.Start()
	w.Close()
	if err != nil {
		return false, err
	}
	ready := make(chan bool, 1)
	go func() {
		var data [1]byte
		_, err := io.ReadFull(r, data[:])
		ready <- err == nil && data[0] == 1
	}()
	select {
	case ok := <-ready:
		if !ok {
			err = errors.New("worker exited before startup")
		} else {
			err = activate()
		}
	case <-time.After(30 * time.Second):
		err = errors.New("worker startup timed out")
	case <-ctx.Done():
		err = ctx.Err()
	}
	if err != nil {
		cmd.Process.Kill()
		cmd.Wait()
		return false, fmt.Errorf("start worker: %w", err)
	}
	exited := make(chan error, 1)
	go func() { exited <- cmd.Wait() }()
	select {
	case err := <-exited:
		return true, err
	case <-ctx.Done():
		cmd.Process.Signal(syscall.SIGTERM)
		select {
		case <-exited:
		case <-time.After(15 * time.Second):
			cmd.Process.Kill()
			<-exited
		}
		return true, nil
	}
}

func Ready() error {
	f := os.NewFile(3, "ready")
	if f == nil {
		return errors.New("missing launcher pipe")
	}
	defer f.Close()
	_, err := f.Write([]byte{1})
	return err
}
