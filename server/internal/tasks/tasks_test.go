package tasks

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"testing"

	"monterrey/server/internal/store"
)

func TestDoRecordsEachRun(t *testing.T) {
	ctx, stop := context.WithCancel(context.Background())
	st, err := store.Open(ctx, ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	r := New(st, log)

	broken := errors.New("broken")
	err = r.Do(ctx, Backup, func(report func(int, int)) error {
		report(2, 5)
		if p, ok := r.Running(Backup); !ok || p.Done != 2 || p.Total != 5 {
			t.Errorf("while it runs: %+v, %v", p, ok)
		}
		if err := r.Do(ctx, Backup, func(func(int, int)) error { return nil }); !errors.Is(err, ErrRunning) {
			t.Errorf("twice at once: %v", err)
		}
		return broken
	})
	if !errors.Is(err, broken) {
		t.Errorf("err = %v", err)
	}
	if _, ok := r.Running(Backup); ok {
		t.Error("it's still running")
	}
	// Another start of the server finds it.
	last, err := New(st, log).Last(ctx)
	if err != nil || last[Backup].Error != "broken" || last[Backup].StartedAt == 0 {
		t.Errorf("last = %+v, %v", last, err)
	}

	// One cut short by the server stopping doesn't count.
	_ = r.Do(ctx, Covers, func(func(int, int)) error { stop(); return ctx.Err() })
	if last, _ := r.Last(context.Background()); last[Covers].StartedAt != 0 {
		t.Errorf("a cancelled run was recorded: %+v", last[Covers])
	}
	// One that finished as the server stopped does, or it would run again at the next start.
	ctx, stop = context.WithCancel(context.Background())
	if err := r.Do(ctx, Copy, func(func(int, int)) error { stop(); return nil }); err != nil {
		t.Error(err)
	}
	if last, err := New(st, log).Last(context.Background()); err != nil || last[Copy].StartedAt == 0 || last[Copy].Error != "" {
		t.Errorf("a finished run was lost: %+v, %v", last[Copy], err)
	}
	if err := (*Runner)(nil).Do(ctx, Cache, func(report func(int, int)) error { report(1, 1); return nil }); err != nil {
		t.Error(err)
	}
}
