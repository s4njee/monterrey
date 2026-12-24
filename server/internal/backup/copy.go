package backup

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"monterrey/server/internal/logbuf"
	"monterrey/server/internal/tasks"
)

// copyLimit stops a command that hangs, so later backups are still copied.
const copyLimit = 6 * time.Hour

func (s *Scheduler) wake() chan struct{} {
	s.madeOnce.Do(func() { s.made = make(chan struct{}, 1) })
	return s.made
}

// copyDue reports whether the newest backup, whoever made it, still has to be copied: the
// last copy was started before it was made, or failed over an hour ago.
func (s *Scheduler) copyDue(ctx context.Context) bool {
	if len(s.Command) == 0 {
		return false
	}
	all, err := List(s.Dir)
	if err != nil || len(all) == 0 {
		return false
	}
	runs, err := s.Tasks.Last(ctx)
	if err != nil {
		return false
	}
	last, ran := runs[tasks.Copy]
	if ran && last.Error != "" {
		return s.clock().Sub(time.Unix(last.StartedAt, 0)) >= time.Hour
	}
	return !ran || all[0].CreatedAt > last.StartedAt
}

// Copy runs Command for the newest backup.
func (s *Scheduler) Copy(ctx context.Context) error {
	return s.Tasks.Do(ctx, tasks.Copy, func(func(int, int)) error {
		all, err := List(s.Dir)
		if err != nil {
			return err
		}
		if len(all) == 0 {
			return errors.New("there is no backup to copy yet")
		}
		file, err := filepath.Abs(filepath.Join(s.Dir, all[0].Name))
		if err != nil {
			return err
		}
		ctx, cancel := context.WithTimeout(ctx, copyLimit)
		defer cancel()
		return runFor(ctx, s.Command, file)
	})
}

// runFor runs a command for a backup. There's no shell: {file} in its words is the backup's
// path, which is in MONTERREY_BACKUP_FILE too. The server's other settings, which hold
// secrets, aren't passed on.
func runFor(ctx context.Context, command []string, file string) error {
	args := make([]string, len(command))
	for i, w := range command {
		args[i] = strings.ReplaceAll(w, "{file}", file)
	}
	cmd := exec.CommandContext(ctx, args[0], args[1:]...)
	for _, v := range os.Environ() {
		if !strings.HasPrefix(v, "MONTERREY_") {
			cmd.Env = append(cmd.Env, v)
		}
	}
	cmd.Env = append(cmd.Env, "MONTERREY_BACKUP_FILE="+file)
	cmd.WaitDelay = 10 * time.Second // for what it started and left running
	var out tail
	cmd.Stdout, cmd.Stderr = &out, &out
	err := cmd.Run()
	if errors.Is(ctx.Err(), context.DeadlineExceeded) {
		return fmt.Errorf("the command was stopped after %d hours", int(copyLimit.Hours()))
	}
	if err != nil {
		if said := out.text(); said != "" {
			return fmt.Errorf("%w: %s", err, said)
		}
		return err
	}
	return nil
}

// tail keeps the end of what a command prints.
type tail struct{ b []byte }

const tailBytes = 400

func (t *tail) Write(p []byte) (int, error) {
	t.b = append(t.b, p[max(0, len(p)-tailBytes):]...)
	t.b = t.b[max(0, len(t.b)-tailBytes):]
	return len(p), nil
}

// text is the output on one line, without secrets such as a key in an address.
func (t *tail) text() string {
	return logbuf.Redact(strings.Join(strings.Fields(strings.ToValidUTF8(string(t.b), "")), " "))
}
